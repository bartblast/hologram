"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Net_Kernel from "../../../assets/js/erlang/net_kernel.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/net_kernel_test.exs
// Always update both together.

describe("Erlang_Net_Kernel", () => {
  describe("dflag_unicode_io/1", () => {
    const dflag_unicode_io = Erlang_Net_Kernel["dflag_unicode_io/1"];

    it("returns true for a PID of the own node", () => {
      assertBoxedTrue(dflag_unicode_io(ERTS.INIT_PID));
    });

    it("returns false for a PID of a node that isn't connected", () => {
      const pid = Type.pid("my_node@my_host", [1, 0, 1]);

      assertBoxedFalse(dflag_unicode_io(pid));
    });

    it("raises ArgumentError if the argument is not a PID", () => {
      for (const arg of [Type.atom("user"), Type.integer(1)]) {
        assertBoxedError(
          () => dflag_unicode_io(arg),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("error frame carries args and no error_info", () => {
      const arg = Type.integer(1);

      try {
        dflag_unicode_io(arg);
        assert.fail("expected an error");
      } catch (error) {
        const [frame] = error.stacktrace;

        assert.strictEqual(frame.module, "net_kernel");
        assert.strictEqual(frame.function, "dflag_unicode_io");
        assert.deepStrictEqual(frame.arityOrArgs, Type.list([arg]));
        assert.isNull(frame.errorInfo);
      }
    });
  });
});
