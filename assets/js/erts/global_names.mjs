"use strict";

import ERTS from "../erts.mjs";
import Type from "../type.mjs";

// The global names of the client's processes, which global's ETS tables global_names and
// global_pid_names keep on the BEAM. No other node is ever connected, so the names are the ones of
// this page load. Checking the arguments and whether a name may be taken is the ports' job
// (erlang/global.mjs), which reach this through ERTS.globalNames.
//
// A name can be any term. Names match exactly, as the keys of an ETS set do, so 1 and 1.0 are two
// names. A process can have more than one.

// The registered names by their hashed key, since an ETS set hashes its keys (see
// Type.encodeHashedKey()). An entry is {name, pid}, with the process's own PID object.
const byName = new Map();

// The entries of each process that has any, oldest first, by the process's own PID object.
const byPid = new Map();

export default class GlobalNames {
  // Made public to make tests easier
  static byPid = byPid;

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

  // For the scheduler: frees the names of a process that ended, given its own PID object.
  static releaseOwnedBy(pid) {
    for (const entry of byPid.get(pid) ?? []) {
      byName.delete(Type.encodeHashedKey(entry.name));
    }

    byPid.delete(pid);
  }

  // Frees all names.
  static reset() {
    byName.clear();
    byPid.clear();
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
