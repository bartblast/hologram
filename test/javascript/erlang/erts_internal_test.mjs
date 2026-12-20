"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erts_internal_test.exs
// Always update both together.

describe("Erlang_Erts_Internal", () => {
  const closedPort = Type.port(ERTS.nodeTable.CLIENT_NODE, [99999, 0]);
  const nonPort = Type.integer(1);
  const remotePort = Type.port("a@host", [5, 7]);
  const unknownName = Type.atom("nosuch_hologram");

  describe("binary_to_integer/2", () => {
    const binaryToInteger = Erlang_Erts_Internal["binary_to_integer/2"];
    const badarg = Type.atom("badarg");

    const call = (text, base) =>
      binaryToInteger(Type.bitstring(text), Type.integer(base));

    it("base 10", () => {
      assert.deepStrictEqual(call("123", 10), Type.integer(123));
    });

    it("base 2", () => {
      assert.deepStrictEqual(call("101", 2), Type.integer(5));
    });

    it("base 8", () => {
      assert.deepStrictEqual(call("17", 8), Type.integer(15));
    });

    it("base 16 lower case", () => {
      assert.deepStrictEqual(call("ff", 16), Type.integer(255));
    });

    it("base 16 upper case", () => {
      assert.deepStrictEqual(call("FF", 16), Type.integer(255));
    });

    it("base 36 mixed case", () => {
      assert.deepStrictEqual(call("zZ", 36), Type.integer(1295));
    });

    it("odd base", () => {
      assert.deepStrictEqual(call("212", 3), Type.integer(23));
    });

    it("leading plus sign", () => {
      assert.deepStrictEqual(call("+12", 10), Type.integer(12));
    });

    it("leading minus sign", () => {
      assert.deepStrictEqual(call("-12", 10), Type.integer(-12));
    });

    it("negative zero", () => {
      assert.deepStrictEqual(call("-0", 10), Type.integer(0));
    });

    it("leading zeros", () => {
      assert.deepStrictEqual(call("007", 10), Type.integer(7));
    });

    // The BEAM returns big for the next four cases, so they have no Elixir consistency test.

    it("30-digit decimal", () => {
      assert.deepStrictEqual(
        call("123456789012345678901234567890", 10),
        Type.integer(123456789012345678901234567890n),
      );
    });

    it("big base 16 number", () => {
      assert.deepStrictEqual(
        call("f".repeat(18), 16),
        Type.integer(4722366482869645213695n),
      );
    });

    it("big base 36 number", () => {
      assert.deepStrictEqual(
        call("z".repeat(16), 36),
        Type.integer(7958661109946400884391935n),
      );
    });

    it("big negative number", () => {
      assert.deepStrictEqual(
        call("-576460752303423488", 10),
        Type.integer(-576460752303423488n),
      );
    });

    it("invalid digit for the base", () => {
      assert.deepStrictEqual(call("12a", 10), badarg);
    });

    it("empty binary", () => {
      assert.deepStrictEqual(call("", 10), badarg);
    });

    it("sign without digits", () => {
      assert.deepStrictEqual(call("+", 10), badarg);
    });

    it("space", () => {
      assert.deepStrictEqual(call(" 1", 10), badarg);
    });

    it("underscore", () => {
      assert.deepStrictEqual(call("1_0", 10), badarg);
    });

    it("0x prefix in base 16", () => {
      assert.deepStrictEqual(call("0x1", 16), badarg);
    });

    it("non-ASCII character", () => {
      assert.deepStrictEqual(call("é", 10), badarg);
    });

    it("invalid UTF-8 byte", () => {
      const binary = Bitstring.fromBytes([255]);

      assert.deepStrictEqual(binaryToInteger(binary, Type.integer(36)), badarg);
    });

    it("not a binary", () => {
      assert.deepStrictEqual(
        binaryToInteger(Type.atom("a"), Type.integer(10)),
        badarg,
      );
    });

    it("non-byte bitstring", () => {
      const bitstring = Type.bitstring([0, 0, 0, 1]);

      assert.deepStrictEqual(
        binaryToInteger(bitstring, Type.integer(10)),
        badarg,
      );
    });

    it("base 1", () => {
      assert.deepStrictEqual(call("1", 1), badarg);
    });

    it("base 37", () => {
      assert.deepStrictEqual(call("1", 37), badarg);
    });

    it("float base", () => {
      assert.deepStrictEqual(
        binaryToInteger(Type.bitstring("1"), Type.float(2.0)),
        badarg,
      );
    });
  });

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

  describe("create_dist_channel/3", () => {
    const createDistChannel = Erlang_Erts_Internal["create_dist_channel/3"];

    it("plausible args", () => {
      const result = createDistChannel(
        Type.atom("a@host"),
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [0, 1, 0]),
        Type.tuple([Type.integer(0), Type.integer(1)]),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("args of wrong types", () => {
      const result = createDistChannel(
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("get_creation/0", () => {
    it("returns undefined", () => {
      const result = Erlang_Erts_Internal["get_creation/0"]();

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });
  });

  describe("list_to_integer/2", () => {
    const listToInteger = Erlang_Erts_Internal["list_to_integer/2"];

    const badarg = Type.atom("badarg");
    const noInteger = Type.atom("no_integer");

    const call = (text, base) =>
      listToInteger(Type.charlist(text), Type.integer(base));

    const result = (integer, rest) => Type.tuple([Type.integer(integer), rest]);

    it("whole string", () => {
      assert.deepStrictEqual(call("123", 10), result(123, Type.list()));
    });

    it("rest after the digits", () => {
      assert.deepStrictEqual(call("12a", 10), result(12, Type.charlist("a")));
    });

    it("leading plus sign and rest", () => {
      assert.deepStrictEqual(
        call("+12 x", 10),
        result(12, Type.charlist(" x")),
      );
    });

    it("base 16 mixed case", () => {
      assert.deepStrictEqual(call("aF", 16), result(175, Type.list()));
    });

    it("base 36 mixed case", () => {
      assert.deepStrictEqual(call("Zz", 36), result(1295, Type.list()));
    });

    it("negative zero", () => {
      assert.deepStrictEqual(call("-0", 10), result(0, Type.list()));
    });

    it("improper tail after the last digit", () => {
      const list = Type.improperList([Type.integer(49), Type.integer(50)]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(1, Type.integer(50)),
      );
    });

    it("improper tail after every head", () => {
      const tail = Type.atom("t");

      const list = Type.improperList([
        Type.integer(49),
        Type.integer(50),
        tail,
      ]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(12, tail),
      );
    });

    it("non-integer element", () => {
      const rest = Type.list([Type.atom("x")]);
      const list = Type.list([Type.integer(49), Type.atom("x")]);

      assert.deepStrictEqual(
        listToInteger(list, Type.integer(10)),
        result(1, rest),
      );
    });

    // The BEAM returns big for the next two cases, so they have no Elixir consistency test.

    it("30-digit decimal", () => {
      assert.deepStrictEqual(
        call("123456789012345678901234567890", 10),
        Type.tuple([
          Type.integer(123456789012345678901234567890n),
          Type.list(),
        ]),
      );
    });

    it("big negative number", () => {
      assert.deepStrictEqual(
        call("-576460752303423488", 10),
        Type.tuple([Type.integer(-576460752303423488n), Type.list()]),
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(call("", 10), noInteger);
    });

    it("sign without digits", () => {
      assert.deepStrictEqual(call("-", 10), noInteger);
    });

    it("space", () => {
      assert.deepStrictEqual(call(" 1", 10), noInteger);
    });

    it("sign before an improper tail", () => {
      const list = Type.improperList([Type.integer(45), Type.integer(50)]);

      assert.deepStrictEqual(listToInteger(list, Type.integer(10)), noInteger);
    });

    it("not a list", () => {
      assert.deepStrictEqual(
        listToInteger(Type.atom("a"), Type.integer(10)),
        Type.atom("not_a_list"),
      );
    });

    it("base 1", () => {
      assert.deepStrictEqual(
        listToInteger(Type.list([Type.atom("a")]), Type.integer(1)),
        badarg,
      );
    });

    it("base 1 with an empty list", () => {
      assert.deepStrictEqual(call("", 1), noInteger);
    });

    it("base 1 with a non-list", () => {
      assert.deepStrictEqual(
        listToInteger(Type.atom("a"), Type.integer(1)),
        Type.atom("not_a_list"),
      );
    });

    it("base 37", () => {
      assert.deepStrictEqual(call("1", 37), badarg);
    });

    it("float base", () => {
      assert.deepStrictEqual(
        listToInteger(Type.charlist("1"), Type.float(2.0)),
        badarg,
      );
    });
  });

  describe("map_next/3", () => {
    const mapNext = Erlang_Erts_Internal["map_next/3"];

    const atomA = Type.atom("a");
    const atomB = Type.atom("b");
    const atomC = Type.atom("c");
    const iterator = Type.atom("iterator");
    const none = Type.atom("none");

    const integer1 = Type.integer(1);
    const integer2 = Type.integer(2);
    const integer3 = Type.integer(3);

    const map = Type.map([
      [integer1, atomA],
      [integer2, atomB],
      [integer3, atomC],
    ]);

    const chain = Type.tuple([
      integer1,
      atomA,
      Type.tuple([integer2, atomB, Type.tuple([integer3, atomC, none])]),
    ]);

    const entryTuples = [
      Type.tuple([integer1, atomA]),
      Type.tuple([integer2, atomB]),
      Type.tuple([integer3, atomC]),
    ];

    const buildBigMap = () =>
      Type.map(
        Array.from({length: 40}, (_, index) => [
          Type.integer(index + 1),
          Type.integer(index + 1),
        ]),
      );

    const buildBigChain = (
      keys = Array.from({length: 40}, (_, index) => Type.integer(index + 1)),
    ) =>
      keys.reduceRight(
        (next, integer) => Type.tuple([integer, integer, next]),
        none,
      );

    // Maps of more than 32 keys iterate in hash order, not key order.
    const bigMapKeys = () => Type.mapEntries(buildBigMap()).map(([key]) => key);

    const assertArgumentError = (path, mapArg, acc) =>
      assertBoxedError(
        () => mapNext(path, mapArg, acc),
        "ArgumentError",
        "argument error",
      );

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        mapNext(Type.integer(0), atomA, iterator);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erts_internal",
          function: "map_next",
          arityOrArgs: Type.list([Type.integer(0), atomA, iterator]),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    it("path 0 in iterator mode returns every entry", () => {
      const result = mapNext(Type.integer(0), map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("a path in the middle returns every entry", () => {
      const result = mapNext(integer2, map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("a path equal to the map size returns every entry", () => {
      const result = mapNext(integer3, map, iterator);

      assert.deepStrictEqual(result, chain);
    });

    it("path 0 in list mode with an empty acc", () => {
      const result = mapNext(Type.integer(0), map, Type.list());

      assert.deepStrictEqual(result, Type.list(entryTuples));
    });

    it("list mode with an improper acc", () => {
      const acc = Type.improperList([Type.atom("x"), Type.atom("y")]);
      const result = mapNext(Type.integer(0), map, acc);

      const expected = Type.improperList([
        ...entryTuples,
        Type.atom("x"),
        Type.atom("y"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("list mode with a nonempty acc", () => {
      const result = mapNext(Type.integer(0), map, Type.list([Type.atom("z")]));

      assert.deepStrictEqual(
        result,
        Type.list([...entryTuples, Type.atom("z")]),
      );
    });

    it("empty map, path 0 in iterator mode", () => {
      const result = mapNext(Type.integer(0), Type.map(), iterator);

      assert.deepStrictEqual(result, none);
    });

    it("empty map, path 0 in list mode returns the acc", () => {
      const acc = Type.list([Type.atom("z")]);
      const result = mapNext(Type.integer(0), Type.map(), acc);

      assert.deepStrictEqual(result, acc);
    });

    it("key path in order, with a duplicate", () => {
      const path = Type.list([integer3, integer1, integer3]);
      const result = mapNext(path, map, iterator);

      const expected = Type.tuple([
        integer3,
        atomC,
        Type.tuple([integer1, atomA, Type.tuple([integer3, atomC, none])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("empty key path", () => {
      const result = mapNext(Type.list(), map, iterator);

      assert.deepStrictEqual(result, none);
    });

    it("key path over a map of more than 32 keys", () => {
      const path = Type.list(
        Array.from({length: 40}, (_, index) => Type.integer(index + 1)),
      );

      const result = mapNext(path, buildBigMap(), iterator);

      assert.deepStrictEqual(result, buildBigChain());
    });

    // JS-only: on the BEAM, maps of more than 32 keys use other integer paths and return continuations.
    it("integer path over a map of more than 32 keys in iterator mode", () => {
      const result = mapNext(Type.integer(0), buildBigMap(), iterator);

      assert.deepStrictEqual(result, buildBigChain(bigMapKeys()));
    });

    // JS-only: on the BEAM, maps of more than 32 keys use other integer paths and return continuations.
    it("integer path over a map of more than 32 keys in list mode", () => {
      const result = mapNext(Type.integer(0), buildBigMap(), Type.list());

      const expected = Type.list(
        bigMapKeys().map((key) => Type.tuple([key, key])),
      );

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the map is not a map", () => {
      assertArgumentError(Type.integer(0), Type.atom("foo"), iterator);
    });

    it("raises ArgumentError if the acc is neither iterator nor a list", () => {
      assertArgumentError(Type.integer(0), map, Type.map());
    });

    it("raises ArgumentError if the acc is an atom other than iterator", () => {
      assertArgumentError(Type.integer(0), map, Type.atom("foo"));
    });

    it("raises ArgumentError if the path is negative", () => {
      assertArgumentError(Type.integer(-1), map, iterator);
    });

    it("raises ArgumentError if the path is greater than the map size", () => {
      assertArgumentError(Type.integer(4), map, iterator);
    });

    it("raises ArgumentError if the path is 1 for an empty map", () => {
      assertArgumentError(integer1, Type.map(), iterator);
    });

    it("raises ArgumentError if the path is a float", () => {
      assertArgumentError(Type.float(1.0), map, iterator);
    });

    it("raises ArgumentError if the path is an atom", () => {
      assertArgumentError(atomA, map, iterator);
    });

    it("raises ArgumentError if the key path is an improper list", () => {
      assertArgumentError(
        Type.improperList([integer1, integer2]),
        map,
        iterator,
      );
    });

    it("raises ArgumentError if a key in the path is not in the map", () => {
      assertArgumentError(
        Type.list([integer1, Type.integer(4)]),
        map,
        iterator,
      );
    });

    it("raises ArgumentError if a key path is given in list mode", () => {
      assertArgumentError(Type.list([integer1]), map, Type.list());
    });
  });

  describe("perf_counter_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["perf_counter_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });

  describe("port_call/3", () => {
    const portCall = Erlang_Erts_Internal["port_call/3"];

    it("closed local port", () => {
      const result = portCall(closedPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portCall(remotePort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portCall(
        unknownName,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portCall(nonPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_close/1", () => {
    const portClose = Erlang_Erts_Internal["port_close/1"];

    it("closed local port", () => {
      const result = portClose(closedPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portClose(remotePort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portClose(unknownName);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portClose(nonPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_command/3", () => {
    const portCommand = Erlang_Erts_Internal["port_command/3"];

    it("closed local port", () => {
      const result = portCommand(closedPort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portCommand(remotePort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portCommand(unknownName, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portCommand(nonPort, Type.bitstring("x"), Type.list());

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("both options", () => {
      const opts = Type.list([Type.atom("force"), Type.atom("nosuspend")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("unknown option", () => {
      const opts = Type.list([Type.atom("force"), Type.atom("x")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("non-atom option", () => {
      const opts = Type.list([Type.bitstring("force")]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("improper list of options", () => {
      const opts = Type.improperList([
        Type.atom("force"),
        Type.atom("nosuspend"),
      ]);
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("options not a list", () => {
      const opts = Type.atom("force");
      const result = portCommand(closedPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });

    it("unknown option and not a port", () => {
      const opts = Type.list([Type.atom("x")]);
      const result = portCommand(nonPort, Type.bitstring("x"), opts);

      assert.deepStrictEqual(result, Type.atom("badopt"));
    });
  });

  describe("port_connect/2", () => {
    const portConnect = Erlang_Erts_Internal["port_connect/2"];
    const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [0, 1, 0]);

    it("closed local port", () => {
      const result = portConnect(closedPort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portConnect(remotePort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portConnect(unknownName, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portConnect(nonPort, pid);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_control/3", () => {
    const portControl = Erlang_Erts_Internal["port_control/3"];

    it("closed local port", () => {
      const result = portControl(
        closedPort,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("remote port", () => {
      const result = portControl(
        remotePort,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portControl(
        unknownName,
        Type.integer(0),
        Type.bitstring("x"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("not a port", () => {
      const result = portControl(nonPort, Type.integer(0), Type.bitstring("x"));

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_info/1", () => {
    const portInfo = Erlang_Erts_Internal["port_info/1"];

    it("closed local port", () => {
      const result = portInfo(closedPort);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("remote port", () => {
      const result = portInfo(remotePort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("atom that names no port", () => {
      const result = portInfo(unknownName);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      const result = portInfo(nonPort);

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("port_info/2", () => {
    const portInfo = Erlang_Erts_Internal["port_info/2"];

    it("closed local port", () => {
      const result = portInfo(closedPort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("remote port", () => {
      const result = portInfo(remotePort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });

    it("atom that names no port", () => {
      const result = portInfo(unknownName, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      const result = portInfo(nonPort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });

    it("unknown item, closed local port", () => {
      const result = portInfo(closedPort, Type.atom("x"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("unknown item, not a port", () => {
      const result = portInfo(nonPort, Type.atom("x"));

      assert.deepStrictEqual(result, Type.atom("badtype"));
    });
  });

  describe("time_unit/0", () => {
    it("returns nanoseconds", () => {
      const result = Erlang_Erts_Internal["time_unit/0"]();

      assert.deepStrictEqual(result, Type.integer(1_000_000_000));
    });
  });
});
