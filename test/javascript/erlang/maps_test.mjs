"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedFalse,
  assertBoxedTrue,
  assertCallbackCantWaitError,
  asyncFunFixture,
  waitingFunFixture,
  buildArgumentErrorMsg,
  buildBadMapErrorMsg,
  buildKeyErrorMsg,
  callsInOrder,
  catchAsync,
  contextFixture,
  defineRuntimeGlobals,
  freeze,
  syncFunFixture,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Maps from "../../../assets/js/erlang/maps.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atomA = freeze(Type.atom("a"));
const atomAbc = freeze(Type.atom("abc"));
const atomB = freeze(Type.atom("b"));
const atomC = freeze(Type.atom("c"));
const integer1 = freeze(Type.integer(1));
const integer2 = freeze(Type.integer(2));

const mapA1B2 = freeze(
  Type.map([
    [atomA, integer1],
    [atomB, integer2],
  ]),
);

const mapA10B20 = freeze(
  Type.map([
    [atomA, Type.integer(10)],
    [atomB, Type.integer(20)],
  ]),
);

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/maps_test.exs
// Always update both together.

function ertsErrorFrame(functionName, args) {
  return {
    module: "erlang",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]),
  };
}

// Builds {key1, value1, {key2, value2, tail}} from the pairs and the tail.
function iteratorChain(pairs, tail) {
  return pairs.reduceRight(
    (next, [key, value]) => Type.tuple([key, value, next]),
    tail,
  );
}

function mapsErrorFrame(functionName, args) {
  return {
    module: "maps",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map([
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]),
  };
}

