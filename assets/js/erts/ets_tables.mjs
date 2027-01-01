"use strict";

import Config from "../config.mjs";
import ERTS from "../erts.mjs";
import EtsTable from "./ets_table.mjs";
import Interpreter from "../interpreter.mjs";
import MemoryStorage from "../memory_storage.mjs";
import Type from "../type.mjs";

// All the ETS tables of the client: finding one by its name or reference, which process owns it,
// who may use it and which processes have it fixed. The objects in a table are EtsTable's job, and
// checking the arguments and raising the errors is the ports' (erlang/ets.mjs), which reach this
// through ERTS.etsTables.
//
// The scheduler is reached only as ERTS.scheduler, which is null in a build without pausable
// execution. There, all code runs as the root process, which then owns every table.
//
// The tables elixir_config, with Elixir's global settings, and logger, with the settings of OTP's
// logger, are there without anything making them. On the BEAM they're made when Elixir and the kernel
// application start. Here each is made the first time something looks for a table by its name (see
// findNamed()), so a page that never does doesn't have it, and all() doesn't list it before that.

// All tables by the map key of their reference.
const byReference = new Map();

// The named tables by their name's text.
const named = new Map();

// The functions that make the tables that are there without anything making them, by the table's name.
const startupTables = new Map([
  ["elixir_config", makeElixirConfig],
  ["logger", makeLogger],
]);

// The names of the startup tables made since the load or the last reset(). A name stays here once its
// table is deleted or renamed, since on the BEAM nothing makes it again either.
const madeStartupTables = new Set();

// The tables of each process that has any, by the process's own PID object.
const owned = new Map();

// The tables each process has fixed, by the process's own PID object.
const fixed = new Map();

// The references of deleted tables by their map key, held weakly. The BEAM has a different error
// for the reference of a deleted table than for one that was never a table's, and it forgets the
// deleted table's once nothing holds it or a copy of it. An entry goes when its reference is
// collected, and a held copy is that same object, see canonicalReference().
const deletedIds = new Map();

const deletedIdsCleanup = new FinalizationRegistry((key) => {
  deletedIds.delete(key);
});

// Makes a table with the given owner and options, whose name must be free if it's a named one, and
// returns it. The options are the ones of create().
function addTable(owner, options) {
  const table = new EtsTable({
    ...options,
    heir: storedHeir(options.heir),
    owner,
    reference: ERTS.uniqueReference(),
  });

  byReference.set(Type.encodeMapKey(table.reference), table);

  if (table.isNamed) {
    named.set(Type.atomToString(table.name), table);
  }

  addToIndex(owned, owner, table);

  return table;
}

// Puts the table among the tables that the index (owned or fixed) has for the process.
function addToIndex(index, pid, table) {
  const tables = index.get(pid);

  if (tables === undefined) {
    index.set(pid, new Set([table]));
  } else {
    tables.add(table);
  }
}

// Makes the process with the given own PID object the table's owner.
function changeOwner(table, pid) {
  removeFromIndex(owned, table.owner, table);
  table.owner = pid;
  addToIndex(owned, pid, table);
}

// The PID object of the running process. Interpreter.scheduler() would throw in a build without
// pausable execution.
function currentPid() {
  return ERTS.scheduler?.current().pid ?? ERTS.INIT_PID;
}

// Returns the objects elixir:start/2 puts in elixir_config. The one it leaves out is
// initial_dbg_callback, which some versions of Elixir 1.19 have and only Mix's compiler reads.
// It's a function, since Type can't be used while the modules load (see ERTS.INIT_PID).
function elixirConfigObjects() {
  const emptyList = Type.list();
  const falseAtom = Type.boolean(false);
  const trueAtom = Type.boolean(true);

  const settings = [
    ["at_exit", emptyList],
    ["argv", emptyList],
    ["no_halt", falseAtom],
    ["debug_info", trueAtom],
    ["docs", trueAtom],
    ["ignore_already_consolidated", falseAtom],
    ["ignore_module_conflict", falseAtom],
    ["infer_signatures", Type.list([Type.atom("elixir")])],
    ["module_definition", Type.atom("compiled")],
    ["no_warn_undefined", emptyList],
    ["on_undefined_variable", Type.atom("raise")],
    [
      "parser_options",
      Type.list([Type.tuple([Type.atom("columns"), trueAtom])]),
    ],
    ["relative_paths", trueAtom],
    ["tracers", emptyList],
  ];

  const ports = [
    ["ftp", 21],
    ["sftp", 22],
    ["tftp", 69],
    ["http", 80],
    ["https", 443],
    ["ldap", 389],
    ["ws", 80],
    ["wss", 443],
  ];

  return [
    ...settings.map(([key, value]) => Type.tuple([Type.atom(key), value])),
    ...ports.map(([scheme, port]) =>
      Type.tuple([
        Type.tuple([Type.atom("uri"), Type.bitstring(scheme)]),
        Type.integer(port),
      ]),
    ),
  ];
}

