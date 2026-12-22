"use strict";

import ERTS from "../erts.mjs";
import EtsTable from "./ets_table.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// All the ETS tables of the client: finding one by its name or reference, which process owns it,
// who may use it and which processes have it fixed. The objects in a table are EtsTable's job, and
// checking the arguments and raising the errors is the ports' (erlang/ets.mjs), which reach this
// through ERTS.etsTables.
//
// The scheduler is reached only as ERTS.scheduler, which is null in a build without pausable
// execution. There, all code runs as the root process, which then owns every table.

// All tables by the map key of their reference.
const byReference = new Map();

// The named tables by their name's text.
const named = new Map();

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

// Puts the table among the tables that the index (owned or fixed) has for the process.
function addToIndex(index, pid, table) {
  const tables = index.get(pid);

  if (tables === undefined) {
    index.set(pid, new Set([table]));
  } else {
    tables.add(table);
  }
}

// The PID object of the running process. Interpreter.scheduler() would throw in a build without
// pausable execution.
function currentPid() {
  return ERTS.scheduler?.current().pid ?? ERTS.INIT_PID;
}

function isAccessible(table, operation) {
  return (
    operation === "info" ||
    table.protection === "public" ||
    (table.protection === "protected" && operation === "read") ||
    $.isOwned(table)
  );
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

  // Makes an empty table owned by the current process and returns it, or returns null when the name
  // is taken. The options must be valid: type, keypos, protection, heir and the tuning settings as in
  // EtsTable, isNamed and the name atom. An heir that isn't alive is stored as none.
  static create(options) {
    const {heir, isNamed, name} = options;

    if (isNamed && named.has(Type.atomToString(name))) {
      return null;
    }

    const table = new EtsTable({
      ...options,
      heir: storedHeir(heir),
      owner: currentPid(),
      reference: ERTS.uniqueReference(),
    });

    byReference.set(Type.encodeMapKey(table.reference), table);

    if (isNamed) {
      named.set(Type.atomToString(name), table);
    }

    addToIndex(owned, table.owner, table);

    return table;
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
      table = named.get(Type.atomToString(id));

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

  // Makes the process the table's owner, given its own PID object, as livePid() returns it. The new
  // owner gets a message about it with the data (a term), unless the data is null.
  static giveAway(table, pid, data) {
    const oldOwner = table.owner;

    removeFromIndex(owned, oldOwner, table);
    table.owner = pid;
    addToIndex(owned, pid, table);

    if (data !== null) {
      ERTS.scheduler.send(
        pid,
        Type.tuple([Type.atom("ETS-TRANSFER"), table.id, oldOwner, data]),
      );
    }
  }

  // Returns whether the current process owns the table.
  static isOwned(table) {
    // An owner is always a live process's own PID object.
    return table.owner === currentPid();
  }

  // Returns the own PID object of the live process with the given PID, which can be a copy, or null
  // when the term isn't a PID or no process of this client that is alive has it. Owners are compared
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
  // about it when the heir setting has data.
  static releaseOwnedBy(pid) {
    for (const table of owned.get(pid) ?? []) {
      const heir = table.heir;
      const heirPid = heir === null ? null : $.livePid(heir.pid);

      if (heirPid === null) {
        $.delete(table);
      } else {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        $.giveAway(table, heirPid, heir.data);
      }
    }
  }

  // Gives the table another name. Returns false when it's a named table and the name is taken, also
  // when it's the table's own current name. An unnamed table can get any name, since it doesn't take
  // it.
  static rename(table, name) {
    if (table.isNamed) {
      const newKey = Type.atomToString(name);

      if (named.has(newKey)) {
        return false;
      }

      named.delete(Type.atomToString(table.name));
      named.set(newKey, table);
    }

    table.name = name;

    return true;
  }

  // Drops all tables and forgets the deleted ones.
  static reset() {
    byReference.clear();
    named.clear();
    owned.clear();
    fixed.clear();
    deletedIds.clear();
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
    return named.get(Type.atomToString(name)) ?? null;
  }
}

const $ = EtsTables;
