"use strict";

import {
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_String from "../../../assets/js/erlang/string.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/string_test.exs
// Always update both together.

describe("Erlang_String", () => {
  describe("list_to_float/1", () => {
    const list_to_float = Erlang_String["list_to_float/1"];

    const floatCodes = Type.listToArray(Type.charlist("1.5"));
    const noFloat = Type.tuple([Type.atom("error"), Type.atom("no_float")]);

    it("float without sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5")),
        Type.tuple([Type.float(1.5), Type.list()]),
      );
    });

    it("float with plus sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("+1.5")),
        Type.tuple([Type.float(1.5), Type.list()]),
      );
    });

    it("float with minus sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("-1.5")),
        Type.tuple([Type.float(-1.5), Type.list()]),
      );
    });

    it("negative zero", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("-0.0")),
        Type.tuple([Type.float(-0.0), Type.list()]),
      );
    });

    it("comma as the decimal separator", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1,5")),
        Type.tuple([Type.float(1.5), Type.list()]),
      );
    });

    it("exponent without sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5e3")),
        Type.tuple([Type.float(1500.0), Type.list()]),
      );
    });

    it("exponent with sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5E-3")),
        Type.tuple([Type.float(0.0015), Type.list()]),
      );
    });

    it("comma and exponent", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1,5e2")),
        Type.tuple([Type.float(150.0), Type.list()]),
      );
    });

    it("rest after the fraction", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5 abc")),
        Type.tuple([Type.float(1.5), Type.charlist(" abc")]),
      );
    });

    it("rest after the exponent", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5e3.2")),
        Type.tuple([Type.float(1500.0), Type.charlist(".2")]),
      );
    });

    it("rest that starts with a sign", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5-3")),
        Type.tuple([Type.float(1.5), Type.charlist("-3")]),
      );
    });

    it("rest that starts with a decimal separator", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5.5")),
        Type.tuple([Type.float(1.5), Type.charlist(".5")]),
      );
    });

    it("exponent marker without digits", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5e")),
        Type.tuple([Type.float(1.5), Type.charlist("e")]),
      );
    });

    it("exponent marker and sign without digits", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5e+")),
        Type.tuple([Type.float(1.5), Type.charlist("e+")]),
      );
    });

    it("exponent marker followed by another character", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5eX")),
        Type.tuple([Type.float(1.5), Type.charlist("eX")]),
      );
    });

    it("value too small for a float", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.charlist("1.5e-400")),
        Type.tuple([Type.float(0.0), Type.list()]),
      );
    });

    it("value too large for a float", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("1.5e400")), noFloat);
    });

    it("no fraction digits", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("1.")), noFloat);
    });

    it("no fraction digits before the exponent", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("1.e5")), noFloat);
    });

    it("no integer digits", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist(".5")), noFloat);
    });

    it("integer", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("1")), noFloat);
    });

    it("integer with exponent", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("1e5")), noFloat);
    });

    it("only a sign", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("-")), noFloat);
    });

    it("two signs", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist("--1.5")), noFloat);
    });

    it("leading whitespace", () => {
      assertBoxedStrictEqual(list_to_float(Type.charlist(" 1.5")), noFloat);
    });

    it("non-integer element right after the float", () => {
      const list = Type.list([...floatCodes, Type.atom("a")]);

      assertBoxedStrictEqual(
        list_to_float(list),
        Type.tuple([Type.float(1.5), Type.list([Type.atom("a")])]),
      );
    });

    it("integer element above a byte right after the float", () => {
      // The low byte of 304 is the character 0
      const list = Type.list([...floatCodes, Type.integer(304)]);

      assertBoxedStrictEqual(
        list_to_float(list),
        Type.tuple([Type.float(1.5), Type.list([Type.integer(304)])]),
      );
    });

    it("non-integer element before the float ends", () => {
      const list = Type.list([Type.integer(49), Type.atom("a")]);

      assertBoxedStrictEqual(list_to_float(list), noFloat);
    });

    it("improper list with the tail right after the float", () => {
      const list = Type.improperList([...floatCodes, Type.atom("a")]);

      assertBoxedStrictEqual(
        list_to_float(list),
        Type.tuple([Type.float(1.5), Type.atom("a")]),
      );
    });

    it("improper list with a digit as the tail", () => {
      const list = Type.improperList([...floatCodes, Type.integer(50)]);

      assertBoxedStrictEqual(
        list_to_float(list),
        Type.tuple([Type.float(1.5), Type.integer(50)]),
      );
    });

    it("improper list that ends before the float does", () => {
      const list = Type.improperList([Type.integer(49), Type.atom("a")]);

      assertBoxedStrictEqual(list_to_float(list), noFloat);
    });

    it("empty list", () => {
      assertBoxedStrictEqual(list_to_float(Type.list()), noFloat);
    });

    it("not a list", () => {
      assertBoxedStrictEqual(
        list_to_float(Type.bitstring("1.5")),
        Type.tuple([Type.atom("error"), Type.atom("not_a_list")]),
      );
    });
  });
});