// Returns the table with the given name, or undefined when there's none. Every lookup of a name
// goes through here, so that a startup table is made before anything can miss it or take its name.
function findNamed(nameText) {
  if (startupTables.has(nameText) && !madeStartupTables.has(nameText)) {
    madeStartupTables.add(nameText);
    startupTables.get(nameText)();
  }

  return named.get(nameText);
}

function isAccessible(table, operation) {
  return (
    operation === "info" ||
    table.protection === "public" ||
    (table.protection === "protected" && operation === "read") ||
    $.isOwned(table)
  );
}

// Returns the objects of the logger table, in the forms logger_config:create/3 stores them, with the
// settings the table has on the BEAM once Elixir's Logger has started in an app that configures only the
// level. The default handler, its formatter and the two primary filters are the client's own.
function loggerObjects(handlerKey) {
  const atom = Type.atom;

  const settings = (entries) =>
    Type.map(entries.map(([key, value]) => [atom(key), value]));

  // The settings of logger_proxy:get_default_config/0.
  const proxyConfig = settings([
    ["burst_limit_enable", Type.boolean(false)],
    ["burst_limit_max_count", Type.integer(500)],
    ["burst_limit_window_time", Type.integer(1000)],
    ["drop_mode_qlen", Type.integer(1000)],
    ["flush_qlen", Type.integer(5000)],
    ["overload_kill_enable", Type.boolean(false)],
    ["overload_kill_mem_size", Type.integer(3_000_000)],
    ["overload_kill_qlen", Type.integer(20_000)],
    ["overload_kill_restart_after", Type.integer(5000)],
    ["sync_mode_qlen", Type.integer(500)],
  ]);

  const translatorConfig = settings([
    ["otp", Type.boolean(true)],
    ["sasl", Type.boolean(false)],
    [
      "translators",
      Type.list([
        Type.tuple([Type.alias("Logger.Translator"), atom("translate")]),
      ]),
    ],
  ]);

  const filter = (id, functionName, config) => {
    const fun = Interpreter.buildFunctionCapture(
      atom("hologram_logger"),
      atom(functionName),
      2,
    );

    return Type.tuple([atom(id), Type.tuple([fun, config])]);
  };

  const primaryConfig = settings([
    ["filter_default", atom("log")],
    [
      "filters",
      Type.list([
        filter("logger_translator", "translate", translatorConfig),
        filter("logger_process_level", "process_level", Type.list()),
      ]),
    ],
    ["handlers", Type.list([atom("default")])],
    ["level", atom(Config.logLevel())],
    ["metadata", Type.map()],
  ]);

  const handlerConfig = settings([
    ["filter_default", atom("log")],
    ["filters", Type.list()],
    ["formatter", Type.tuple([atom("hologram_logger"), Type.map()])],
    ["id", atom("default")],
    ["level", atom("all")],
    ["module", atom("hologram_logger")],
  ]);

  return [
    Type.tuple([atom("$proxy_config$"), proxyConfig]),
    Type.tuple([atom("$primary_config$"), primaryConfig]),
    Type.tuple([handlerKey, handlerConfig]),
  ];
}

// Makes elixir_config with the settings elixir_config:new/1 gives it.
function makeElixirConfig() {
  makeStartupTable("elixir_config", false, elixirConfigObjects());
}

// Makes logger with the settings logger_config:new/1 gives it, but public. On the BEAM it's protected
// and the logger server owns it, while here the server starts after the table and has to write it.
function makeLogger() {
  const handlerKey = Type.tuple([
    Type.atom("$handler_config$"),
    Type.atom("default"),
  ]);

  // logger_config:get/3 takes the handler's level from this persistent term, and 10 is its number for
  // the level "all". It's written whatever is there, since logger_config:delete/2 doesn't erase the
  // term.
  const term = Type.tuple([Type.atom("logger_config"), handlerKey]);

  MemoryStorage.put(
    Type.encodeHashedKey(term),
    Type.tuple([term, Type.integer(10)]),
  );

  makeStartupTable("logger", true, loggerObjects(handlerKey));
}

