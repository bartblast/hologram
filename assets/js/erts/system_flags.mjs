"use strict";

import Type from "../type.mjs";

// The state that :erlang.system_flag/2 changes, for the whole page. The backtrace_depth flag is in
// CallStack, where the stacktraces read it.
export default class SystemFlags {
  // The CPU topology set with the cpu_topology flag, or null: the sorted list the internal_cpu_topology
  // flag keeps, and what :erlang.format_cpu_topology/1 makes of it, as {internal: ..., formatted: ...}.
  static cpuTopology = null;

  // Only kept, since the client has no microstate accounting.
  static microstateAccounting = false;

  // Only kept, since the client doesn't hold system requests back. It's the default of a BEAM with one
  // scheduler.
  static outstandingSystemRequestsLimit = 2;

  // Only kept, since the client has no seq_trace tokens: the PID of a process, or null for none. The
  // process can have ended, until system_info/1 reads the item and drops it.
  static sequentialTracer = null;

  // Only kept, since the client logs to the console: undefined or a local PID, or null for the default,
  // logger.
  static systemLogger = null;

  // Only kept, since the client has no traces to use it in.
  static traceControlWord = 0;

  // How many times each process holds what a flag turns on, by the PID's map key for each kind: the
  // two kinds of blocks of the multi_scheduling flag, and the scheduler_wall_time flag. A process that
  // holds none isn't there.
  static #holds = {
    block: new Map(),
    block_normal: new Map(),
    scheduler_wall_time: new Map(),
  };

  // The defaults of process flags that were changed, as boxed values by the flag's name: a flag that
  // isn't there still has the BEAM's own default.
  static #processDefaults = new Map();

  // The default the BEAM starts with for a process flag, or null for an unknown flag. For a flag that has
  // a system flag, it stays the default of the processes that ran before the system flag changed.
  // trap_exit and monitor_nodes aren't here, since :erlang.process_flag/2 handles them on its own.
  static builtInProcessDefault(name) {
    switch (name) {
      case "async_dist":
      case "sensitive":
        return Type.boolean(false);

      case "error_handler":
        return Type.atom("error_handler");

      case "fullsweep_after":
        return Type.integer(65535);

      case "max_heap_size":
        return Type.map([
          [Type.atom("size"), Type.integer(0)],
          [Type.atom("error_logger"), Type.boolean(true)],
          [Type.atom("include_shared_binaries"), Type.boolean(false)],
          [Type.atom("kill"), Type.boolean(true)],
        ]);

      case "message_queue_data":
        return Type.atom("on_heap");

      case "min_bin_vheap_size":
        return Type.integer(46422);

      case "min_heap_size":
        return Type.integer(233);

      case "priority":
        return Type.atom("normal");

      case "save_calls":
      case "scheduler":
        return Type.integer(0);

      default:
        return null;
    }
  }

  // The flags a new process starts with: a new map of the changed defaults, or null when there are none.
  static changedProcessFlags() {
    return $.#processDefaults.size === 0 ? null : new Map($.#processDefaults);
  }

  // Adds one hold of the kind for the process.
  static hold(kind, pid) {
    const counts = $.#holds[kind];
    const key = Type.encodeMapKey(pid);

    counts.set(key, (counts.get(key) ?? 0) + 1);
  }

  // Whether any process holds the kind.
  static isHeld(kind) {
    return $.#holds[kind].size > 0;
  }

  // The state of the multi_scheduling flag, as its atom's name
  static multiSchedulingState() {
    if ($.isHeld("block")) {
      return "blocked";
    }

    return $.isHeld("block_normal") ? "blocked_normal" : "enabled";
  }

  static processDefault(name) {
    return $.#processDefaults.get(name) ?? $.builtInProcessDefault(name);
  }

  // The value of a flag of the process, or null for an unknown flag. The name is checked first, since an
  // unknown one can be the name of a monitor_nodes counter, which is kept with the flags.
  static processFlag(process, name) {
    const defaultValue = $.builtInProcessDefault(name);

    return defaultValue === null
      ? null
      : (process.flags?.get(name) ?? defaultValue);
  }

  // Takes one hold of the kind off the process. Does nothing when it has none.
  static release(kind, pid) {
    const counts = $.#holds[kind];
    const key = Type.encodeMapKey(pid);
    const count = counts.get(key) ?? 0;

    if (count > 1) {
      counts.set(key, count - 1);
    } else {
      counts.delete(key);
    }
  }

  // For the scheduler: drops what belongs to any process, for when the PIDs start over.
  static releaseAllHeld() {
    for (const counts of Object.values($.#holds)) {
      counts.clear();
    }

    $.sequentialTracer = null;

    if ($.systemLogger !== null && Type.isPid($.systemLogger)) {
      $.systemLogger = null;
    }
  }

  // For the scheduler: drops what belongs to a process that ended, except the sequential tracer, which
  // system_info/1 drops. The BEAM puts the system logger back only when it next logs something.
  static releaseHeldBy(pid) {
    const key = Type.encodeMapKey(pid);
    for (const counts of Object.values($.#holds)) {
      counts.delete(key);
    }

    if ($.systemLogger !== null && Type.encodeMapKey($.systemLogger) === key) {
      $.systemLogger = null;
    }
  }

  static reset() {
    $.releaseAllHeld();
    $.#processDefaults.clear();
    $.cpuTopology = null;
    $.microstateAccounting = false;
    $.outstandingSystemRequestsLimit = 2;
    $.systemLogger = null;
    $.traceControlWord = 0;
  }

  static setProcessDefault(name, value) {
    $.#processDefaults.set(name, value);
  }
}

const $ = SystemFlags;
