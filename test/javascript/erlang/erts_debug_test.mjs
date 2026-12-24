"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  contextFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Erts_Debug from "../../../assets/js/erlang/erts_debug.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_debug_test.exs
// Always update both together.

describe("Erlang_Erts_Debug", () => {
  describe("same/2", () => {
    const same = Erlang_Erts_Debug["same/2"];

    const buildCapture = (name) =>
      Type.functionCapture(":lists", name, 2, [], contextFixture());

    const buildList = () => Type.list([Type.integer(1), Type.integer(2)]);

    const buildLocalPid = (id) =>
      Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        id,
        0,
        ERTS.nodeTable.clientCreation,
      ]);

    const buildLocalPort = (id) =>
      Type.port(ERTS.nodeTable.CLIENT_NODE, [
        id,
        ERTS.nodeTable.clientCreation,
      ]);

    it("the same atom", () => {
      assertBoxedTrue(same(Type.atom("abc"), Type.atom("abc")));
    });

    it("different atoms", () => {
      assertBoxedFalse(same(Type.atom("abc"), Type.atom("xyz")));
    });

    it("equal small integers", () => {
      assertBoxedTrue(same(Type.integer(123), Type.integer(123)));
    });

    it("different small integers", () => {
      assertBoxedFalse(same(Type.integer(123), Type.integer(234)));
    });

    it("integer and equal float", () => {
      assertBoxedFalse(same(Type.integer(1), Type.float(1.0)));
    });

    it("the same float variable", () => {
      const float = Type.float(1.5);

      assertBoxedTrue(same(float, float));
    });

    it("equal floats built apart", () => {
      assertBoxedFalse(same(Type.float(1.5), Type.float(1.5)));
    });

    it("empty lists", () => {
      assertBoxedTrue(same(Type.list(), Type.list()));
    });

    it("the same list variable", () => {
      const list = buildList();

      assertBoxedTrue(same(list, list));
    });

    it("equal lists built apart", () => {
      assertBoxedFalse(same(buildList(), buildList()));
    });

    it("tail of a list and the list it was built on", () => {
      const tail = buildList();
      const list = Type.improperList([Type.integer(0), tail]);

      assertBoxedTrue(same(Type.listTail(list), tail));
    });

    it("empty tuples built apart", () => {
      assertBoxedTrue(same(Type.tuple(), Type.tuple()));
    });

    it("the same non-empty tuple variable", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      assertBoxedTrue(same(tuple, tuple));
    });

    it("equal non-empty tuples built apart", () => {
      assertBoxedFalse(
        same(Type.tuple([Type.integer(1)]), Type.tuple([Type.integer(1)])),
      );
    });

    it("empty and non-empty tuple", () => {
      assertBoxedFalse(same(Type.tuple(), Type.tuple([Type.integer(1)])));
    });

    it("equal maps built apart", () => {
      assertBoxedFalse(same(Type.map(), Type.map()));
    });

    it("equal binaries built apart", () => {
      assertBoxedFalse(same(Type.bitstring(""), Type.bitstring("")));
    });

    it("equal local pids built apart", () => {
      assertBoxedTrue(same(buildLocalPid(5), buildLocalPid(5)));
    });

    it("different local pids", () => {
      assertBoxedFalse(same(buildLocalPid(5), buildLocalPid(6)));
    });

    it("equal pids of another node built apart", () => {
      assertBoxedFalse(
        same(Type.pid("a@host", [5, 0, 7]), Type.pid("a@host", [5, 0, 7])),
      );
    });

    it("equal local ports built apart", () => {
      assertBoxedTrue(same(buildLocalPort(5), buildLocalPort(5)));
    });

    it("equal ports of another node built apart", () => {
      assertBoxedFalse(
        same(Type.port("a@host", [5, 7]), Type.port("a@host", [5, 7])),
      );
    });

    it("equal references built apart", () => {
      const buildReference = () =>
        Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation,
          [3, 2, 1],
        );

      assertBoxedFalse(same(buildReference(), buildReference()));
    });

    it("equal external captures built apart", () => {
      assertBoxedTrue(same(buildCapture("map"), buildCapture("map")));
    });

    it("different external captures", () => {
      assertBoxedFalse(same(buildCapture("map"), buildCapture("filter")));
    });
  });

  describe("unaligned_bitstring/2", () => {
    const unalignedBitstring = Erlang_Erts_Debug["unaligned_bitstring/2"];

    it("binary", () => {
      const binary = Type.bitstring("ab");

      assertBoxedStrictEqual(
        unalignedBitstring(binary, Type.integer(3)),
        Type.bitstring("ab"),
      );
    });

    it("bitstring that isn't a binary", () => {
      const bitstring = Type.bitstring([1, 0, 1]);

      assertBoxedStrictEqual(
        unalignedBitstring(bitstring, Type.integer(3)),
        Type.bitstring([1, 0, 1]),
      );
    });

    it("empty binary", () => {
      const binary = Type.bitstring("");

      assertBoxedStrictEqual(
        unalignedBitstring(binary, Type.integer(3)),
        Type.bitstring(""),
      );
    });

    it("lowest offset", () => {
      const binary = Type.bitstring("ab");

      assertBoxedStrictEqual(
        unalignedBitstring(binary, Type.integer(1)),
        Type.bitstring("ab"),
      );
    });

    it("highest offset", () => {
      const binary = Type.bitstring("ab");

      assertBoxedStrictEqual(
        unalignedBitstring(binary, Type.integer(7)),
        Type.bitstring("ab"),
      );
    });

    it("raises ArgumentError if the first argument is not a bitstring", () => {
      assertBoxedError(
        () => unalignedBitstring(Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the offset is zero", () => {
      assertBoxedError(
        () => unalignedBitstring(Type.bitstring("ab"), Type.integer(0)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the offset is negative", () => {
      assertBoxedError(
        () => unalignedBitstring(Type.bitstring("ab"), Type.integer(-1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the offset is past 7", () => {
      assertBoxedError(
        () => unalignedBitstring(Type.bitstring("ab"), Type.integer(8)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the offset is not an integer", () => {
      assertBoxedError(
        () => unalignedBitstring(Type.bitstring("ab"), Type.float(1.0)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and no error_info", () => {
      const args = [Type.atom("abc"), Type.integer(1)];
      let caught;

      try {
        unalignedBitstring(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_debug",
          function: "unaligned_bitstring",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });
});
