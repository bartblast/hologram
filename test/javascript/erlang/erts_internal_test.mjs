"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_internal_test.exs
// Always update both together.

describe("Erlang_Erts_Internal", () => {
  describe("cmp_term/2", () => {
    const cmpTerm = Erlang_Erts_Internal["cmp_term/2"];

    it("equal terms", () => {
      const term = () =>
        Type.tuple([Type.integer(1), Type.list([Type.atom("a")])]);

      const result = cmpTerm(term(), term());

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("integer before a float, even a smaller one", () => {
      const result = cmpTerm(Type.integer(2), Type.float(1.0));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("float after an integer, even a bigger one", () => {
      const result = cmpTerm(Type.float(1.0), Type.integer(2));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("floats by value", () => {
      const result = cmpTerm(Type.float(1.5), Type.float(2.5));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("-0.0 before 0.0", () => {
      const result = cmpTerm(Type.float(-0.0), Type.float(0.0));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("list items exactly", () => {
      const result = cmpTerm(
        Type.list([Type.integer(1)]),
        Type.list([Type.float(1.0)]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("tuple items exactly", () => {
      const result = cmpTerm(
        Type.tuple([Type.float(1.0)]),
        Type.tuple([Type.integer(1)]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("map values exactly", () => {
      const result = cmpTerm(
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        Type.map([[Type.atom("a"), Type.float(1.0)]]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("map keys exactly", () => {
      const result = cmpTerm(
        Type.map([[Type.integer(1), Type.atom("a")]]),
        Type.map([[Type.float(1.0), Type.atom("a")]]),
      );

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("number before atom", () => {
      const result = cmpTerm(Type.atom("a"), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("atom before tuple", () => {
      const result = cmpTerm(Type.atom("a"), Type.tuple([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("tuple before map", () => {
      const result = cmpTerm(Type.map(), Type.tuple([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("map before list", () => {
      const result = cmpTerm(Type.map(), Type.list([Type.atom("a")]));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("list before bitstring", () => {
      const result = cmpTerm(Type.charlist("a"), Type.bitstring("a"));

      assert.deepStrictEqual(result, Type.integer(-1));
    });
  });

  describe("perf_counter_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["perf_counter_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });

  describe("time_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["time_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });
});
