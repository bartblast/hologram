"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import SystemFlags from "../../../assets/js/erts/system_flags.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const maxHeapSize = Type.map([
  [Type.atom("size"), Type.integer(0)],
  [Type.atom("error_logger"), Type.boolean(true)],
  [Type.atom("include_shared_binaries"), Type.boolean(false)],
  [Type.atom("kill"), Type.boolean(true)],
]);

describe("SystemFlags", () => {
  // The root afterEach hook resets the flags.

  it("is exposed on ERTS", () => {
    assert.strictEqual(ERTS.systemFlags, SystemFlags);
  });

  describe("builtInProcessDefault()", () => {
    it("gives the BEAM's own defaults, also after a change", () => {
      SystemFlags.setProcessDefault("min_heap_size", Type.integer(376));

      for (const [name, expected] of [
        ["async_dist", Type.boolean(false)],
        ["error_handler", Type.atom("error_handler")],
        ["fullsweep_after", Type.integer(65535)],
        ["max_heap_size", maxHeapSize],
        ["message_queue_data", Type.atom("on_heap")],
        ["min_bin_vheap_size", Type.integer(46422)],
        ["min_heap_size", Type.integer(233)],
        ["priority", Type.atom("normal")],
        ["save_calls", Type.integer(0)],
        ["scheduler", Type.integer(0)],
        ["sensitive", Type.boolean(false)],
      ]) {
        assert.deepStrictEqual(
          SystemFlags.builtInProcessDefault(name),
          expected,
        );
      }
    });

    it("is null for an unknown flag", () => {
      for (const name of ["my_flag", "trap_exit", null]) {
        assert.isNull(SystemFlags.builtInProcessDefault(name));
      }
    });
  });

  describe("changedProcessFlags()", () => {
    it("is null when nothing was changed", () => {
      assert.isNull(SystemFlags.changedProcessFlags());
    });

    it("gives a new map of only the changed defaults", () => {
      SystemFlags.setProcessDefault("min_heap_size", Type.integer(376));

      const flags = SystemFlags.changedProcessFlags();
      const expected = new Map([["min_heap_size", Type.integer(376)]]);

      assert.deepStrictEqual(flags, expected);

      flags.set("fullsweep_after", Type.integer(1));

      assert.deepStrictEqual(SystemFlags.changedProcessFlags(), expected);
    });
  });

  describe("hold() and release()", () => {
    const pid1 = Type.pid("my_node@my_host", [0, 11, 222]);
    const pid2 = Type.pid("my_node@my_host", [0, 12, 222]);

    it("count the holds of each process and kind on their own", () => {
      SystemFlags.hold("block", pid1);
      SystemFlags.hold("block", pid1);
      SystemFlags.hold("block", pid2);

      assert.isTrue(SystemFlags.isHeld("block"));
      assert.isFalse(SystemFlags.isHeld("block_normal"));
      assert.isFalse(SystemFlags.isHeld("scheduler_wall_time"));

      SystemFlags.release("block", pid2);
      SystemFlags.release("block", pid2);
      SystemFlags.release("block", pid1);

      assert.isTrue(SystemFlags.isHeld("block"));

      SystemFlags.release("block", pid1);

      assert.isFalse(SystemFlags.isHeld("block"));
    });

    it("match a copy of the PID", () => {
      SystemFlags.hold("block", pid1);
      SystemFlags.release("block", Type.pid("my_node@my_host", [0, 11, 222]));

      assert.isFalse(SystemFlags.isHeld("block"));
    });
  });

  describe("multiSchedulingState()", () => {
    const pid = Type.pid("my_node@my_host", [0, 11, 222]);

    it("is enabled when nothing is held", () => {
      assert.strictEqual(SystemFlags.multiSchedulingState(), "enabled");
    });

    it("is blocked_normal with only a normal block", () => {
      SystemFlags.hold("block_normal", pid);

      assert.strictEqual(SystemFlags.multiSchedulingState(), "blocked_normal");
    });

    it("is blocked with blocks of both kinds", () => {
      SystemFlags.hold("block_normal", pid);
      SystemFlags.hold("block", pid);

      assert.strictEqual(SystemFlags.multiSchedulingState(), "blocked");
    });
  });

  describe("processDefault()", () => {
    it("gives the BEAM's own default until it's changed", () => {
      assert.deepStrictEqual(
        SystemFlags.processDefault("fullsweep_after"),
        Type.integer(65535),
      );

      SystemFlags.setProcessDefault("fullsweep_after", Type.integer(0));

      assert.deepStrictEqual(
        SystemFlags.processDefault("fullsweep_after"),
        Type.integer(0),
      );
    });
  });

  describe("processFlag()", () => {
    it("gives the value the process has", () => {
      const flags = new Map([["min_heap_size", Type.integer(376)]]);

      assert.deepStrictEqual(
        SystemFlags.processFlag({flags}, "min_heap_size"),
        Type.integer(376),
      );
    });

    it("gives the BEAM's own default for a flag the process doesn't have", () => {
      SystemFlags.setProcessDefault("min_heap_size", Type.integer(376));

      for (const flags of [null, new Map()]) {
        assert.deepStrictEqual(
          SystemFlags.processFlag({flags}, "min_heap_size"),
          Type.integer(233),
        );
      }
    });

    it("is null for an unknown flag, also when it's the name of a counter", () => {
      const flags = new Map([["monitor_nodes", Type.integer(1)]]);

      for (const name of ["monitor_nodes", "my_flag", null]) {
        assert.isNull(SystemFlags.processFlag({flags}, name));
      }
    });
  });

  describe("releasing what belongs to processes", () => {
    const kinds = ["block", "block_normal", "scheduler_wall_time"];
    const pid = Type.pid("my_node@my_host", [0, 11, 222]);
    const otherPid = Type.pid("my_node@my_host", [0, 12, 222]);

    beforeEach(() => {
      for (const kind of kinds) {
        SystemFlags.hold(kind, pid);
        SystemFlags.hold(kind, pid);
      }

      SystemFlags.sequentialTracer = pid;
      SystemFlags.systemLogger = pid;
    });

    it("releaseHeldBy() drops what belongs to the process, but not the sequential tracer", () => {
      SystemFlags.releaseHeldBy(pid);

      for (const kind of kinds) {
        assert.isFalse(SystemFlags.isHeld(kind));
      }

      assert.strictEqual(SystemFlags.sequentialTracer, pid);
      assert.isNull(SystemFlags.systemLogger);
    });

    it("releaseHeldBy() leaves what belongs to another process", () => {
      SystemFlags.releaseHeldBy(otherPid);

      for (const kind of kinds) {
        assert.isTrue(SystemFlags.isHeld(kind));
      }

      assert.strictEqual(SystemFlags.sequentialTracer, pid);
      assert.strictEqual(SystemFlags.systemLogger, pid);
    });

    it("releaseAllHeld() drops what belongs to any process", () => {
      SystemFlags.hold("block", otherPid);
      SystemFlags.releaseAllHeld();

      for (const kind of kinds) {
        assert.isFalse(SystemFlags.isHeld(kind));
      }

      assert.isNull(SystemFlags.sequentialTracer);
      assert.isNull(SystemFlags.systemLogger);
    });

    it("both leave a system logger that isn't a process", () => {
      const undefinedAtom = Type.atom("undefined");
      SystemFlags.systemLogger = undefinedAtom;

      SystemFlags.releaseHeldBy(pid);
      SystemFlags.releaseAllHeld();

      assert.strictEqual(SystemFlags.systemLogger, undefinedAtom);
    });
  });

  it("reset()", () => {
    SystemFlags.setProcessDefault("fullsweep_after", Type.integer(0));

    SystemFlags.cpuTopology = {
      internal: Type.list([Type.integer(1)]),
      formatted: Type.list([Type.integer(2)]),
    };

    SystemFlags.microstateAccounting = true;
    SystemFlags.outstandingSystemRequestsLimit = 5;
    SystemFlags.traceControlWord = 5;

    const pid = Type.pid("my_node@my_host", [0, 11, 222]);
    SystemFlags.hold("block", pid);
    SystemFlags.sequentialTracer = pid;
    SystemFlags.systemLogger = Type.atom("undefined");

    SystemFlags.reset();

    assert.isNull(SystemFlags.changedProcessFlags());
    assert.isNull(SystemFlags.cpuTopology);
    assert.isFalse(SystemFlags.microstateAccounting);
    assert.strictEqual(SystemFlags.outstandingSystemRequestsLimit, 2);
    assert.strictEqual(SystemFlags.traceControlWord, 0);
    assert.isFalse(SystemFlags.isHeld("block"));
    assert.isNull(SystemFlags.sequentialTracer);
    assert.isNull(SystemFlags.systemLogger);

    assert.deepStrictEqual(
      SystemFlags.processDefault("fullsweep_after"),
      Type.integer(65535),
    );
  });
});
