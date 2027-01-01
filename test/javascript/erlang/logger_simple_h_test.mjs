"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Logger_Simple_H from "../../../assets/js/erlang/logger_simple_h.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Erlang_Logger_Simple_H", () => {
  describe("log/2", () => {
    const log = Erlang_Logger_Simple_H["log/2"];

    afterEach(() => {
      StandardDevices.terminal = null;
      StandardDevices.reset();
    });

    // Client-only: the server's function prints to the OS process's stdout, in another form.
    it("prints the event in Erlang syntax and returns ok", () => {
      const writes = [];

      StandardDevices.terminal = {write: (...args) => writes.push(args)};

      const event = Type.map([
        [
          Type.atom("msg"),
          Type.tuple([Type.atom("string"), Type.bitstring("abc")]),
        ],
      ]);

      assert.deepStrictEqual(log(event, Type.map()), Type.atom("ok"));

      assert.deepStrictEqual(writes, [
        ['#{msg => {string,<<"abc">>}}\n', "user"],
      ]);
    });
  });
});
