"use strict";

import ERTS from "../erts.mjs";
import EtsTable from "./ets_table.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// All the ETS tables of the client: finding one by what :ets.new/2 returned for it, which process
// owns it and who may use it. The objects in a table are EtsTable's job, and checking the arguments
// and raising the errors is the ports' (erlang/ets.mjs), which reach this through ERTS.etsTables.
//
// The scheduler is reached only as ERTS.scheduler, which is null in a build without pausable
// execution. There, all code runs as the root process, which then owns every table.

// The named tables by their name's text.
const named = new Map();

// The unnamed tables by the map key of their reference.
const unnamed = new Map();

// The tables of each process that has any, by the process's own PID object.
const owned = new Map();

// The references of deleted unnamed tables by their map key, held weakly. The BEAM has a different
// error for the reference of a deleted table than for one that was never a table's, and it forgets
// the deleted table's once nothing holds it. An entry goes when its reference is collected.
const deletedIds = new Map();

const deletedIdsCleanup = new FinalizationRegistry((key) => {
  deletedIds.delete(key);
});

// The PID object of the running process. Interpreter.scheduler() would throw in a build without
// pausable execution.
function currentPid() {
  return ERTS.scheduler?.current().pid ?? ERTS.INIT_PID;
}

function isAccessible(table, operation) {
  return (
    table.protection === "public" ||
    (table.protection === "protected" && operation === "read") ||
    // An owner is always a live process's own PID object.
    table.owner === currentPid()
  );
}

function isLive(pid) {
  return ERTS.scheduler === null
    ? Interpreter.isStrictlyEqual(pid, ERTS.INIT_PID)
    : ERTS.scheduler.lookup(pid) !== null;
}

export default class EtsTables {
  // Made public to make tests easier
  static deletedIds = deletedIds;
  static owned = owned;

  // Makes an empty table owned by the current process and returns it, or returns null when the name
  // is taken. The options must be valid: type, keypos, protection and heir as in EtsTable, isNamed
  // and the name atom. An heir that isn't alive is stored as none, the way the BEAM does it. The PID
  // of a stored heir can be a copy, not its process's own PID object.
  static create(options) {
    const {heir, isNamed, name} = options;

    if (isNamed && named.has(Type.atomToString(name))) {
      return null;
    }

    const id = isNamed ? name : ERTS.uniqueReference();
    const owner = currentPid();

    const table = new EtsTable({
      ...options,
      heir: heir !== null && isLive(heir.pid) ? heir : null,
      id,
      owner,
    });

    if (isNamed) {
      named.set(Type.atomToString(name), table);
    } else {
      unnamed.set(Type.encodeMapKey(id), table);
    }

    const ownerTables = owned.get(owner);

    if (ownerTables === undefined) {
      owned.set(owner, new Set([table]));
    } else {
      ownerTables.add(table);
    }

    return table;
  }

  // Drops a table that create() or find() returned and that wasn't dropped yet.
  static delete(table) {
    if (table.isNamed) {
      named.delete(Type.atomToString(table.id));
    } else {
      const key = Type.encodeMapKey(table.id);
      unnamed.delete(key);
      deletedIds.set(key, new WeakRef(table.id));
      deletedIdsCleanup.register(table.id, key);
    }

    const ownerTables = owned.get(table.owner);
    ownerTables.delete(table);

    if (ownerTables.size === 0) {
      owned.delete(table.owner);
    }
  }

  // Returns the table with the given id when the current process may do the operation ("read" or
  // "write") on it. Otherwise returns the cause of the error, as erl_stdlib_errors names it:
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
      table = unnamed.get(key);

      if (table === undefined) {
        // The entry can outlive its reference for a while, so having one isn't enough.
        return deletedIds.get(key)?.deref() === undefined ? "type" : "id";
      }
    } else {
      return "type";
    }

    return isAccessible(table, operation) ? table : "access";
  }

  // Drops all tables and forgets the deleted ones.
  static reset() {
    named.clear();
    unnamed.clear();
    owned.clear();
    deletedIds.clear();
  }
}
