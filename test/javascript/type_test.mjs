"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  resetNodeTable,
} from "./support/helpers.mjs";

import ERTS from "../../assets/js/erts.mjs";
import HologramInterpreterError from "../../assets/js/errors/interpreter_error.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Type", () => {
  describe("actionStruct()", () => {
    it("default values", () => {
      assert.deepStrictEqual(
        Type.actionStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Action")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("params"), Type.map()],
          [Type.atom("target"), Type.nil()],
          [Type.atom("delay"), Type.integer(0)],
        ]),
      );
    });

    it("custom values", () => {
      const name = Type.atom("my_action");

      const params = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const target = Type.bitstring("my_target");

      const delay = Type.integer(750);

      const result = Type.actionStruct({name, params, target, delay});

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Action")],
          [Type.atom("name"), name],
          [Type.atom("params"), params],
          [Type.atom("target"), target],
          [Type.atom("delay"), delay],
        ]),
      );
    });
  });

  it("alias()", () => {
    const result = Type.alias("Aaa.Bbb");
    const expected = Type.atom("Elixir.Aaa.Bbb");

    assert.deepStrictEqual(result, expected);
  });

  describe("anonymousFunction()", () => {
    it("without name and waiting body", () => {
      ERTS.funSequence.reset();

      const arity = 3;
      const clauses = ["clause_dummy_1", "clause_dummy_2"];

      const context = contextFixture({
        vars: {a: Type.integer(1), b: Type.integer(2)},
      });

      const result = Type.anonymousFunction(arity, clauses, context);

      const expected = {
        type: "anonymous_function",
        arity: arity,
        asyncClauses: null,
        capturedFunction: null,
        capturedModule: null,
        clauses: clauses,
        context: context,
        name: null,
        uniq: 1,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("with name and waiting body", () => {
      ERTS.funSequence.reset();

      const arity = 3;
      const clauses = ["clause_dummy_1", "clause_dummy_2"];
      const asyncClauses = ["async_clause_dummy_1", "async_clause_dummy_2"];

      const context = contextFixture({
        vars: {a: Type.integer(1), b: Type.integer(2)},
      });

      const result = Type.anonymousFunction(
        arity,
        clauses,
        context,
        "-my_fun/2-fun-0-",
        asyncClauses,
      );

      const expected = {
        type: "anonymous_function",
        arity: arity,
        asyncClauses: asyncClauses,
        capturedFunction: null,
        capturedModule: null,
        clauses: clauses,
        context: context,
        name: "-my_fun/2-fun-0-",
        uniq: 1,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("keeps pending matches out of the function's context", () => {
      const context = contextFixture({
        vars: {a: Type.integer(1), __matched__: {b: Type.integer(2)}},
      });

      const result = Type.anonymousFunction(1, ["clause_dummy"], context);

      assert.deepStrictEqual(result.context.vars, {a: Type.integer(1)});

      assert.deepStrictEqual(context.vars, {
        a: Type.integer(1),
        __matched__: {b: Type.integer(2)},
      });
    });
  });

  it("atom()", () => {
    const result = Type.atom("test");
    const expected = {type: "atom", value: "test"};

    assert.deepStrictEqual(result, expected);
  });

  describe("bitstring()", () => {
    it("builds bitstring from string value", () => {
      const result = Type.bitstring("abc");

      const expected = {
        type: "bitstring",
        text: "abc",
        bytes: null,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("builds bitstring from hex digits when the encoding says so", () => {
      const result = Type.bitstring("f091a3", "hex");

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([240, 145, 163]),
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("reads a string as text unless an encoding says otherwise", () => {
      const result = Type.bitstring("f091a3");

      const expected = {
        type: "bitstring",
        text: "f091a3",
        bytes: null,
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("builds bitstring from segments array", () => {
      const segment1 = Type.bitstringSegment(Type.integer(97), {
        type: "integer",
      });

      const segment2 = Type.bitstringSegment(Type.integer(98), {
        type: "integer",
      });

      const result = Type.bitstring([segment1, segment2]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([97, 98]),
        leftoverBitCount: 0,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("builds bitstring from bits array", () => {
      const result = Type.bitstring([1, 0, 1, 0, 1]);

      const expected = {
        type: "bitstring",
        text: null,
        bytes: new Uint8Array([168]),
        leftoverBitCount: 5,
        hex: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  it("bitstringPattern()", () => {
    const segment1 = Type.bitstringSegment(Type.integer(1), {
      type: "integer",
    });
    const segment2 = Type.bitstringSegment(Type.integer(2), {
      type: "integer",
    });

    const result = Type.bitstringPattern([segment1, segment2]);

    const expected = {
      type: "bitstring_pattern",
      segments: [segment1, segment2],
    };

    assert.deepStrictEqual(result, expected);
  });

  describe("bitstringSegment()", () => {
    it("builds bitstring segment when no modifiers (except type) are given", () => {
      const result = Type.bitstringSegment(Type.integer(123), {
        type: "integer",
      });

      const expected = {
        value: {type: "integer", value: 123n},
        type: "integer",
        size: null,
        unit: null,
        signedness: null,
        endianness: null,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("builds bitstring segment when all modifiers are given", () => {
      const result = Type.bitstringSegment(Type.integer(123), {
        endianness: "little",
        signedness: "unsigned",
        unit: 3n,
        size: Type.integer(8),
        type: "integer",
      });

      const expected = {
        value: {type: "integer", value: 123n},
        type: "integer",
        size: Type.integer(8),
        unit: 3n,
        signedness: "unsigned",
        endianness: "little",
      };

      assert.deepStrictEqual(result, expected);
    });

    it("builds bitstring segment when single modifier (except type) is given", () => {
      const result = Type.bitstringSegment(Type.integer(123), {
        signedness: "unsigned",
        type: "integer",
      });

      const expected = {
        value: {type: "integer", value: 123n},
        type: "integer",
        size: null,
        unit: null,
        signedness: "unsigned",
        endianness: null,
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("boolean()", () => {
    it("returns boxed true value", () => {
      const result = Type.boolean(true);
      const expected = {type: "atom", value: "true"};

      assert.deepStrictEqual(result, expected);
    });

    it("returns boxed false value", () => {
      const result = Type.boolean(false);
      const expected = {type: "atom", value: "false"};

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("charlist()", () => {
    it("converts ASCII string to list of character code points", () => {
      const result = Type.charlist("abc");

      const expected = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts string with special characters to list of code points", () => {
      const result = Type.charlist("a\nb");

      const expected = Type.list([
        Type.integer(97),
        Type.integer(10),
        Type.integer(98),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts Unicode string to list of code points", () => {
      const result = Type.charlist("😀全息图");

      const expected = Type.list([
        Type.integer(128512),
        Type.integer(20840),
        Type.integer(24687),
        Type.integer(22270),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts empty string to empty list", () => {
      const result = Type.charlist("");
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("cloneMap()", () => {
    it("creates a shallow clone of the map", () => {
      const original = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const cloned = Type.cloneMap(original);

      assert.deepStrictEqual(cloned, original);
      assert.notEqual(cloned, original);
      assert.notEqual(cloned.data, original.data);
    });

    it("modifications to the cloned map do not affect the original", () => {
      const original = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const cloned = Type.cloneMap(original);

      cloned.data[Type.encodeMapKey(Type.atom("c"))] = [
        Type.atom("c"),
        Type.integer(3),
      ];

      assert.equal(Object.keys(original.data).length, 2);
      assert.equal(Object.keys(cloned.data).length, 3);
    });
  });

  describe("commandStruct()", () => {
    it("default values", () => {
      assert.deepStrictEqual(
        Type.commandStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Command")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("params"), Type.map()],
          [Type.atom("target"), Type.nil()],
        ]),
      );
    });

    it("custom values", () => {
      const name = Type.atom("my_command");

      const params = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const target = Type.bitstring("my_target");

      const result = Type.commandStruct({name, params, target});

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Command")],
          [Type.atom("name"), name],
          [Type.atom("params"), params],
          [Type.atom("target"), target],
        ]),
      );
    });
  });

  describe("componentMetadataStruct()", () => {
    it("default values", () => {
      assert.deepStrictEqual(
        Type.componentMetadataStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Metadata")],
          [Type.atom("unready"), Type.map()],
        ]),
      );
    });

    it("custom values", () => {
      const unready = Type.map([[Type.atom("a"), Type.boolean(true)]]);

      assert.deepStrictEqual(
        Type.componentMetadataStruct({unready}),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Metadata")],
          [Type.atom("unready"), unready],
        ]),
      );
    });

    it("shares no default map between two structs", () => {
      const [unready1, unready2] = [1, 2].map(
        () => Type.componentMetadataStruct().data["atom(unready)"][1],
      );

      assert.notStrictEqual(unready1, unready2);
    });
  });

  describe("componentStruct()", () => {
    it("default values", () => {
      assert.deepStrictEqual(
        Type.componentStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component")],
          [Type.atom("derived"), Type.map()],
          [Type.atom("emitted_context"), Type.map()],
          [Type.atom("next_action"), Type.nil()],
          [Type.atom("next_command"), Type.nil()],
          [Type.atom("next_page"), Type.nil()],
          [Type.atom("props"), Type.map()],
          [Type.atom("state"), Type.map()],
          [
            Type.atom("__meta__"),
            Type.map([
              [
                Type.atom("__struct__"),
                Type.alias("Hologram.Component.Metadata"),
              ],
              [Type.atom("unready"), Type.map()],
            ]),
          ],
        ]),
      );
    });

    it("custom values", () => {
      const derived = Type.map([[Type.atom("g"), Type.integer(7)]]);

      const emittedContext = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const nextAction = Type.actionStruct({name: "my_action"});

      const nextCommand = Type.commandStruct({name: "my_command"});

      const nextPage = Type.tuple([
        Type.alias("MyPage"),
        Type.keywordList([
          [Type.atom("x"), Type.integer(5)],
          [Type.atom("y"), Type.integer(6)],
        ]),
      ]);

      const props = Type.map([
        [Type.atom("c"), Type.integer(3)],
        [Type.atom("d"), Type.integer(4)],
      ]);

      const state = Type.map([
        [Type.atom("e"), Type.integer(5)],
        [Type.atom("f"), Type.integer(6)],
      ]);

      const unready = Type.map([[Type.atom("g"), Type.boolean(true)]]);

      const result = Type.componentStruct({
        derived,
        emittedContext,
        meta: Type.componentMetadataStruct({unready}),
        nextAction,
        nextCommand,
        nextPage,
        props,
        state,
      });

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component")],
          [Type.atom("derived"), derived],
          [Type.atom("emitted_context"), emittedContext],
          [Type.atom("next_action"), nextAction],
          [Type.atom("next_command"), nextCommand],
          [Type.atom("next_page"), nextPage],
          [Type.atom("props"), props],
          [Type.atom("state"), state],
          [
            Type.atom("__meta__"),
            Type.map([
              [
                Type.atom("__struct__"),
                Type.alias("Hologram.Component.Metadata"),
              ],
              [Type.atom("unready"), unready],
            ]),
          ],
        ]),
      );
    });
  });

  it("consPattern()", () => {
    const head = Type.integer(1);
    const tail = Type.list([Type.integer(2), Type.integer(3)]);
    const result = Type.consPattern(head, tail);

    const expected = {type: "cons_pattern", head: head, tail: tail};
    assert.deepStrictEqual(result, expected);
  });

  // TODO: refactor test names - use the same pattern as for reference type
  describe("encodeMapKey()", () => {
    it("encodes boxed anonymous function value as map key", () => {
      ERTS.funSequence.reset();

      const anonymousFunction = Type.anonymousFunction(
        "dummyArity",
        "dummyClauses",
        "dummyContext",
      );

      const result = Type.encodeMapKey(anonymousFunction);

      assert.equal(result, "anonymous_function(1)");
    });

    it("encodes different boxed anonymous function values as different map keys", () => {
      const fun1 = Type.anonymousFunction(1, [], contextFixture());
      const fun2 = Type.anonymousFunction(1, [], contextFixture());

      assert.notEqual(Type.encodeMapKey(fun1), Type.encodeMapKey(fun2));
    });

    it("encodes boxed captures of the same function as the same map key", () => {
      const context = contextFixture();
      const capture1 = Type.functionCapture(
        "MyModule",
        "my_fun",
        2,
        [],
        context,
      );

      const capture2 = Type.functionCapture(
        "MyModule",
        "my_fun",
        2,
        [],
        context,
      );

      const expected = 'function_capture(["MyModule","my_fun",2])';

      assert.equal(Type.encodeMapKey(capture1), expected);
      assert.equal(Type.encodeMapKey(capture2), expected);
    });

    it("encodes boxed captures that differ in module, function or arity as different map keys", () => {
      const context = contextFixture();

      const encodedKeys = [
        Type.functionCapture("MyModule", "my_fun", 2, [], context),
        Type.functionCapture("OtherModule", "my_fun", 2, [], context),
        Type.functionCapture("MyModule", "other_fun", 2, [], context),
        Type.functionCapture("MyModule", "my_fun", 3, [], context),
      ].map((capture) => Type.encodeMapKey(capture));

      assert.equal(new Set(encodedKeys).size, 4);
    });

    it("encodes boxed atom value as map key", () => {
      const atom = Type.atom("abc");
      const result = Type.encodeMapKey(atom);

      assert.equal(result, "atom(abc)");
    });

    it("encodes boxed bitstring value as map key", () => {
      const bitstring = Type.bitstring("Hologram");
      const result = Type.encodeMapKey(bitstring);

      assert.equal(result, "s8:Hologram");
    });

    it("encodes boxed float value as map key", () => {
      const float = Type.float(1.23);
      const result = Type.encodeMapKey(float);

      assert.equal(result, "float(1.23)");
    });

    it("encodes 0.0 and -0.0 as different map keys", () => {
      assert.equal(Type.encodeMapKey(Type.float(0.0)), "float(0)");
      assert.equal(Type.encodeMapKey(Type.float(-0.0)), "float(-0)");
    });

    it("encodes boxed tuple values holding 0.0 and -0.0 as different map keys", () => {
      const tuple1 = Type.tuple([Type.float(0.0)]);
      const tuple2 = Type.tuple([Type.float(-0.0)]);

      assert.equal(Type.encodeMapKey(tuple1), "tuple(8:float(0))");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(9:float(-0))");
    });

    it("encodes boxed integer value as map key", () => {
      const integer = Type.integer(123);
      const result = Type.encodeMapKey(integer);

      assert.equal(result, "integer(123)");
    });

    it("encodes empty boxed list value as map key", () => {
      const result = Type.encodeMapKey(Type.list());

      assert.equal(result, "list()");
    });

    it("encodes non-empty boxed list value as map key", () => {
      const list = Type.list([Type.integer(1), Type.atom("b")]);
      const result = Type.encodeMapKey(list);

      assert.equal(result, "list(10:integer(1)7:atom(b))");
    });

    // A string holding a comma must not read as two strings, or the two lists below would share a
    // key and a map holding both would keep one entry.
    it("encodes boxed list values whose strings would join the same way as different map keys", () => {
      const list1 = Type.list([Type.bitstring("yes,sir")]);
      const list2 = Type.list([Type.bitstring("yes"), Type.bitstring("ir")]);

      assert.equal(Type.encodeMapKey(list1), "list(10:s7:yes,sir)");
      assert.equal(Type.encodeMapKey(list2), "list(6:s3:yes5:s2:ir)");
    });

    it("encodes boxed list values whose atoms would join the same way as different map keys", () => {
      const list1 = Type.list([Type.atom("a"), Type.atom("b")]);
      const list2 = Type.list([Type.atom("a),atom(b")]);

      assert.equal(Type.encodeMapKey(list1), "list(7:atom(a)7:atom(b))");
      assert.equal(Type.encodeMapKey(list2), "list(15:atom(a),atom(b))");
    });

    it("encodes boxed improper list value as map key", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      const result = Type.encodeMapKey(list);

      assert.equal(result, "improper_list(10:integer(1)10:integer(2))");
    });

    // An improper list holds its tail as the last item of its data, like the proper list holding
    // the same items, so a map holding both would keep one entry if they shared a key.
    it("encodes a proper and an improper list holding the same items as different map keys", () => {
      const items = [Type.integer(1), Type.integer(2), Type.integer(3)];
      const map = Type.map([
        [Type.list(items), Type.atom("proper")],
        [Type.improperList(items), Type.atom("improper")],
      ]);

      assert.equal(Object.keys(map.data).length, 2);
    });

    it("encodes empty boxed map value as map key", () => {
      const result = Type.encodeMapKey(Type.map());

      assert.equal(result, "map()");
    });

    it("encodes non-empty boxed map value as map key", () => {
      const map = Type.map([
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(1)],
      ]);

      const result = Type.encodeMapKey(map);

      assert.equal(result, "map(7:atom(a)10:integer(1)7:atom(b)10:integer(2))");
    });

    it("encodes boxed map values whose atoms would join the same way as different map keys", () => {
      const map1 = Type.map([
        [Type.atom("a"), Type.atom("b")],
        [Type.atom("c"), Type.atom("d")],
      ]);

      const map2 = Type.map([[Type.atom("a"), Type.atom("b),atom(c):atom(d")]]);

      assert.equal(
        Type.encodeMapKey(map1),
        "map(7:atom(a)7:atom(b)7:atom(c)7:atom(d))",
      );

      assert.equal(
        Type.encodeMapKey(map2),
        "map(7:atom(a)23:atom(b),atom(c):atom(d))",
      );
    });

    it("encodes boxed map values holding tuples whose atoms would join the same way as different map keys", () => {
      const map1 = Type.map([
        [Type.atom("k"), Type.tuple([Type.atom("a"), Type.atom("b")])],
      ]);

      const map2 = Type.map([
        [Type.atom("k"), Type.tuple([Type.atom("a),atom(b")])],
      ]);

      assert.notEqual(Type.encodeMapKey(map1), Type.encodeMapKey(map2));
    });

    it("encodes boxed pid value as map key", () => {
      const pid = Type.pid("my_node@my_host", [11, 222, 3]);
      const result = Type.encodeMapKey(pid);

      assert.equal(result, "pid(11.222.3,my_node@my_host)");
    });

    it("encodes boxed pid values that differ in a segment or the node as different map keys", () => {
      const pid = Type.pid("my_node@my_host", [11, 222, 3]);
      const pidOtherSegment = Type.pid("my_node@my_host", [11, 222, 4]);
      const pidOtherNode = Type.pid("other_node@my_host", [11, 222, 3]);

      assert.equal(Type.encodeMapKey(pid), "pid(11.222.3,my_node@my_host)");

      assert.equal(
        Type.encodeMapKey(pidOtherSegment),
        "pid(11.222.4,my_node@my_host)",
      );

      assert.equal(
        Type.encodeMapKey(pidOtherNode),
        "pid(11.222.3,other_node@my_host)",
      );
    });

    it("encodes boxed port value as map key", () => {
      const port = Type.port("my_node@my_host", [11, 3]);
      const result = Type.encodeMapKey(port);

      assert.equal(result, "port(11.3,my_node@my_host)");
    });

    it("encodes a boxed pid and a boxed port with the same fields as different map keys", () => {
      const pid = Type.pid("my_node@my_host", [11, 3]);
      const port = Type.port("my_node@my_host", [11, 3]);

      assert.equal(Type.encodeMapKey(pid), "pid(11.3,my_node@my_host)");
      assert.equal(Type.encodeMapKey(port), "port(11.3,my_node@my_host)");
    });

    it("reference type", () => {
      resetNodeTable();

      const node = ERTS.nodeTable.CLIENT_NODE;
      const ref = Type.reference(node, 0, [3, 2, 1]);
      const result = Type.encodeMapKey(ref);

      assert.equal(result, "r0.1.2.3");
    });

    it("encodes empty boxed tuple value as map key", () => {
      const result = Type.encodeMapKey(Type.tuple([]));

      assert.equal(result, "tuple()");
    });

    it("encodes non-empty boxed tuple value as map key", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("b")]);
      const result = Type.encodeMapKey(tuple);

      assert.equal(result, "tuple(10:integer(1)7:atom(b))");
    });

    it("encodes boxed tuple values whose strings would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([
        Type.atom("room"),
        Type.bitstring("a,sb"),
        Type.bitstring("c"),
      ]);

      const tuple2 = Type.tuple([
        Type.atom("room"),
        Type.bitstring("a"),
        Type.bitstring("b"),
        Type.bitstring("c"),
      ]);

      assert.equal(
        Type.encodeMapKey(tuple1),
        "tuple(10:atom(room)7:s4:a,sb4:s1:c)",
      );

      assert.equal(
        Type.encodeMapKey(tuple2),
        "tuple(10:atom(room)4:s1:a4:s1:b4:s1:c)",
      );
    });

    it("encodes boxed tuple values whose atoms would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const tuple2 = Type.tuple([Type.atom("a),atom(b")]);

      assert.equal(Type.encodeMapKey(tuple1), "tuple(7:atom(a)7:atom(b))");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(15:atom(a),atom(b))");
    });

    it("encodes boxed tuple values whose atom and integer would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.atom("x"), Type.integer(1)]);
      const tuple2 = Type.tuple([Type.atom("x),integer(1")]);

      assert.equal(Type.encodeMapKey(tuple1), "tuple(7:atom(x)10:integer(1))");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(18:atom(x),integer(1))");
    });

    it("encodes boxed tuple values whose pids would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([
        Type.pid("a@b", [1, 2, 3]),
        Type.pid("c@d", [4, 5, 6]),
      ]);

      const tuple2 = Type.tuple([Type.pid("a@b),pid(4.5.6,c@d", [1, 2, 3])]);

      assert.equal(
        Type.encodeMapKey(tuple1),
        "tuple(14:pid(1.2.3,a@b)14:pid(4.5.6,c@d))",
      );

      assert.equal(
        Type.encodeMapKey(tuple2),
        "tuple(29:pid(1.2.3,a@b),pid(4.5.6,c@d))",
      );
    });
  });

  it("errorStruct()", () => {
    const result = Type.errorStruct("Aaa.Bbb", "abc");

    const expected = {
      type: "map",
      data: {
        "atom(__exception__)": [Type.atom("__exception__"), Type.boolean(true)],
        "atom(__struct__)": [Type.atom("__struct__"), Type.alias("Aaa.Bbb")],
        "atom(message)": [Type.atom("message"), Type.bitstring("abc")],
      },
    };

    assert.deepStrictEqual(result, expected);
  });

  it("float()", () => {
    const result = Type.float(1.23);
    const expected = {type: "float", value: 1.23};

    assert.deepStrictEqual(result, expected);
  });

  it("functionCapture()", () => {
    ERTS.funSequence.reset();

    const capturedModule = "MyModule";
    const capturedFunction = "my_fun";
    const arity = 2;
    const clauses = ["clause_dummy_1", "clause_dummy_2"];

    const context = contextFixture({
      module: "Aaa.Bbb",
      vars: {a: Type.integer(1), b: Type.integer(2)},
    });

    const result = Type.functionCapture(
      capturedModule,
      capturedFunction,
      arity,
      clauses,
      context,
    );

    const expected = {
      type: "anonymous_function",
      arity: arity,
      asyncClauses: null,
      capturedFunction: capturedFunction,
      capturedModule: capturedModule,
      clauses: clauses,
      context: contextFixture({module: "Aaa.Bbb", vars: {}}),
      name: null,
      uniq: 1,
    };

    assert.deepStrictEqual(result, expected);
  });

  describe("improperList()", () => {
    it("empty list", () => {
      assert.throw(
        () => Type.improperList([]),
        HologramInterpreterError,
        "improper list must have at least 2 items, received [4,[]]",
      );
    });

    it("1 item list", () => {
      assert.throw(
        () => Type.improperList([Type.integer(1)]),
        HologramInterpreterError,
        'improper list must have at least 2 items, received [4,["i1"]]',
      );
    });

    it("2 items list", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.improperList(data);
      const expected = {type: "list", data: data, isProper: false};

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("integer()", () => {
    it("returns boxed integer value given JavaScript integer", () => {
      const result = Type.integer(1);
      const expected = {type: "integer", value: 1n};

      assert.deepStrictEqual(result, expected);
    });

    it("returns boxed integer value given JavaScript bigint", () => {
      const result = Type.integer(1n);
      const expected = {type: "integer", value: 1n};

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("isAlias()", () => {
    it("returns true if the term is a module alias", () => {
      const term = Type.alias("Aaa.Bbb");
      assert.isTrue(Type.isAlias(term));
    });

    it("returns false if the term is an atom, but not a module alias", () => {
      const term = Type.atom("Aaa.Bbb");
      assert.isFalse(Type.isAlias(term));
    });

    it("returns false if the term is not an atom", () => {
      const term = Type.bitstring("Aaa.Bbb");
      assert.isFalse(Type.isAlias(term));
    });
  });

  describe("isAnonymousFunction()", () => {
    it("returns true if the term is an anonymous function", () => {
      const term = Type.anonymousFunction(
        "dummyArity",
        "dummyClauses",
        "dummyContext",
      );

      assert.isTrue(Type.isAnonymousFunction(term));
    });

    it("returns false if the term is not an anonymous function", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isAnonymousFunction(term));
    });
  });

  describe("isAtom()", () => {
    it("returns true for boxed atom value", () => {
      const arg = Type.atom("test");
      const result = Type.isAtom(arg);

      assert.isTrue(result);
    });

    it("returns false for values of type other than boxed atom", () => {
      const arg = Type.integer(123);
      const result = Type.isAtom(arg);

      assert.isFalse(result);
    });
  });

  describe("isBinary()", () => {
    it("returns true if the term is a binary bitsting", () => {
      const term = Type.bitstring("abc");
      assert.isTrue(Type.isBinary(term));
    });

    it("returns false if the term is a non-binary bitstring", () => {
      const term = Type.bitstring([0, 1, 0]);
      assert.isFalse(Type.isBinary(term));
    });

    it("returns false if the term is not a bitstring", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isBinary(term));
    });
  });

  describe("isBitstring()", () => {
    it("returns true if the term is a ", () => {
      const term = Type.bitstring("abc");
      assert.isTrue(Type.isBitstring(term));
    });

    it("returns false if the term is not a bitstring", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isBitstring(term));
    });
  });

  describe("isBitstringPattern()", () => {
    it("returns true if the given object is a boxed bitstring pattern", () => {
      const result = Type.isBitstringPattern(Type.bitstringPattern([]));
      assert.isTrue(result);
    });

    it("returns false if the given object is not a boxed bitstring pattern", () => {
      const result = Type.isBitstringPattern(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("isBoolean()", () => {
    it("returns true for boxed true value", () => {
      const arg = Type.boolean(true);
      const result = Type.isBoolean(arg);

      assert.isTrue(result);
    });

    it("returns true for boxed false value", () => {
      const arg = Type.boolean(false);
      const result = Type.isBoolean(arg);

      assert.isTrue(result);
    });

    it("returns false for boxed nil value", () => {
      const arg = Type.nil();
      const result = Type.isBoolean(arg);

      assert.isFalse(result);
    });

    it("returns false for values which are not boxed booleans", () => {
      const arg = Type.bitstring("true");
      const result = Type.isBoolean(arg);

      assert.isFalse(result);
    });
  });

  describe("isCharlist()", () => {
    it("returns true for proper list of valid codepoints", () => {
      const arg = Type.list([
        Type.integer(104),
        Type.integer(101),
        Type.integer(108),
        Type.integer(108),
        Type.integer(111),
      ]); // "hello"

      const result = Type.isCharlist(arg);

      assert.isTrue(result);
    });

    it("returns true for empty list", () => {
      const arg = Type.list();
      const result = Type.isCharlist(arg);

      assert.isTrue(result);
    });

    it("returns false for improper list", () => {
      const arg = Type.improperList([Type.integer(97), Type.integer(98)]);
      const result = Type.isCharlist(arg);

      assert.isFalse(result);
    });

    it("returns false for non-list type", () => {
      const arg = Type.atom("abc");
      const result = Type.isCharlist(arg);

      assert.isFalse(result);
    });

    it("returns false for list containing non-integer item", () => {
      const arg = Type.list([Type.integer(97), Type.atom("b")]);
      const result = Type.isCharlist(arg);

      assert.isFalse(result);
    });

    it("returns false for list containing invalid codepoint", () => {
      // Max Unicode code point value is 1,114,111 (U+10FFFF)
      const arg = Type.list([Type.integer(97), Type.integer(1_114_113)]);
      const result = Type.isCharlist(arg);

      assert.isFalse(result);
    });
  });

  describe("isCompiledPattern()", () => {
    const ref = Type.reference("nonode@nohost", [0, 1, 2, 3]);

    it("returns true for valid compiled pattern with 'bm' algorithm", () => {
      const term = Type.tuple([Type.atom("bm"), ref]);
      assert.isTrue(Type.isCompiledPattern(term));
    });

    it("returns true for valid compiled pattern with 'ac' algorithm", () => {
      const term = Type.tuple([Type.atom("ac"), ref]);
      assert.isTrue(Type.isCompiledPattern(term));
    });

    it("returns false if term is not a tuple", () => {
      const term = Type.atom("bm");
      assert.isFalse(Type.isCompiledPattern(term));
    });

    it("returns false if tuple has too few elements", () => {
      const term = Type.tuple([Type.atom("bm")]);
      assert.isFalse(Type.isCompiledPattern(term));
    });

    it("returns false if tuple has too many elements", () => {
      const term = Type.tuple([Type.atom("bm"), ref, Type.atom("extra")]);
      assert.isFalse(Type.isCompiledPattern(term));
    });

    it("returns false if first element is not an atom", () => {
      const term = Type.tuple([Type.integer(123), ref]);
      assert.isFalse(Type.isCompiledPattern(term));
    });

    it("returns false if first element is atom with wrong value", () => {
      const term = Type.tuple([Type.atom("wrong"), ref]);
      assert.isFalse(Type.isCompiledPattern(term));
    });

    it("returns false if second element is not a reference", () => {
      const term = Type.tuple([Type.atom("bm"), Type.integer(123)]);
      assert.isFalse(Type.isCompiledPattern(term));
    });
  });

  describe("isConsPattern()", () => {
    it("returns true if the given object is a boxed cons pattern", () => {
      const head = Type.integer(1);
      const tail = Type.list([Type.integer(2), Type.integer(3)]);
      const result = Type.isConsPattern(Type.consPattern(head, tail));

      assert.isTrue(result);
    });

    it("returns false if the given object is not a boxed cons pattern", () => {
      const result = Type.isConsPattern(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("isFalse()", () => {
    it("returns true for boxed false value", () => {
      const arg = Type.atom("false");
      const result = Type.isFalse(arg);

      assert.isTrue(result);
    });

    it("returns false for boxed true value", () => {
      const arg = Type.atom("true");
      const result = Type.isFalse(arg);

      assert.isFalse(result);
    });

    it("returns false for values of types other than boxed atom", () => {
      const arg = Type.integer(123);
      const result = Type.isFalse(arg);

      assert.isFalse(result);
    });
  });

  describe("isFalsy()", () => {
    it("returns true for boxed false value", () => {
      const arg = Type.boolean(false);
      const result = Type.isFalsy(arg);

      assert.isTrue(result);
    });

    it("returns true for boxed nil value", () => {
      const arg = Type.nil();
      const result = Type.isFalsy(arg);

      assert.isTrue(result);
    });

    it("returns false for values other than boxed false or boxed nil values", () => {
      const arg = Type.integer(0);
      const result = Type.isFalsy(arg);

      assert.isFalse(result);
    });
  });

  describe("isFloat()", () => {
    it("returns true for boxed float value", () => {
      const result = Type.isFloat(Type.float(1.23));
      assert.isTrue(result);
    });

    it("returns false for values of types other than boxed float", () => {
      const result = Type.isFloat(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("isImproperList()", () => {
    it("improper list", () => {
      const term = Type.improperList([Type.integer(1), Type.integer(2)]);
      assert.isTrue(Type.isImproperList(term));
    });

    it("proper list", () => {
      const term = Type.list([Type.integer(1), Type.integer(2)]);
      assert.isFalse(Type.isImproperList(term));
    });

    it("not a list", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isImproperList(term));
    });
  });

  describe("isInteger()", () => {
    it("returns true for boxed integer value", () => {
      const result = Type.isInteger(Type.integer(123));
      assert.isTrue(result);
    });

    it("returns false for values of types other than boxed integer", () => {
      const result = Type.isInteger(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("isKeywordList()", () => {
    it("empty keyword list", () => {
      const term = Type.keywordList();
      assert.isTrue(Type.isKeywordList(term));
    });

    it("non-empty keyword list", () => {
      const term = Type.keywordList([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.isTrue(Type.isKeywordList(term));
    });

    it("not a keyword list, all items are 2-tuples", () => {
      const term = Type.keywordList([
        [Type.atom("a"), Type.integer(1)],
        [Type.string("b"), Type.integer(2)],
      ]);

      assert.isFalse(Type.isKeywordList(term));
    });

    it("not a keyword list, some items are not 2-tuples", () => {
      const term = Type.keywordList([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2), Type.string("c")],
      ]);

      assert.isFalse(Type.isKeywordList(term));
    });
  });

  describe("isList()", () => {
    it("returns true for boxed list value", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.isTrue(Type.isList(list));
    });

    it("returns false for values of types other than boxed list", () => {
      const result = Type.isList(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("isMap()", () => {
    it("returns true if the term is a map", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.isTrue(Type.isMap(term));
    });

    it("returns false if the term is not a map", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isMap(term));
    });
  });

  describe("isMatchPlaceholder()", () => {
    it("returns true if the given object is a boxed match placeholder", () => {
      const result = Type.isMatchPlaceholder(Type.matchPlaceholder());
      assert.isTrue(result);
    });

    it("returns false if the given object is not a boxed match placeholder", () => {
      const result = Type.isMatchPlaceholder(Type.integer(1));
      assert.isFalse(result);
    });
  });

  describe("isNativeValueStruct()", () => {
    it("returns true for a NativeValue struct", () => {
      const term = Type.nativeValueStruct("object", ERTS.uniqueReference());

      assert.isTrue(Type.isNativeValueStruct(term));
    });

    it("returns false for a different struct", () => {
      const term = Type.struct("Range", [
        [Type.atom("first"), Type.integer(1)],
        [Type.atom("last"), Type.integer(10)],
        [Type.atom("step"), Type.integer(1)],
      ]);

      assert.isFalse(Type.isNativeValueStruct(term));
    });

    it("returns false for a plain map", () => {
      const term = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.isFalse(Type.isNativeValueStruct(term));
    });

    it("returns false for a non-map term", () => {
      assert.isFalse(Type.isNativeValueStruct(Type.atom("test")));
    });
  });

  describe("isNil()", () => {
    it("returns true for boxed atom with 'nil' value", () => {
      const arg = Type.nil();
      const result = Type.isNil(arg);

      assert.isTrue(result);
    });

    it("returns false for boxed atom with value other than 'nil'", () => {
      const arg = Type.atom("abc");
      const result = Type.isNil(arg);

      assert.isFalse(result);
    });

    it("returns false for values of type other than boxed atom", () => {
      const arg = Type.bitstring("nil");
      const result = Type.isNil(arg);

      assert.isFalse(result);
    });
  });

  describe("isNumber()", () => {
    it("returns true for boxed floats", () => {
      const arg = Type.float(1.23);
      const result = Type.isNumber(arg);

      assert.isTrue(result);
    });

    it("returns true for boxed integers", () => {
      const arg = Type.integer(1);
      const result = Type.isNumber(arg);

      assert.isTrue(result);
    });

    it("returns false for boxed types other than float or integer", () => {
      const arg = Type.atom("abc");
      const result = Type.isNumber(arg);

      assert.isFalse(result);
    });
  });

  describe("isPid()", () => {
    it("returns true if the term is a pid", () => {
      const term = Type.pid("my_node@my_host", [0, 11, 222]);
      assert.isTrue(Type.isPid(term));
    });

    it("returns false if the term is not a pid", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isPid(term));
    });
  });

  describe("isPort()", () => {
    it("returns true if the term is a port", () => {
      const term = Type.port("nonode@nohost", [0, 11]);
      assert.isTrue(Type.isPort(term));
    });

    it("returns false if the term is not a port", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isPort(term));
    });
  });

  describe("isProperList()", () => {
    it("returns true for proper boxed list", () => {
      const arg = Type.list([Type.integer(1), Type.integer(2)]);
      const result = Type.isProperList(arg);

      assert.isTrue(result);
    });

    it("returns false for improper boxed list", () => {
      const arg = Type.improperList([Type.integer(1), Type.integer(2)]);
      const result = Type.isProperList(arg);

      assert.isFalse(result);
    });

    it("returns false for boxed types other than list", () => {
      const arg = Type.atom("abc");
      const result = Type.isProperList(arg);

      assert.isFalse(result);
    });
  });

  describe("isRange()", () => {
    it("is a range", () => {
      const term = Type.range(123, 234, 345);
      assert.isTrue(Type.isRange(term));
    });

    it("is a struct that is not a range", () => {
      const term = Type.struct("MyStruct", [
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.isFalse(Type.isRange(term));
    });

    it("is a map that is not a struct", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.isFalse(Type.isRange(term));
    });

    it("is not a map", () => {
      const term = Type.integer(123);
      assert.isFalse(Type.isRange(term));
    });
  });

  describe("isRecordTuple()", () => {
    const term = Type.tuple([
      Type.atom("re_pattern"),
      Type.integer(1),
      Type.integer(2),
    ]);

    it("returns true for a tuple with the given tag and arity", () => {
      assert.isTrue(Type.isRecordTuple(term, "re_pattern", 3));
    });

    it("returns false for a tuple with another tag", () => {
      assert.isFalse(Type.isRecordTuple(term, "other_tag", 3));
    });

    it("returns false for a tuple with another arity", () => {
      assert.isFalse(Type.isRecordTuple(term, "re_pattern", 4));
    });

    it("returns false for a tuple with a non-atom first element", () => {
      const untagged = Type.tuple([Type.integer(1), Type.integer(2)]);

      assert.isFalse(Type.isRecordTuple(untagged, "re_pattern", 2));
    });

    it("returns false for an empty tuple", () => {
      assert.isFalse(Type.isRecordTuple(Type.tuple([]), "re_pattern", 0));
    });

    it("returns false for a non-tuple term", () => {
      assert.isFalse(Type.isRecordTuple(Type.atom("abc"), "re_pattern", 1));
    });
  });

  describe("isReference()", () => {
    it("returns true if the term is a reference", () => {
      const term = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);
      assert.isTrue(Type.isReference(term));
    });

    it("returns false if the term is not a reference", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isReference(term));
    });
  });

  describe("isStruct()", () => {
    const struct = Type.struct("Aaa.Bbb", [[Type.atom("a"), Type.integer(1)]]);

    it("not a map", () => {
      const result = Type.isStruct(Type.integer(123));

      assert.isFalse(result);
    });

    it("a map that is not a struct", () => {
      const result = Type.isStruct(
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      );

      assert.isFalse(result);
    });

    it("a struct", () => {
      const result = Type.isStruct(struct);

      assert.isTrue(result);
    });

    it("a struct with matching module", () => {
      const result = Type.isStruct(struct, "Aaa.Bbb");

      assert.isTrue(result);
    });

    it("a struct with non-matching module", () => {
      const result = Type.isStruct(struct, "Ccc.Ddd");

      assert.isFalse(result);
    });

    it("not a struct with module specified", () => {
      const result = Type.isStruct(Type.integer(123), "Aaa.Bbb");

      assert.isFalse(result);
    });
  });

  describe("isTrue()", () => {
    it("returns true for boxed true value", () => {
      const arg = Type.atom("true");
      const result = Type.isTrue(arg);

      assert.isTrue(result);
    });

    it("returns false for boxed false value", () => {
      const arg = Type.atom("false");
      const result = Type.isTrue(arg);

      assert.isFalse(result);
    });

    it("returns false for values of types other than boxed atom", () => {
      const arg = Type.integer(123);
      const result = Type.isTrue(arg);

      assert.isFalse(result);
    });
  });

  describe("isTruthy()", () => {
    it("returns false for boxed false value", () => {
      const arg = Type.boolean(false);
      const result = Type.isTruthy(arg);

      assert.isFalse(result);
    });

    it("returns false for boxed nil value", () => {
      const arg = Type.nil();
      const result = Type.isTruthy(arg);

      assert.isFalse(result);
    });

    it("returns true for values other than boxed false or boxed nil values", () => {
      const arg = Type.integer(0);
      const result = Type.isTruthy(arg);

      assert.isTrue(result);
    });
  });

  describe("isTuple()", () => {
    it("returns true if the term is a tuple", () => {
      const term = Type.tuple([Type.integer(1), Type.integer(2)]);
      assert.isTrue(Type.isTuple(term));
    });

    it("returns false if the term is not a tuple", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isTuple(term));
    });
  });

  describe("isVariablePattern()", () => {
    it("returns true if the given object is a boxed variable pattern", () => {
      const result = Type.isVariablePattern(Type.variablePattern("abc"));
      assert.isTrue(result);
    });

    it("returns false if the given object is not a boxed variable pattern", () => {
      const result = Type.isVariablePattern(Type.atom("abc"));
      assert.isFalse(result);
    });
  });

  describe("list()", () => {
    it("empty", () => {
      const result = Type.list();
      const expected = {type: "list", data: [], isProper: true};

      assert.deepStrictEqual(result, expected);
    });

    it("non-empty", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.list(data);
      const expected = {type: "list", data: data, isProper: true};

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("keywordList()", () => {
    it("empty", () => {
      assert.deepStrictEqual(Type.keywordList(), Type.list());
    });

    it("non-empty", () => {
      const data = [
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ];

      const result = Type.keywordList(data);

      const expected = Type.list([
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.tuple([Type.atom("b"), Type.integer(2)]),
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("map()", () => {
    it("returns empty boxed map value", () => {
      const expected = {type: "map", data: {}};

      assert.deepStrictEqual(Type.map(), expected);
    });

    it("returns non-empty boxed map value", () => {
      const inputData = [
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ];

      const expectedData = {
        "atom(a)": [Type.atom("a"), Type.integer(1)],
        "atom(b)": [Type.atom("b"), Type.integer(2)],
      };

      const expected = {type: "map", data: expectedData};

      assert.deepStrictEqual(Type.map(inputData), expected);
    });

    it("if the same key appears more than once, the latter (right-most) value is used and the previous values are ignored", () => {
      const inputData = [
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(3)],
        [Type.atom("b"), Type.integer(4)],
        [Type.atom("a"), Type.integer(5)],
        [Type.atom("b"), Type.integer(6)],
      ];

      const expectedData = {
        "atom(a)": [Type.atom("a"), Type.integer(5)],
        "atom(b)": [Type.atom("b"), Type.integer(6)],
      };

      const expected = {type: "map", data: expectedData};

      assert.deepStrictEqual(Type.map(inputData), expected);
    });

    it("keeps keys apart whose strings would join the same way", () => {
      const key1 = Type.list([Type.bitstring("yes,sir")]);
      const key2 = Type.list([Type.bitstring("yes"), Type.bitstring("ir")]);

      const inputData = [
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ];

      const expectedData = {
        "list(10:s7:yes,sir)": [key1, Type.integer(1)],
        "list(6:s3:yes5:s2:ir)": [key2, Type.integer(2)],
      };

      const expected = {type: "map", data: expectedData};

      assert.deepStrictEqual(Type.map(inputData), expected);
    });

    it("keeps keys apart whose atoms would join the same way", () => {
      const key1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const key2 = Type.tuple([Type.atom("a),atom(b")]);

      const map = Type.map([
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);

      assert.deepStrictEqual(Object.values(map.data), [
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);
    });

    it("keeps 0.0 and -0.0 keys apart", () => {
      const key1 = Type.float(0.0);
      const key2 = Type.float(-0.0);

      const map = Type.map([
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);

      assert.deepStrictEqual(Object.values(map.data), [
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);
    });

    it("keeps different pid keys apart", () => {
      const pid1 = Type.pid("my_node@my_host", [11, 222, 3]);
      const pid2 = Type.pid("my_node@my_host", [11, 222, 4]);

      const inputData = [
        [pid1, Type.integer(1)],
        [pid2, Type.integer(2)],
      ];

      const expectedData = {
        "pid(11.222.3,my_node@my_host)": [pid1, Type.integer(1)],
        "pid(11.222.4,my_node@my_host)": [pid2, Type.integer(2)],
      };

      const expected = {type: "map", data: expectedData};

      assert.deepStrictEqual(Type.map(inputData), expected);
    });
  });

  it("matchPlaceholder()", () => {
    assert.deepStrictEqual(Type.matchPlaceholder(), {
      type: "match_placeholder",
    });
  });

  describe("maybeNormalizeNumberTerms()", () => {
    it("left is integer, right is integer", () => {
      const term1 = Type.integer(1);
      const term2 = Type.integer(2);
      const result = Type.maybeNormalizeNumberTerms(term1, term2);
      const expected = ["integer", term1, term2];

      assert.deepStrictEqual(result, expected);
    });

    it("left is integer, right is float", () => {
      const term1 = Type.integer(1);
      const term2 = Type.float(2.0);
      const result = Type.maybeNormalizeNumberTerms(term1, term2);
      const expected = ["float", Type.float(1.0), term2];

      assert.deepStrictEqual(result, expected);
    });

    it("left is float, right is integer", () => {
      const term1 = Type.float(1.0);
      const term2 = Type.integer(2);
      const result = Type.maybeNormalizeNumberTerms(term1, term2);
      const expected = ["float", term1, Type.float(2.0)];

      assert.deepStrictEqual(result, expected);
    });

    it("left is float, right is float", () => {
      const term1 = Type.float(1.0);
      const term2 = Type.float(2.0);
      const result = Type.maybeNormalizeNumberTerms(term1, term2);
      const expected = ["float", term1, term2];

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("nativeValueStruct()", () => {
    it("object type with reference value", () => {
      const ref = ERTS.uniqueReference();
      const result = Type.nativeValueStruct("object", ref);

      const expected = Type.struct("Hologram.JS.NativeValue", [
        [Type.atom("type"), Type.atom("object")],
        [Type.atom("value"), ref],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("function type with reference value", () => {
      const ref = ERTS.uniqueReference();
      const result = Type.nativeValueStruct("function", ref);

      const expected = Type.struct("Hologram.JS.NativeValue", [
        [Type.atom("type"), Type.atom("function")],
        [Type.atom("value"), ref],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("bigint type with integer value", () => {
      const result = Type.nativeValueStruct("bigint", Type.integer(42));

      const expected = Type.struct("Hologram.JS.NativeValue", [
        [Type.atom("type"), Type.atom("bigint")],
        [Type.atom("value"), Type.integer(42)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("undefined type with nil value", () => {
      const result = Type.nativeValueStruct("undefined", Type.nil());

      const expected = Type.struct("Hologram.JS.NativeValue", [
        [Type.atom("type"), Type.atom("undefined")],
        [Type.atom("value"), Type.nil()],
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  it("nil()", () => {
    assert.deepStrictEqual(Type.nil(), Type.atom("nil"));
  });

  it("pid()", () => {
    const result = Type.pid("my_node@my_host", [11, 222, 3]);

    const expected = {
      type: "pid",
      node: "my_node@my_host",
      segments: [11, 222, 3],
    };

    assert.deepStrictEqual(result, expected);
  });

  it("port()", () => {
    const result = Type.port("nonode@nohost", [11, 3]);

    const expected = {
      type: "port",
      node: "nonode@nohost",
      segments: [11, 3],
    };

    assert.deepStrictEqual(result, expected);
  });

  it("range()", () => {
    const result = Type.range(123, 234, 345);

    const expected = Type.map([
      [Type.atom("__struct__"), Type.alias("Range")],
      [Type.atom("first"), Type.integer(123)],
      [Type.atom("last"), Type.integer(234)],
      [Type.atom("step"), Type.integer(345)],
    ]);

    assert.deepStrictEqual(result, expected);
  });

  it("reference()", () => {
    const result = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

    const expected = {
      type: "reference",
      node: ERTS.nodeTable.CLIENT_NODE,
      creation: 0,
      idWords: [1, 2, 3],
    };

    assert.deepStrictEqual(result, expected);
  });

  it("string()", () => {
    const result = Type.string("test");
    const expected = {type: "string", value: "test"};

    assert.deepStrictEqual(result, expected);
  });

  it("struct()", () => {
    const data = [
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
    ];

    const result = Type.struct("Aaa.Bbb", data);

    const expectedData = {
      "atom(__struct__)": [
        Type.atom("__struct__"),
        Type.atom("Elixir.Aaa.Bbb"),
      ],
      "atom(a)": [Type.atom("a"), Type.integer(1)],
      "atom(b)": [Type.atom("b"), Type.integer(2)],
    };

    const expected = {type: "map", data: expectedData};

    assert.deepStrictEqual(result, expected);
  });

  describe("taskStruct()", () => {
    const mfa = Type.tuple([
      Type.alias("MyModule"),
      Type.atom("my_fun"),
      Type.integer(1),
    ]);

    const owner = Type.pid(NodeTable.CLIENT_NODE, [1, 0, 0]);
    const ref = Type.reference(NodeTable.CLIENT_NODE, 0, [3, 2, 1]);

    it("without pid (defaults to nil)", () => {
      const result = Type.taskStruct(mfa, owner, ref);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("__struct__"), Type.alias("Task")],
          [Type.atom("mfa"), mfa],
          [Type.atom("owner"), owner],
          [Type.atom("pid"), Type.nil()],
          [Type.atom("ref"), ref],
        ]),
      );
    });

    it("with pid", () => {
      const pid = Type.pid("client", [0, 0, 2]);
      const result = Type.taskStruct(mfa, owner, ref, pid);

      assert.deepStrictEqual(
        result,
        Type.map([
          [Type.atom("__struct__"), Type.alias("Task")],
          [Type.atom("mfa"), mfa],
          [Type.atom("owner"), owner],
          [Type.atom("pid"), pid],
          [Type.atom("ref"), ref],
        ]),
      );
    });
  });

  describe("tuple()", () => {
    it("non-empty", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.tuple(data);
      const expected = {type: "tuple", data: data};

      assert.deepStrictEqual(result, expected);
    });

    it("empty", () => {
      const result = Type.tuple();
      const expected = {type: "tuple", data: []};

      assert.deepStrictEqual(result, expected);
    });
  });

  it("variablePattern()", () => {
    const result = Type.variablePattern("test");
    const expected = {type: "variable_pattern", name: "test"};

    assert.deepStrictEqual(result, expected);
  });

  // IMPORTANT!
  // Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/type_test.exs
  // Always update both together.
  describe("consistency tests", () => {
    it("action struct", () => {
      assert.deepStrictEqual(
        Type.actionStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Action")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("params"), Type.map()],
          [Type.atom("target"), Type.nil()],
          [Type.atom("delay"), Type.integer(0)],
        ]),
      );
    });

    it("command struct", () => {
      assert.deepStrictEqual(
        Type.commandStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Command")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("params"), Type.map()],
          [Type.atom("target"), Type.nil()],
        ]),
      );
    });

    it("component metadata struct", () => {
      assert.deepStrictEqual(
        Type.componentMetadataStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component.Metadata")],
          [Type.atom("unready"), Type.map()],
        ]),
      );
    });

    it("component struct", () => {
      assert.deepStrictEqual(
        Type.componentStruct(),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Component")],
          [Type.atom("derived"), Type.map()],
          [Type.atom("emitted_context"), Type.map()],
          [Type.atom("next_action"), Type.nil()],
          [Type.atom("next_command"), Type.nil()],
          [Type.atom("next_page"), Type.nil()],
          [Type.atom("props"), Type.map()],
          [Type.atom("state"), Type.map()],
          [
            Type.atom("__meta__"),
            Type.map([
              [
                Type.atom("__struct__"),
                Type.alias("Hologram.Component.Metadata"),
              ],
              [Type.atom("unready"), Type.map()],
            ]),
          ],
        ]),
      );
    });
  });
});
