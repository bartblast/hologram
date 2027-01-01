"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Logger from "../../../assets/js/erlang/logger.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: log_remote/4 is private on the server and sends the message to another node, so this test
// has no Elixir consistency test. The module's compiled functions are tested in
// test/elixir/hologram/compiler/bytecode/otp_servers_test.exs.

describe("Erlang_Logger", () => {
  it("log_remote/4", () => {
    const result = Erlang_Logger["log_remote/4"](
      Type.atom("my_node@my_host"),
      Type.atom("error"),
      Type.tuple([Type.atom("string"), Type.bitstring("my message")]),
      Type.map(),
    );

    assert.deepStrictEqual(result, Type.atom("ok"));
  });
});