// Makes a startup table with the given objects. This thread's root process owns it, whichever process
// asked for it, since a table goes away with its owner.
function makeStartupTable(nameText, writeConcurrency, objects) {
  const rootPid = ERTS.scheduler?.rootProcess().pid ?? ERTS.INIT_PID;

  const table = addTable(rootPid, {
    hasDecentralizedCounters: false,
    hasReadConcurrency: true,
    heir: null,
    isCompressed: false,
    isNamed: true,
    keypos: 1,
    name: Type.atom(nameText),
    protection: "public",
    type: "set",
    writeConcurrency,
  });

  for (const object of objects) {
    table.insert(object);
  }
}

// Takes the table out of the tables that the index (owned or fixed) has for the process.
function removeFromIndex(index, pid, table) {
  const tables = index.get(pid);

  if (tables?.delete(table) && tables.size === 0) {
    index.delete(pid);
  }
}

// Returns the heir setting to store for the given one, which can be null. An heir that isn't alive is
// stored as none, the way the BEAM does it. The PID of a stored heir can be a copy, not its process's
// own PID object.
function storedHeir(heir) {
  return heir !== null && $.livePid(heir.pid) !== null ? heir : null;
}

// The message that tells the new owner of the table with the id about it.
function transferMessage(id, oldOwner, data) {
  return Type.tuple([Type.atom("ETS-TRANSFER"), id, oldOwner, data]);
}

export default class EtsTables {
  // Made public to make tests easier
  static deletedIds = deletedIds;
  static fixed = fixed;
  static owned = owned;

  // Returns a JS array of the ids of all tables, whoever may use them, in the order they were made.
  static all() {
    return Array.from(byReference.values(), (table) => table.id);
  }

  // For the code that decodes references: returns the original object of a table's reference, given a
  // copy of it, and the given reference when there's no such table or its original is gone. So
  // holding a decoded copy keeps a deleted table's reference known, as on the BEAM.
  static canonicalReference(reference) {
    // Every decoded reference comes through here, and most pages have no tables. A reference of
    // another node or page load is never a table's, and encoding it would add it to the node table.
    if (
      (byReference.size === 0 && deletedIds.size === 0) ||
      !ERTS.nodeTable.isLocal(reference.node, reference.creation)
    ) {
      return reference;
    }

    const key = Type.encodeMapKey(reference);

    return (
      byReference.get(key)?.reference ??
      deletedIds.get(key)?.deref() ??
      reference
    );
  }

  // The number of tables, whoever may use them. Like all(), it leaves out a startup table until
  // that's made.
  static count() {
    return byReference.size;
  }

  // Makes an empty table owned by the current process and returns it, or returns null when the name
  // is taken. The options must be valid: type, keypos, protection, heir and the tuning settings as in
  // EtsTable, isNamed and the name atom. An heir that isn't alive is stored as none.
  static create(options) {
    const {isNamed, name} = options;

    if (isNamed && findNamed(Type.atomToString(name)) !== undefined) {
      return null;
    }

    return addTable(currentPid(), options);
  }

  // Drops a table that create() or find() returned and that wasn't dropped yet.
  static delete(table) {
    const {isNamed, name, reference} = table;
    const key = Type.encodeMapKey(reference);

    byReference.delete(key);
    deletedIds.set(key, new WeakRef(reference));
    deletedIdsCleanup.register(reference, key);

    if (isNamed) {
      named.delete(Type.atomToString(name));
    }

    removeFromIndex(owned, table.owner, table);

    for (const pid of table.fixations.keys()) {
      removeFromIndex(fixed, pid, table);
    }
  }

  // Returns the table with the given id when the current process may do the operation ("info", "read"
  // or "write") on it. Every process may do "info", which is reading the table's settings and sizes,
  // on every table. Otherwise returns the cause of the error, as erl_stdlib_errors names it:
  // - "type": the id isn't an atom or a table's reference
  // - "id": there's no such table, or it was deleted
  // - "access": the current process has no right to do it
  static find(id, operation) {
    let table;

    if (Type.isAtom(id)) {
      table = findNamed(Type.atomToString(id));

      if (table === undefined) {
        return "id";
      }
    } else if (Type.isReference(id)) {
      const key = Type.encodeMapKey(id);
      table = byReference.get(key);

      if (table === undefined) {
        // The entry can outlive its reference for a while, so having one isn't enough.
        return deletedIds.get(key)?.deref() === undefined ? "type" : "id";
      }
    } else {
      return "type";
    }

    return isAccessible(table, operation) ? table : "access";
  }

  // Fixes the table for the current process, on top of the fixations it has already. While a table is
  // fixed, a walk can go on from a key deleted since. The time is the current one, as the table's
  // fixedAt keeps it.
  static fix(table, time) {
    const pid = currentPid();

    table.fix(pid, time);
    addToIndex(fixed, pid, table);
  }