describe("Erlang_Maps", () => {
  describe("find/2", () => {
    const find = Erlang_Maps["find/2"];

    const map = Type.map([
      [Type.bitstring("one"), Type.integer(1)],
      [Type.bitstring("two"), Type.integer(2)],
    ]);

    it("key exists in map", () => {
      const key = Type.bitstring("two");

      assert.deepStrictEqual(
        find(key, map),
        Type.tuple([Type.atom("ok"), Type.integer(2)]),
      );
    });

    it("key does not exist in map", () => {
      const key = Type.bitstring("hello");

      assert.deepStrictEqual(find(key, map), Type.atom("error"));
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => find(Type.bitstring("a"), Type.integer(1)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(1)),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        find(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("find", Type.list([atomA, atomB])),
      ]);
    });
  });

  describe("from_keys/2", () => {
    const from_keys = Erlang_Maps["from_keys/2"];

    it("creates a map with multiple keys", () => {
      const keys = Type.list([atomA, atomB]);
      const result = from_keys(keys, integer1);

      assert.deepStrictEqual(
        result,
        Type.map([
          [atomA, integer1],
          [atomB, integer1],
        ]),
      );
    });

    it("creates a map with a single key", () => {
      const result = from_keys(Type.list([atomA]), integer1);

      assert.deepStrictEqual(result, Type.map([[atomA, integer1]]));
    });

    it("creates an empty map if the list of keys is empty", () => {
      const result = from_keys(Type.list(), integer1);

      assert.deepStrictEqual(result, Type.map());
    });

    it("raises ArgumentError if the first argument is not a list", () => {
      assertBoxedError(
        () => from_keys(atomA, integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the first argument is not a proper list", () => {
      assertBoxedError(
        () => from_keys(Type.improperList([atomA, atomB]), integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("error frame carries args and error_info", () => {
      const improperList = Type.improperList([
        Type.integer(1),
        Type.integer(2),
      ]);

      let caught;

      try {
        from_keys(improperList, atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("from_keys", Type.list([improperList, atomA])),
      ]);
    });
  });

  describe("from_list/1", () => {
    const from_list = Erlang_Maps["from_list/1"];

    it("builds a map from the given list of key-value tuples", () => {
      const list = Type.list([
        Type.tuple([Type.atom("a"), Type.integer(2)]),
        Type.tuple([Type.integer(3), Type.float(4.0)]),
      ]);

      const result = from_list(list);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(2)],
        [Type.integer(3), Type.float(4.0)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("if the same key appears more than once, the latter (right-most) value is used and the previous values are ignored", () => {
      const list = Type.list([
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.tuple([Type.atom("b"), Type.integer(2)]),
        Type.tuple([Type.atom("a"), Type.integer(3)]),
        Type.tuple([Type.atom("b"), Type.integer(4)]),
        Type.tuple([Type.atom("a"), Type.integer(5)]),
        Type.tuple([Type.atom("b"), Type.integer(6)]),
      ]);

      const result = from_list(list);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(5)],
        [Type.atom("b"), Type.integer(6)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => from_list(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is an improper list", () => {
      const list = Type.improperList([Type.tuple([atomA, integer1]), atomB]);

      assertBoxedError(
        () => from_list(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("raises ArgumentError if an element is not a tuple", () => {
      const list = Type.list([Type.tuple([atomA, integer1]), atomB]);

      assertBoxedError(
        () => from_list(list),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if an element is a tuple with arity other than 2", () => {
      const list = Type.list([
        Type.tuple([atomA, integer1]),
        Type.tuple([atomB]),
      ]);

      assertBoxedError(
        () => from_list(list),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        from_list(atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("from_list", Type.list([atomA])),
      ]);
    });
  });

  describe("get/2", () => {
    const get = Erlang_Maps["get/2"];

    it("returns the value assiociated with the given key if map contains the key", () => {
      const key = Type.atom("b");
      const value = Type.integer(2);

      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [key, value],
      ]);

      const result = get(key, map);

      assert.deepStrictEqual(result, value);
    });

    it("keeps apart tuple keys whose atoms would join the same way", () => {
      const key1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const key2 = Type.tuple([Type.atom("a),atom(b")]);

      const map = Type.map([
        [key1, integer1],
        [key2, integer2],
      ]);

      assert.deepStrictEqual(get(key1, map), integer1);
      assert.deepStrictEqual(get(key2, map), integer2);
    });

    it("finds the value by another capture of the same function", () => {
      const buildCapture = () =>
        Type.functionCapture("String", "length", 1, [], contextFixture());

      const map = Type.map([[buildCapture(), integer1]]);

      assert.deepStrictEqual(get(buildCapture(), map), integer1);
    });

    describe("decoded identifier keys", () => {
      // NEW_PID_EXT of nonode@nohost, ID=11, Serial=222, Creation=0
      const pidBinary = Bitstring.fromBytes([
        131, 88, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104, 111,
        115, 116, 0, 0, 0, 11, 0, 0, 0, 222, 0, 0, 0, 0,
      ]);

      // V4_PORT_EXT of nonode@nohost, ID=11, Creation=0
      const portBinary = Bitstring.fromBytes([
        131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104, 111,
        115, 116, 0, 0, 0, 0, 0, 0, 0, 11, 0, 0, 0, 0,
      ]);

      // NEWER_REFERENCE_EXT of nonode@nohost, Creation=0, ID=[1, 2, 3]
      const refBinary = Bitstring.fromBytes([
        131, 90, 0, 3, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
        111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
      ]);

      // The identifiers as the server sends them.
      const pid = Type.pid("nonode@nohost", [11, 222, 0]);
      const port = Type.port("nonode@nohost", [11, 0]);
      const ref = Type.reference("nonode@nohost", 0, [1, 2, 3]);

      const buildMap = (size) =>
        Type.map([
          [pid, Type.atom("pid")],
          [port, Type.atom("port")],
          [ref, Type.atom("ref")],
          ...Array.from({length: size - 3}, (_, i) => [
            Type.integer(i),
            Type.integer(i),
          ]),
        ]);

      for (const size of [3, 40]) {
        it(`finds the values in a map of ${size} keys`, () => {
          const map = buildMap(size);
          const binaryToTerm = Erlang["binary_to_term/1"];

          assert.deepStrictEqual(
            get(binaryToTerm(pidBinary), map),
            Type.atom("pid"),
          );

          assert.deepStrictEqual(
            get(binaryToTerm(portBinary), map),
            Type.atom("port"),
          );

          assert.deepStrictEqual(
            get(binaryToTerm(refBinary), map),
            Type.atom("ref"),
          );
        });
      }
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => get(Type.atom("a"), Type.integer(1)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(1)),
      );
    });

    it("raises KeyError if the map doesn't contain the given key", () => {
      const key = Type.atom("a");
      const map = Type.map();

      assertBoxedError(
        () => get(key, map),
        "KeyError",
        buildKeyErrorMsg(key, map),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        get(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("map_get", Type.list([atomA, atomB])),
      ]);
    });

    it("error frame carries args and error_info for a missing key", () => {
      const mapB2 = Type.map([[Type.atom("b"), Type.integer(2)]]);

      let caught;

      try {
        get(atomA, mapB2);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("map_get", Type.list([atomA, mapB2])),
      ]);
    });
  });

  describe("is_key/2", () => {
    const is_key = Erlang_Maps["is_key/2"];

    it("returns true if the given map has the given key", () => {
      assertBoxedTrue(is_key(atomB, mapA1B2));
    });

    it("returns false if the given map doesn't have the given key", () => {
      assertBoxedFalse(is_key(atomC, mapA1B2));
    });

    it("keeps apart tuple keys whose atoms would join the same way", () => {
      const key1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const key2 = Type.tuple([Type.atom("a),atom(b")]);
      const map = Type.map([[key1, integer1]]);

      assertBoxedTrue(is_key(key1, map));
      assertBoxedFalse(is_key(key2, map));
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => is_key(atomA, atomAbc),
        "BadMapError",
        buildBadMapErrorMsg(atomAbc),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        is_key(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("is_map_key", Type.list([atomA, atomB])),
      ]);
    });
  });

  describe("keys/1", () => {
    const keys = Erlang_Maps["keys/1"];

    it("empty map", () => {
      assert.deepStrictEqual(keys(Type.map()), Type.list());
    });

    it("non-empty map", () => {
      const map = Type.map([
        [atomA, integer1],
        [atomB, integer2],
      ]);

      assert.deepStrictEqual(keys(map), Type.list([atomA, atomB]));
    });

    it("not a map", () => {
      assertBoxedError(
        () => keys(atomAbc),
        "BadMapError",
        buildBadMapErrorMsg(atomAbc),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        keys(atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("keys", Type.list([atomA])),
      ]);
    });
  });

  describe("map/2", () => {
    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.matchPlaceholder(),
            Type.variablePattern("value"),
          ],
          guards: [],
          body: (context) => {
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            return Erlang["*/2"](context.vars.value, Type.integer(10));
          },
        },
      ],
      contextFixture(),
    );

    const map = Erlang_Maps["map/2"];

    it("maps empty map", () => {
      const result = map(fun, Type.map());
      assert.deepStrictEqual(result, Type.map());
    });

    it("maps non-empty map", () => {
      const result = map(
        fun,
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
          [Type.atom("c"), Type.integer(3)],
        ]),
      );

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("a"), Type.integer(10)],
          [Type.atom("b"), Type.integer(20)],
          [Type.atom("c"), Type.integer(30)],
        ]),
      );
    });

    it("maps an iterator", () => {
      const iterator = Type.improperList([Type.integer(0), mapA1B2]);

      assert.deepStrictEqual(map(fun, iterator), mapA10B20);
    });

    it("maps an ordered iterator", () => {
      const iterator = Type.improperList([Type.list([atomB, atomA]), mapA1B2]);

      assert.deepStrictEqual(map(fun, iterator), mapA10B20);
    });

    it("maps the none iterator", () => {
      assert.deepStrictEqual(map(fun, Type.atom("none")), Type.map());
    });

    it("maps a chain of key, value and next iterator tuples", () => {
      const iterator = iteratorChain(
        [
          [atomA, integer1],
          [atomB, integer2],
        ],
        Type.atom("none"),
      );

      assert.deepStrictEqual(map(fun, iterator), mapA10B20);
    });

    it("maps a chain that ends with an iterator of a map", () => {
      const iterator = iteratorChain(
        [[atomA, integer1]],
        Type.improperList([Type.integer(0), Type.map([[atomB, integer2]])]),
      );

      assert.deepStrictEqual(map(fun, iterator), mapA10B20);
    });

    it("raises BadMapError if an ordered iterator names a missing key", () => {
      const iterator = Type.improperList([
        Type.list([atomA, atomC]),
        Type.map([[atomA, integer1]]),
      ]);

      assertBoxedError(
        () => map(fun, iterator),
        "BadMapError",
        buildBadMapErrorMsg(iterator),
      );
    });

    it("raises BadMapError after calling the fun on the entries before the broken part of a chain", () => {
      const calls = [];

      const fun = syncFunFixture(["key", "value"], (context) => {
        calls.push(context.vars.key);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return context.vars.value;
      });

      const iterator = iteratorChain(
        [
          [Type.integer(1), integer1],
          [Type.integer(2), integer2],
        ],
        atomAbc,
      );

      assertBoxedError(
        () => map(fun, iterator),
        "BadMapError",
        buildBadMapErrorMsg(iterator),
      );

      assert.deepStrictEqual(calls, [Type.integer(1), Type.integer(2)]);
    });

    it("raises the error of the fun if it raises before the broken part of a chain", () => {
      const fun = syncFunFixture(["key", "value"], (_context) =>
        Interpreter.raiseArgumentError("my message"),
      );

      const iterator = iteratorChain([[atomA, integer1]], atomAbc);

      assertBoxedError(() => map(fun, iterator), "ArgumentError", "my message");
    });

    it("raises ArgumentError if the first argument is not an anonymous function", () => {
      assertBoxedError(
        () => map(Type.atom("abc"), Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun that takes two arguments"),
      );
    });

    it("raises ArgumentError if the first argument is an anonymous function with arity different than 2", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => {
              return context.vars.x;
            },
          },
        ],
        contextFixture(),
      );

      assertBoxedError(
        () => map(fun, Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun that takes two arguments"),
      );
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => map(fun, Type.atom("abc")),
        "BadMapError",
        buildBadMapErrorMsg(Type.atom("abc")),
      );
    });

    it("error frame carries args and error_info", () => {
      const validFun = Type.anonymousFunction(2, [], contextFixture());

      let caught;

      try {
        map(validFun, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("map", Type.list([validFun, atomB])),
      ]);
    });

    it("lists all invalid arguments in the message", () => {
      assertBoxedError(
        () => map(Type.anonymousFunction(1, [], contextFixture()), atomB),
        "ArgumentError",
        "errors were found at the given arguments:\n\n  * 1st argument: not a fun that takes two arguments\n  * 2nd argument: not a map or an iterator\n",
      );
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["key", "value"], (_context) =>
        Type.integer(0),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Maps["map/2"](
          fun,
          Type.map([[Type.atom("a"), Type.integer(1)]]),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("map@async/2", () => {
    const map = Erlang_Maps["map@async/2"];

    const body = (context) =>
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      Erlang["*/2"](context.vars.value, Type.integer(10));

    const input = Type.map([
      [Type.integer(1), Type.integer(10)],
      [Type.integer(2), Type.integer(20)],
      [Type.integer(3), Type.integer(30)],
    ]);

    const expected = Type.map([
      [Type.integer(1), Type.integer(100)],
      [Type.integer(2), Type.integer(200)],
      [Type.integer(3), Type.integer(300)],
    ]);

    it("maps empty map", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      assert.deepStrictEqual(await map(fun, Type.map()), Type.map());
    });

    it("maps non-empty map with a callback that returns a value", async () => {
      const fun = syncFunFixture(["key", "value"], body);

      assert.deepStrictEqual(await map(fun, input), expected);
    });

    it("waits for each callback that returns a promise", async () => {
      const calls = [];
      const fun = asyncFunFixture(["key", "value"], body, calls);

      assert.deepStrictEqual(await map(fun, input), expected);

      assert.deepStrictEqual(
        calls,
        callsInOrder([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );
    });

    it("maps an iterator", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      const iterator = Type.improperList([Type.integer(0), mapA1B2]);

      assert.deepStrictEqual(await map(fun, iterator), mapA10B20);
    });

    it("maps an ordered iterator", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      const iterator = Type.improperList([Type.list([atomB, atomA]), mapA1B2]);

      assert.deepStrictEqual(await map(fun, iterator), mapA10B20);
    });

    it("maps the none iterator", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      assert.deepStrictEqual(await map(fun, Type.atom("none")), Type.map());
    });

    it("maps a chain of key, value and next iterator tuples", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      const iterator = iteratorChain(
        [
          [atomA, integer1],
          [atomB, integer2],
        ],
        Type.atom("none"),
      );

      assert.deepStrictEqual(await map(fun, iterator), mapA10B20);
    });

    it("maps a chain that ends with an iterator of a map", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      const iterator = iteratorChain(
        [[atomA, integer1]],
        Type.improperList([Type.integer(0), Type.map([[atomB, integer2]])]),
      );

      assert.deepStrictEqual(await map(fun, iterator), mapA10B20);
    });

    it("raises BadMapError if an ordered iterator names a missing key", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      const iterator = Type.improperList([
        Type.list([atomA, atomC]),
        Type.map([[atomA, integer1]]),
      ]);

      await assertBoxedErrorAsync(
        () => map(fun, iterator),
        "BadMapError",
        buildBadMapErrorMsg(iterator),
      );
    });

    it("raises BadMapError after calling the fun on the entries before the broken part of a chain", async () => {
      const calls = [];
      const fun = asyncFunFixture(["key", "value"], body, calls);

      const iterator = iteratorChain(
        [
          [Type.integer(1), integer1],
          [Type.integer(2), integer2],
        ],
        atomAbc,
      );

      await assertBoxedErrorAsync(
        () => map(fun, iterator),
        "BadMapError",
        buildBadMapErrorMsg(iterator),
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([Type.integer(1), Type.integer(2)]),
      );
    });

    it("raises the error of the fun if it raises before the broken part of a chain", async () => {
      const fun = asyncFunFixture(["key", "value"], (_context) =>
        Interpreter.raiseArgumentError("my message"),
      );

      const iterator = iteratorChain([[atomA, integer1]], atomAbc);

      await assertBoxedErrorAsync(
        () => map(fun, iterator),
        "ArgumentError",
        "my message",
      );
    });

    it("raises ArgumentError if the first argument is not an anonymous function with arity 2", async () => {
      const fun = asyncFunFixture(["value"], body);

      await assertBoxedErrorAsync(
        () => map(fun, input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun that takes two arguments"),
      );
    });

    it("raises BadMapError if the second argument is not a map", async () => {
      const fun = asyncFunFixture(["key", "value"], body);

      await assertBoxedErrorAsync(
        () => map(fun, atomAbc),
        "BadMapError",
        buildBadMapErrorMsg(atomAbc),
      );
    });

    it("error frame carries args and error_info", async () => {
      const fun = asyncFunFixture(["key", "value"], body);
      const caught = await catchAsync(() => map(fun, atomB));

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("map", Type.list([fun, atomB])),
      ]);
    });
  });

  describe("merge/2", () => {
    const merge = Erlang_Maps["merge/2"];

    it("merges two maps", () => {
      const map1 = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const map2 = Type.map([
        [Type.atom("c"), Type.integer(3)],
        [Type.atom("d"), Type.integer(4)],
      ]);

      const result = merge(map1, map2);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(3)],
        [Type.atom("d"), Type.integer(4)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("if two keys exist in both maps, the value in the first map is superseded by the value in the second map", () => {
      const map1 = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      const map2 = Type.map([
        [Type.atom("c"), Type.integer(4)],
        [Type.atom("d"), Type.integer(5)],
        [Type.atom("a"), Type.integer(6)],
      ]);

      const result = merge(map1, map2);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(6)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(4)],
        [Type.atom("d"), Type.integer(5)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises BadMapError if the first argument is not a map", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assertBoxedError(
        () => merge(Type.integer(123), map),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(123)),
      );
    });

    it("raises BadMapError if the second argument is not a map", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assertBoxedError(
        () => merge(map, Type.integer(123)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(123)),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        merge(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("merge", Type.list([atomA, atomB])),
      ]);
    });
  });

  describe("put/3", () => {
    const put = Erlang_Maps["put/3"];

    it("when the map doesn't have the given key", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);
      const result = put(Type.atom("b"), Type.integer(2), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("when the map already has the given key", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const result = put(Type.atom("b"), Type.integer(3), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps apart tuple keys whose atoms would join the same way", () => {
      const key1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const key2 = Type.tuple([Type.atom("a),atom(b")]);
      const result = put(key2, integer2, Type.map([[key1, integer1]]));

      assert.equal(Type.mapSize(result), 2);
      assert.deepStrictEqual(Type.mapGet(result, key1), integer1);
      assert.deepStrictEqual(Type.mapGet(result, key2), integer2);
    });

    it("keeps apart 0.0 and -0.0 keys", () => {
      const key1 = Type.float(0.0);
      const key2 = Type.float(-0.0);
      const result = put(key2, integer2, Type.map([[key1, integer1]]));

      assert.equal(Type.mapSize(result), 2);
      assert.deepStrictEqual(Type.mapGet(result, key1), integer1);
      assert.deepStrictEqual(Type.mapGet(result, key2), integer2);
    });

    it("raises BadMapError if the third argument is not a map", () => {
      assertBoxedError(
        () => put(Type.atom("a"), Type.integer(1), Type.atom("abc")),
        "BadMapError",
        buildBadMapErrorMsg(Type.atom("abc")),
      );
    });

    it("doesn't mutate the original map", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      put(Type.atom("c"), Type.integer(3), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(map, expected);
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        put(atomA, integer1, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("put", Type.list([atomA, integer1, atomB])),
      ]);
    });
  });

  describe("remove/2", () => {
    const remove = Erlang_Maps["remove/2"];

    it("when the map has the given key", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      const result = remove(Type.atom("b"), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("when the map doesn't have the given key", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      const result = remove(Type.atom("b"), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => remove(Type.atom("b"), Type.integer(123)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(123)),
      );
    });

    it("doesn't mutate the original map", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      remove(Type.atom("b"), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(map, expected);
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        remove(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("remove", Type.list([atomA, atomB])),
      ]);
    });
  });

  describe("take/2", () => {
    const take = Erlang_Maps["take/2"];

    it("key exists in map", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      const result = take(Type.atom("b"), map);

      const expected = Type.tuple([
        Type.integer(2),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("c"), Type.integer(3)],
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("key does not exist in map", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      const result = take(Type.atom("b"), map);

      assert.deepStrictEqual(result, Type.atom("error"));
    });

    it("empty map", () => {
      const result = take(Type.atom("a"), Type.map());

      assert.deepStrictEqual(result, Type.atom("error"));
    });

    it("key exists and value is nil", () => {
      const map = Type.map([
        [Type.atom("a"), Type.atom("nil")],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const result = take(Type.atom("a"), map);

      const expected = Type.tuple([
        Type.atom("nil"),
        Type.map([[Type.atom("b"), Type.integer(2)]]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("doesn't mutate the original map", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      take(Type.atom("a"), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(map, expected);
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => take(Type.atom("a"), Type.integer(123)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(123)),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        take(atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("take", Type.list([atomA, atomB])),
      ]);
    });
  });

  describe("update/3", () => {
    const fun = Erlang_Maps["update/3"];

    it("when the map doesn't have the given key", () => {
      const key = Type.atom("b");
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assertBoxedError(
        () => fun(key, Type.integer(2), map),
        "KeyError",
        buildKeyErrorMsg(key, map),
      );
    });

    it("when the map already has the given key", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const result = fun(Type.atom("b"), Type.integer(3), map);

      const expected = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises BadMapError if the third argument is not a map", () => {
      assertBoxedError(
        () => fun(Type.atom("a"), Type.integer(1), Type.atom("abc")),
        "BadMapError",
        buildBadMapErrorMsg(Type.atom("abc")),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(atomA, integer1, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("update", Type.list([atomA, integer1, atomB])),
      ]);
    });

    it("error frame carries args and error_info for a missing key", () => {
      const mapB2 = Type.map([[Type.atom("b"), Type.integer(2)]]);

      let caught;

      try {
        fun(atomA, integer1, mapB2);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("update", Type.list([atomA, integer1, mapB2])),
      ]);
    });
  });

  describe("values/1", () => {
    const fun = Erlang_Maps["values/1"];

    it("empty map", () => {
      assert.deepStrictEqual(fun(Type.map()), Type.list());
    });

    it("non-empty map", () => {
      const map = Type.map([
        [atomA, integer1],
        [atomB, integer2],
      ]);

      assert.deepStrictEqual(fun(map), Type.list([integer1, integer2]));
    });

    it("not a map", () => {
      assertBoxedError(
        () => fun(atomAbc),
        "BadMapError",
        buildBadMapErrorMsg(atomAbc),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        mapsErrorFrame("values", Type.list([atomA])),
      ]);
    });
  });
});
