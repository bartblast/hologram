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
        ["fullsweep_after", Type.integer(65535)],
        ["max_heap_size", maxHeapSize],
        ["min_bin_vheap_size", Type.integer(46422)],
        ["min_heap_size", Type.integer(233)],
      ]) {
        assert.deepStrictEqual(
          SystemFlags.builtInProcessDefault(name),
          expected,
        );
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

  it("reset()", () => {
    SystemFlags.setProcessDefault("fullsweep_after", Type.integer(0));

    SystemFlags.cpuTopology = {
      internal: Type.list([Type.integer(1)]),
      formatted: Type.list([Type.integer(2)]),
    };

    SystemFlags.microstateAccounting = true;
    SystemFlags.outstandingSystemRequestsLimit = 5;
    SystemFlags.traceControlWord = 5;

    SystemFlags.reset();

    assert.isNull(SystemFlags.changedProcessFlags());
    assert.isNull(SystemFlags.cpuTopology);
    assert.isFalse(SystemFlags.microstateAccounting);
    assert.strictEqual(SystemFlags.outstandingSystemRequestsLimit, 2);
    assert.strictEqual(SystemFlags.traceControlWord, 0);

    assert.deepStrictEqual(
      SystemFlags.processDefault("fullsweep_after"),
      Type.integer(65535),
    );
  });
});