  // Makes the live process, one of the scheduler's, the table's owner. The new owner gets a message
  // about it with the data (a term), unless the data is null. Raises, with the table left as it is, when
  // the data can't be written for the slot of the new owner. Writing it can run code of the app. When that
  // code deleted the table, changed its owner or ended the process, this returns false and does nothing, and
  // otherwise it returns true. When it renamed the table, the message has the earlier name, as on the BEAM
  // when a rename comes right after the gift.
  static giveAway(table, process, data) {
    if (data === null) {
      changeOwner(table, process.pid);
      return true;
    }

    const oldOwner = table.owner;

    const send = ERTS.scheduler.prepareSendFor(
      oldOwner,
      process,
      transferMessage(table.id, oldOwner, data),
    );

    // No code of the app runs from here on.
    if (
      byReference.get(Type.encodeMapKey(table.reference)) !== table ||
      table.owner !== oldOwner ||
      !ERTS.scheduler.isLive(process)
    ) {
      return false;
    }

    changeOwner(table, process.pid);
    send();

    return true;
  }

  // Returns whether the current process owns the table.
  static isOwned(table) {
    // An owner is always a live process's own PID object.
    return table.owner === currentPid();
  }

  // Returns the own PID object of the live process with the given PID, which can be a copy, or null
  // when the term isn't a PID or no process of this thread that is alive has it. Owners are compared
  // by identity, so only what this returns can be one.
  static livePid(term) {
    if (!Type.isPid(term)) {
      return null;
    }

    if (ERTS.scheduler === null) {
      return Interpreter.isStrictlyEqual(term, ERTS.INIT_PID)
        ? ERTS.INIT_PID
        : null;
    }

    return ERTS.scheduler.lookup(term)?.pid ?? null;
  }

  // For the scheduler: drops all fixations of a process that ended, given its own PID object.
  static releaseFixedBy(pid) {
    for (const table of fixed.get(pid) ?? []) {
      table.releaseFixations(pid);
    }

    fixed.delete(pid);
  }

  // For the scheduler: lets go of the tables of a process that ended, given its own PID object. The
  // process must be out of the process table, so one that is its own heir counts as ended. A table
  // goes to its heir when that process is alive, and is deleted otherwise. The heir gets a message
  // about it when the heir setting has data. Sends nothing itself, and returns those messages for the
  // scheduler to send, as {process, term, wrap}: the heir's process, the data, and the function that makes
  // the message of the data, or of what replaces it (see Scheduler.sendAnywayFor()).
  static releaseOwnedBy(pid) {
    const transfers = [];

    for (const table of owned.get(pid) ?? []) {
      const heir = table.heir;
      const process = heir === null ? null : ERTS.scheduler.lookup(heir.pid);

      if (process === null) {
        $.delete(table);
        continue;
      }

      changeOwner(table, process.pid);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const data = heir.data;

      if (data !== null) {
        // Code of the app can rename the table before the message is made.
        const id = table.id;

        transfers.push({
          process: process,
          term: data,
          wrap: (sentData) => transferMessage(id, pid, sentData),
        });
      }
    }

    return transfers;
  }

  // Gives the table another name. Returns false when it's a named table and the name is taken, also
  // when it's the table's own current name. An unnamed table can get any name, since it doesn't take
  // it.
  static rename(table, name) {
    if (table.isNamed) {
      const newKey = Type.atomToString(name);

      if (findNamed(newKey) !== undefined) {
        return false;
      }

      named.delete(Type.atomToString(table.name));
      named.set(newKey, table);
    }

    table.name = name;

    return true;
  }

  // Drops all tables and forgets the deleted ones. The next lookup of a startup table makes it
  // anew.
  static reset() {
    byReference.clear();
    named.clear();
    owned.clear();
    fixed.clear();
    deletedIds.clear();
    madeStartupTables.clear();
  }

  // Replaces the heir setting, given as in EtsTable. An heir that isn't alive is stored as none.
  static setHeir(table, heir) {
    table.heir = storedHeir(heir);
  }

  // Drops one fixation of the current process. Does nothing when the process has none.
  static unfix(table) {
    const pid = currentPid();
    table.unfix(pid);

    if (!table.fixations.has(pid)) {
      removeFromIndex(fixed, pid, table);
    }
  }

  // Returns the table with the given name atom, whoever may use it, or null when there's none.
  static whereis(name) {
    return findNamed(Type.atomToString(name)) ?? null;
  }
}

const $ = EtsTables;
