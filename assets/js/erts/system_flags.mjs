"use strict";

import Type from "../type.mjs";

// The state that :erlang.system_flag/2 changes, for the whole page. The backtrace_depth flag is in
// CallStack, where the stacktraces read it.
export default class SystemFlags {
  // The defaults of process flags that were changed, as boxed values by the flag's name: a flag that
  // isn't there still has the BEAM's own default.
  static #processDefaults = new Map();

  // The default the BEAM starts with for a process flag that has a system flag. It stays the default of
  // the processes that ran before the system flag changed.
  static builtInProcessDefault(name) {
    switch (name) {
      case "fullsweep_after":
        return Type.integer(65535);

      case "max_heap_size":
        return Type.map([
          [Type.atom("size"), Type.integer(0)],
          [Type.atom("error_logger"), Type.boolean(true)],
          [Type.atom("include_shared_binaries"), Type.boolean(false)],
          [Type.atom("kill"), Type.boolean(true)],
        ]);

      case "min_bin_vheap_size":
        return Type.integer(46422);

      case "min_heap_size":
        return Type.integer(233);
    }
  }

  // The flags a new process starts with: a new map of the changed defaults, or null when there are none.
  static changedProcessFlags() {
    return $.#processDefaults.size === 0 ? null : new Map($.#processDefaults);
  }

  static processDefault(name) {
    return $.#processDefaults.get(name) ?? $.builtInProcessDefault(name);
  }

  static reset() {
    $.#processDefaults.clear();
  }

  static setProcessDefault(name, value) {
    $.#processDefaults.set(name, value);
  }
}

const $ = SystemFlags;
