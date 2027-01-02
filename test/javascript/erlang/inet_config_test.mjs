"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Inet_Config from "../../../assets/js/erlang/inet_config.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/inet_config_test.exs
// Always update both together.

describe("Erlang_Inet_Config", () => {
  describe("do_load_resolv/2", () => {
    const do_load_resolv = Erlang_Inet_Config["do_load_resolv/2"];
    const osType = Type.tuple([Type.atom("unix"), Type.atom("linux")]);

    it("returns ok", () => {
      const result = do_load_resolv(osType, Type.atom("shortnames"));

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    // Client-only: the server would load the resolver files of the machine into the VM.
    it("returns ok for long names, with no files to read", () => {
      const result = do_load_resolv(osType, Type.atom("longnames"));

      assert.deepStrictEqual(result, Type.atom("ok"));
    });
  });
});
