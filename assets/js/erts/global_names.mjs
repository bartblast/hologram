"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// The global names of the client's processes, which global's ETS tables global_names and
// global_pid_names keep on the BEAM. No other node is ever connected, so the names are the ones of
// this page load. Checking the arguments and whether a name may be taken is the ports' job
// (erlang/global.mjs), which reach this through ERTS.globalNames.
//
// A name can be any term. Names match exactly, as the keys of an ETS set do, so 1 and 1.0 are two
// names. A process can have more than one.
//
// The global locks are kept here too, which global's ETS table global_locks keeps on the BEAM. A lock
// is on a resource ID, which can be any term and matches exactly, as a name does. Processes that give
// the same requester ID hold the lock together, and it's free once the last of them let go of it or
// ended. Waiting for a lock that is taken is the job of global's compiled code.

// The registered names by their hashed key, since an ETS set hashes its keys (see
// Type.encodeHashedKey()). An entry is {name, pid}, with the process's own PID object.
const byName = new Map();

// The entries of each process that has any, oldest first, by the process's own PID object.
const byPid = new Map();

// The locks that are held, by the hashed key of their resource ID. An entry is {pids, requesterId},
// where pids is a Set of the own PID objects of the processes that hold the lock, never empty.
const locks = new Map();

// Takes the process with the given own PID object out of the holders of the lock with the given key,
// and drops the lock with the last one. Does nothing when the process doesn't hold the lock.
function removeHolder(key, lock, pid) {
  lock.pids.delete(pid);

  if (lock.pids.size === 0) {
    locks.delete(key);
  }
}

export default class GlobalNames {
  // Made public to make tests easier
  static byPid = byPid;

  // Made public to make tests easier
  static locks = locks;

  // Returns true when a process that gives the requester ID can have the lock on the resource: nobody
  // holds it, or its holders gave the same requester ID.
  static isLockable(resourceId, requesterId) {
    const lock = locks.get(Type.encodeHashedKey(resourceId));

    return (
      lock === undefined ||
      Interpreter.isStrictlyEqual(lock.requesterId, requesterId)
    );
  }

  // Makes the process with the given own PID object a holder of the lock on the resource. The caller
  // checks isLockable() first. A process that locks the resource twice holds the lock once.
  static lock(resourceId, requesterId, pid) {
    const key = Type.encodeHashedKey(resourceId);
    const lock = locks.get(key);

    if (lock === undefined) {
      locks.set(key, {pids: new Set([pid]), requesterId});
    } else {
      lock.pids.add(pid);
    }
  }

  // Returns the PID of the process with the given name, or null when nobody has it.
  static lookup(name) {
    return byName.get(Type.encodeHashedKey(name))?.pid ?? null;
  }

  // Returns a JS array of all names.
  static names() {
    return Array.from(byName.values(), (entry) => entry.name);
  }

  // Returns a JS array of the names of the process with the given PID, which can be a copy, oldest
  // first.
  static namesOf(pid) {
    const entries = byPid.get(ERTS.etsTables.livePid(pid)) ?? [];

    return Array.from(entries, (entry) => entry.name);
  }

  // Gives the name to the process with the given PID, which can be a copy, and takes it from the
  // process that has it. When no process of this client that is alive has the PID, nobody has the
  // name afterwards: on the BEAM the server's monitor of such a process fires at once.
  static register(name, pid) {
    $.unregister(name);

    const livePid = ERTS.etsTables.livePid(pid);

    if (livePid === null) {
      return;
    }

    const entry = {name, pid: livePid};
    byName.set(Type.encodeHashedKey(name), entry);

    const entries = byPid.get(livePid);

    if (entries === undefined) {
      byPid.set(livePid, new Set([entry]));
    } else {
      entries.add(entry);
    }
  }

  // For the scheduler: frees the names of a process that ended and lets go of its locks, given its own
  // PID object. It goes through all locks, since there are only ever a few.
  static releaseOwnedBy(pid) {
    for (const entry of byPid.get(pid) ?? []) {
      byName.delete(Type.encodeHashedKey(entry.name));
    }

    byPid.delete(pid);

    for (const [key, lock] of locks) {
      removeHolder(key, lock, pid);
    }
  }

  // Frees all names and locks.
  static reset() {
    byName.clear();
    byPid.clear();
    locks.clear();
  }

  // Makes the process with the given own PID object let go of the lock on the resource. Does nothing
  // when the process doesn't hold it, or its holders gave another requester ID.
  static unlock(resourceId, requesterId, pid) {
    const key = Type.encodeHashedKey(resourceId);
    const lock = locks.get(key);

    if (
      lock !== undefined &&
      Interpreter.isStrictlyEqual(lock.requesterId, requesterId)
    ) {
      removeHolder(key, lock, pid);
    }
  }

  // Frees the name. Does nothing when nobody has it.
  static unregister(name) {
    const key = Type.encodeHashedKey(name);
    const entry = byName.get(key);

    if (entry === undefined) {
      return;
    }

    byName.delete(key);

    const entries = byPid.get(entry.pid);
    entries.delete(entry);

    if (entries.size === 0) {
      byPid.delete(entry.pid);
    }
  }
}

const $ = GlobalNames;
