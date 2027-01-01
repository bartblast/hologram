"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import * as ElixirErlangError from "../../../assets/js/elixir/erlang_error.mjs";
import * as ElixirFunctionClauseError from "../../../assets/js/elixir/function_clause_error.mjs";
import * as ElixirProtocolUndefinedError from "../../../assets/js/elixir/protocol/undefined_error.mjs";
import ErrorPorts from "../../../assets/js/elixir/error_ports.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

// Client-only: it registers the hand ports that error reporting needs, which the server doesn't have.
describe("ErrorPorts", () => {
  // Global module proxies, so each is put back the way it was found: a proxy left behind here
  // would answer for its module in every file that runs after this one.
  const MODULES = [
    "Elixir_ErlangError",
    "Elixir_FunctionClauseError",
    "Elixir_Protocol_UndefinedError",
  ];

  const ENTRIES = [
    ["ErlangError", "normalize/2", "public", ElixirErlangError["normalize/2"]],
    [
      "FunctionClauseError",
      "blame/2",
      "public",
      ElixirFunctionClauseError["blame/2"],
    ],
    [
      "FunctionClauseError",
      "message/1",
      "public",
      ElixirFunctionClauseError["message/1"],
    ],
    [
      "Protocol.UndefinedError",
      "message/1",
      "public",
      ElixirProtocolUndefinedError["message/1"],
    ],
  ];

  const deps = {
    Bitstring,
    HologramBoxedError,
    Interpreter,
    Type,
    WaitingCall,
  };

  let originalEntries;
  let originals;

  beforeEach(() => {
    originalEntries = ErrorPorts.entries;
    ErrorPorts.entries = ENTRIES;

    originals = Object.fromEntries(
      MODULES.map((name) => [name, globalThis[name]]),
    );

    MODULES.forEach((name) => delete globalThis[name]);
  });

  afterEach(() => {
    ErrorPorts.entries = originalEntries;
    ErrorPorts.provideDeps(deps);

    MODULES.forEach((name) => {
      if (originals[name] === undefined) {
        delete globalThis[name];
      } else {
        globalThis[name] = originals[name];
      }
    });
  });

  describe("define()", () => {
    it("makes the functions of the entries callable through their Elixir modules", () => {
      ErrorPorts.define();

      assert.deepStrictEqual(
        MODULES.map((name) => [...globalThis[name].__exports__].sort()),
        [["normalize/2"], ["blame/2", "message/1"], ["message/1"]],
      );

      assert.deepStrictEqual(
        globalThis.Elixir_ErlangError["normalize/2"](
          Type.atom("badarith"),
          Type.list(),
        ),
        Type.errorStruct(
          "ArithmeticError",
          "bad argument in arithmetic expression",
        ),
      );
    });
  });

  describe("provideDeps()", () => {
    it("sets the classes the ports use", () => {
      class GivenType extends Type {
        static bitstring(text) {
          return `given ${text}`;
        }
      }

      ErrorPorts.provideDeps({...deps, Type: GivenType});
      ErrorPorts.define();

      const struct = Type.map([[Type.atom("function"), Type.nil()]]);

      assert.equal(
        globalThis.Elixir_FunctionClauseError["message/1"](struct),
        "given no function clause matches",
      );
    });
  });
});
