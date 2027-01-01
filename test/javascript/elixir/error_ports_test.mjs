"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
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

  const deps = {
    Bitstring,
    HologramBoxedError,
    Interpreter,
    Type,
    WaitingCall,
  };

  let originals;

  beforeEach(() => {
    originals = Object.fromEntries(
      MODULES.map((name) => [name, globalThis[name]]),
    );

    MODULES.forEach((name) => delete globalThis[name]);
  });

  afterEach(() => {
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
    it("makes the ported functions callable through their Elixir modules", () => {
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
