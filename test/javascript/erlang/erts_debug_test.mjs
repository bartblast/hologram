"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  contextFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
} from "../support/helpers.mjs";

import Erlang_Erts_Debug from "../../../assets/js/erlang/erts_debug.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HashMap from "../../../assets/js/persistent_map/hash_map.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_debug_test.exs
// Always update both together.

describe("Erlang_Erts_Debug", () => {
  describe("flat_size/1", () => {
    const flatSize = Erlang_Erts_Debug["flat_size/1"];

    const assertFlatSize = (term, expected) =>
      assertBoxedStrictEqual(flatSize(term), Type.integer(expected));

    const buildFun = (env) =>
      Type.compiledFunction(
        Type.atom("my_module"),
        "-f/0-fun-0-",
        0,
        0,
        123,
        env,
        () => Type.atom("ok"),
      );

    const buildMap = (size) =>
      Type.map(
        Array.from({length: size}, (_item, i) => [
          Type.integer(i + 1),
          Type.integer(i + 1),
        ]),
      );

    // Builds a map of more than 32 keys with a trie of a known shape. Each key is its index in the
    // hashes, under its own value.
    const buildMapFromHashes = (hashes) => {
      const trie = hashes.reduce(
        (acc, hash, i) =>
          HashMap.put(acc, Type.integer(i), Type.integer(i), hash),
        HashMap.EMPTY,
      );

      return {...Type.map(), data: trie};
    };

    const buildReference = (
      node,
      idWords,
      creation = ERTS.nodeTable.clientCreation,
    ) => Type.reference(node, creation, idWords);

    // The lower bound of the BEAM's erts_debug_SUITE for a map with integer keys and values.
    const mapSizeLowerBound = (size) =>
      2 + 17 * Math.floor((size - 1) / 15) + 2 * size;

    it("atom", () => {
      assertFlatSize(Type.atom("abc"), 0);
    });

    it("small integer", () => {
      assertFlatSize(Type.integer(42), 0);
    });

    it("highest integer that takes no words", () => {
      assertFlatSize(Type.integer(2n ** 59n - 1n), 0);
    });

    it("lowest integer that takes no words", () => {
      assertFlatSize(Type.integer(-(2n ** 59n)), 0);
    });

    it("lowest positive integer that takes words", () => {
      assertFlatSize(Type.integer(2n ** 59n), 2);
    });

    it("highest negative integer that takes words", () => {
      assertFlatSize(Type.integer(-(2n ** 59n) - 1n), 2);
    });

    it("highest integer of one 64-bit word", () => {
      assertFlatSize(Type.integer(2n ** 64n - 1n), 2);
    });

    it("lowest integer of two 64-bit words", () => {
      assertFlatSize(Type.integer(2n ** 64n), 3);
    });

    it("negative integer of one 64-bit word", () => {
      assertFlatSize(Type.integer(-(2n ** 64n) + 1n), 2);
    });

    it("negative integer of two 64-bit words", () => {
      assertFlatSize(Type.integer(-(2n ** 64n)), 3);
    });

    it("float", () => {
      assertFlatSize(Type.float(1.5), 2);
    });

    it("empty list", () => {
      assertFlatSize(Type.list(), 0);
    });

    it("list", () => {
      assertFlatSize(Type.list([Type.integer(1), Type.integer(2)]), 4);
    });

    it("improper list", () => {
      assertFlatSize(Type.improperList([Type.atom("a"), Type.atom("b")]), 2);
    });

    it("improper list with a tail that takes words", () => {
      assertFlatSize(Type.improperList([Type.atom("a"), Type.float(1.5)]), 4);
    });

    it("list with a big integer in its head and tail", () => {
      assertFlatSize(
        Type.improperList([Type.integer(2n ** 64n), Type.integer(2n ** 59n)]),
        7,
      );
    });

    it("empty tuple", () => {
      assertFlatSize(Type.tuple(), 0);
    });

    it("tuple", () => {
      assertFlatSize(Type.tuple([Type.atom("a"), Type.atom("b")]), 3);
    });

    it("tuple holding a list", () => {
      assertFlatSize(
        Type.tuple([
          Type.atom("a"),
          Type.list([Type.atom("b"), Type.atom("c")]),
        ]),
        7,
      );
    });

    it("empty map", () => {
      assertFlatSize(Type.map(), 3);
    });

    it("map", () => {
      assertFlatSize(
        Type.map([
          [Type.atom("b"), Type.integer(2)],
          [Type.atom("c"), Type.integer(3)],
        ]),
        8,
      );
    });

    it("map with a key and a value that take words", () => {
      assertFlatSize(
        Type.map([[Type.float(1.5), Type.list([Type.integer(1)])]]),
        10,
      );
    });

    it("map of 32 keys", () => {
      assertFlatSize(buildMap(32), 68);
    });

    it("empty binary", () => {
      assertFlatSize(Type.bitstring(""), 2);
    });

    it("binary of one 64-bit word", () => {
      assertFlatSize(Type.bitstring("12345678"), 3);
    });

    it("binary of two 64-bit words", () => {
      assertFlatSize(Type.bitstring("123456789"), 4);
    });

    it("bitstring that isn't a binary", () => {
      assertFlatSize(Type.bitstring([1, 0, 1]), 3);
    });

    it("bitstring of 512 bits", () => {
      assertFlatSize(Type.bitstring("a".repeat(64)), 10);
    });

    it("bitstring of 513 bits", () => {
      assertFlatSize(Type.bitstring(new Array(513).fill(0)), 8);
    });

    it("longer binary", () => {
      assertFlatSize(Type.bitstring("a".repeat(1000)), 8);
    });

    it("external fun", () => {
      assertFlatSize(
        Type.functionCapture(":lists", "map", 2, [], contextFixture()),
        2,
      );
    });

    it("fun with no free variables", () => {
      assertFlatSize(buildFun([]), 2);
    });

    it("fun with free variables", () => {
      assertFlatSize(
        buildFun([Type.integer(42), Type.list([Type.integer(1)])]),
        6,
      );
    });

    it("interpreted fun", () => {
      const context = contextFixture({
        vars: {x: Type.integer(42), y: Type.list([Type.integer(1)])},
      });

      assertFlatSize(Type.anonymousFunction(0, [], context), 6);
    });

    it("interpreted fun made in the same expression as a match", () => {
      const context = contextFixture({
        vars: {x: Type.integer(42), __matched__: {x: Type.integer(42)}},
      });

      assertFlatSize(Type.anonymousFunction(0, [], context), 3);
    });

    it("local pid", () => {
      assertFlatSize(
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          5,
          0,
          ERTS.nodeTable.clientCreation,
        ]),
        0,
      );
    });

    it("pid of another node", () => {
      assertFlatSize(Type.pid("a@host", [5, 0, 7]), 4);
    });

    it("pid of the client's node name and another creation", () => {
      assertFlatSize(
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          5,
          0,
          ERTS.nodeTable.clientCreation + 1,
        ]),
        4,
      );
    });

    it("local port", () => {
      assertFlatSize(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          5,
          ERTS.nodeTable.clientCreation,
        ]),
        0,
      );
    });

    it("port of another node", () => {
      assertFlatSize(Type.port("a@host", [5, 7]), 4);
    });

    it("port of the client's node name and another creation", () => {
      assertFlatSize(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          5,
          ERTS.nodeTable.clientCreation + 1,
        ]),
        4,
      );
    });

    it("local reference", () => {
      assertFlatSize(buildReference(ERTS.nodeTable.CLIENT_NODE, [3, 2, 1]), 3);
    });

    it("reference of another node with 1 id", () => {
      assertFlatSize(buildReference("a@host", [1]), 4);
    });

    it("reference of another node with 2 ids", () => {
      assertFlatSize(buildReference("a@host", [1, 1]), 5);
    });

    it("reference of another node with 3 ids", () => {
      assertFlatSize(buildReference("a@host", [1, 1, 1]), 5);
    });

    it("reference of another node with 4 ids", () => {
      assertFlatSize(buildReference("a@host", [1, 1, 1, 1]), 6);
    });

    it("reference of another node with 5 ids", () => {
      assertFlatSize(buildReference("a@host", [1, 1, 1, 1, 1]), 6);
    });

    it("reference of the client's node name and another creation", () => {
      assertFlatSize(
        buildReference(
          ERTS.nodeTable.CLIENT_NODE,
          [3, 2, 1],
          ERTS.nodeTable.clientCreation + 1,
        ),
        5,
      );
    });

    it("native record", () => {
      assertFlatSize(nativeRecordFixture(), 15);
    });

    it("native record with no fields", () => {
      assertFlatSize(nativeRecordFixture([], {fieldNames: []}), 8);
    });

    it("native record with a value that takes words", () => {
      assertFlatSize(
        nativeRecordFixture([Type.integer(1), Type.float(1.5)]),
        17,
      );
    });

    it("counts a term used twice both times", () => {
      const list = Type.list([Type.integer(1)]);

      assertFlatSize(Type.tuple([list, list]), 7);
    });

    it("terms of many types nested in each other", () => {
      const map = Type.map([
        [Type.atom("a"), Type.tuple([Type.float(1.5), Type.bitstring("abc")])],
      ]);

      assertFlatSize(Type.list([map, Type.integer(2n ** 64n)]), 21);
    });

    it("list of 100,000 elements", () => {
      const list = Type.list(
        Array.from({length: 100_000}, (_item, i) => Type.integer(i)),
      );

      assertFlatSize(list, 200_000);
    });

    it("term nested 100,000 levels deep", () => {
      let term = Type.integer(1);

      for (let i = 0; i < 100_000; ++i) {
        term = Type.tuple([term]);
      }

      assertFlatSize(term, 200_000);
    });

    // The BEAM's sizes of these maps differ from the client's, since it hashes the keys in another
    // way.
    for (const size of [239, 254, 256, 4096]) {
      it(`map of ${size} keys`, () => {
        assert.isAtLeast(flatSize(buildMap(size)), mapSizeLowerBound(size));
      });
    }

    it("map of 33 keys in a trie of a known shape", () => {
      // The root has 16 slots, and each of the 16 nodes below it 2, but the first one 3.
      const hashes = Array.from({length: 33}, (_item, i) => i);
      const nodeWords = 17 + 15 * 3 + 4;

      assertFlatSize(buildMapFromHashes(hashes), 1 + nodeWords + 33 * 2);
    });

    it("map with two keys of the same hash", () => {
      // As above, with 6 nodes of one slot down to the collision node of 2 keys.
      const hashes = [...Array.from({length: 33}, (_item, i) => i), 32];
      const nodeWords = 17 + 15 * 3 + 4 + 6 * 2 + 3;

      assertFlatSize(buildMapFromHashes(hashes), 1 + nodeWords + 34 * 2);
    });

    it("map of more than 32 keys with values that take words", () => {
      const map = buildMap(40);
      const list = Type.list([Type.integer(1)]);

      const bigger = Type.mapPut(map, Type.integer(1), list);
      const biggest = Type.mapPut(bigger, Type.integer(2), Type.float(1.5));

      assert.equal(flatSize(bigger), flatSize(map) + 2);
      assert.equal(flatSize(biggest), flatSize(map) + 4);
    });
  });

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
