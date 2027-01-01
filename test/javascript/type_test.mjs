"use strict";

import {
  assert,
  clauseFunFixture,
  contextFixture,
  DEEP_NESTING,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineRuntimeGlobals,
  freshAtomName,
  nativeRecordFixture,
  resetNodeTable,
  sinon,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramInterpreterError from "../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import AtomOrder from "../../assets/js/persistent_map/atom_order.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import KeyHash from "../../assets/js/persistent_map/key_hash.mjs";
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

  describe("atom()", () => {
    it("returns an atom term", () => {
      const result = Type.atom("test");
      const expected = {type: "atom", value: "test"};

      assert.deepStrictEqual(result, expected);
    });

    it("returns the same object for the same name", () => {
      assert.strictEqual(Type.atom("test"), Type.atom("test"));
    });

    it("returns different objects for different names", () => {
      assert.notStrictEqual(Type.atom("test_1"), Type.atom("test_2"));
    });

    it("returns a frozen object", () => {
      assert.isTrue(Object.isFrozen(Type.atom("test")));
    });

    it("tells newAtomHook of an atom that wasn't in the table", () => {
      const names = [];
      Type.newAtomHook = (name) => names.push(name);

      try {
        Type.atom("type_test_new_atom_1");
        Type.atom("type_test_new_atom_1");
        Type.registerAtoms(["type_test_new_atom_1", "type_test_new_atom_2"]);
      } finally {
        Type.newAtomHook = null;
      }

      assert.deepStrictEqual(names, [
        "type_test_new_atom_1",
        "type_test_new_atom_2",
      ]);
    });
  });

  it("atomCount()", () => {
    const name = freshAtomName();
    const count = Type.atomCount();

    Type.atom(name);
    assert.strictEqual(Type.atomCount(), count + 1);

    Type.atom(name);
    assert.strictEqual(Type.atomCount(), count + 1);
  });

  describe("atomText()", () => {
    it("atom", () => {
      assert.equal(Type.atomText(Type.atom("abc")), "abc");
    });

    it("atom with empty text", () => {
      assert.equal(Type.atomText(Type.atom("")), "");
    });

    it("not an atom", () => {
      for (const term of [
        Type.integer(1),
        Type.integer(9007199254740992n),
        Type.float(1.0),
        Type.bitstring("abc"),
        Type.list(),
        Type.tuple([Type.atom("abc")]),
      ]) {
        assert.isNull(Type.atomText(term));
      }
    });
  });

  describe("atomToString()", () => {
    it("plain atom", () => {
      assert.equal(Type.atomToString(Type.atom("abc")), "abc");
    });

    it("alias", () => {
      assert.equal(Type.atomToString(Type.alias("Aaa.Bbb")), "Elixir.Aaa.Bbb");
    });
  });

  describe("bitstring()", () => {
    it("builds bitstring from string value", () => {
      const result = Type.bitstring("abc");

      const expected = {
        type: "bitstring",
        text: "abc",
        bytes: null,
        bitOffset: 0,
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
        bitOffset: 0,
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
        bitOffset: 0,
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
        bitOffset: 0,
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
        bitOffset: 0,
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
        value: 123,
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
        value: 123,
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
        value: 123,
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

    it("returns the shared true atom", () => {
      assert.strictEqual(Type.boolean(true), Type.atom("true"));
    });

    it("returns the shared false atom", () => {
      assert.strictEqual(Type.boolean(false), Type.atom("false"));
    });
  });

  describe("capturedModuleName()", () => {
    it("Elixir module", () => {
      assert.equal(Type.capturedModuleName(Type.alias("Aaa.Bbb")), "Aaa.Bbb");
    });

    it("Erlang module", () => {
      assert.equal(Type.capturedModuleName(Type.atom("lists")), ":lists");
    });

    it("Elixir module whose name starts with a colon after the prefix", () => {
      assert.equal(
        Type.capturedModuleName(Type.atom("Elixir.:foo")),
        ":Elixir.:foo",
      );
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

  it("cloneMap()", () => {
    const original = Type.map([
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
    ]);

    const cloned = Type.cloneMap(original);

    assert.notStrictEqual(cloned, original);
    assert.deepStrictEqual(Type.mapEntries(cloned), Type.mapEntries(original));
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

  describe("compiledFunction()", () => {
    const module = Type.atom("my_module");
    const env = [Type.integer(1), Type.atom("a")];
    const lambda = (x, y, z) => Type.tuple([x, y, z]);

    it("without new uniq", () => {
      const result = Type.compiledFunction(
        module,
        "-my_fun/1-fun-0-",
        1,
        2,
        12345,
        env,
        lambda,
      );

      const expected = {
        type: "anonymous_function",
        arity: 1,
        capturedFunction: null,
        capturedModule: null,
        context: {module: module, vars: {}},
        name: "-my_fun/1-fun-0-",
        asyncLambda: null,
        env: env,
        index: 2,
        lambda: lambda,
        newUniq: null,
        oldIndex: null,
        oldUniq: 12345,
      };

      assert.deepStrictEqual(result, expected);
    });

    it("with new uniq", () => {
      const newUniq = Type.bitstring("0123456789abcdef");

      const result = Type.compiledFunction(
        module,
        "-my_fun/1-fun-0-",
        1,
        2,
        12345,
        env,
        lambda,
        newUniq,
      );

      assert.strictEqual(result.newUniq, newUniq);
    });

    it("with old index", () => {
      const result = Type.compiledFunction(
        module,
        "-my_fun/1-fun-0-",
        1,
        2,
        12345,
        env,
        lambda,
        null,
        9,
      );

      assert.strictEqual(result.oldIndex, 9);
    });

    it("with an async lambda", () => {
      const asyncLambda = async (x, y, z) => Type.tuple([x, y, z]);

      const result = Type.compiledFunction(
        module,
        "-my_fun/1-fun-0-",
        1,
        2,
        12345,
        env,
        lambda,
        null,
        null,
        asyncLambda,
      );

      assert.strictEqual(result.asyncLambda, asyncLambda);
      assert.strictEqual(result.lambda, lambda);
    });
  });

  describe("compiledFunctionOf()", () => {
    const newUniq = Type.bitstring("0123456789abcdef");
    const lambda = (x, y, z) => Type.tuple([x, y, z]);
    const asyncLambda = async (x, y, z) => Type.tuple([x, y, z]);
    const name = "-my_fun/1-fun-0-";
    const env = [Type.integer(1), Type.atom("a")];

    const define = (...newUniqArg) =>
      Interpreter.defineCompiledLambda(
        "compiled_function_of_test",
        name,
        3,
        2,
        12345,
        lambda,
        ...newUniqArg,
      );

    const assertSameFun = (definition, args, arity, compiledFunctionArgs) => {
      const result = Type.compiledFunctionOf(definition, ...args);

      const expected = Type.compiledFunction(
        Type.atom("compiled_function_of_test"),
        name,
        arity,
        2,
        12345,
        ...compiledFunctionArgs,
      );

      assert.deepStrictEqual(result, expected);
    };

    it("without env", () => {
      assertSameFun(define(newUniq), [[]], 3, [[], lambda, newUniq]);
    });

    it("with env", () => {
      assertSameFun(define(newUniq), [env], 1, [env, lambda, newUniq]);
    });

    it("with an async lambda and without env", () => {
      assertSameFun(define(newUniq), [[], asyncLambda], 3, [
        [],
        lambda,
        newUniq,
        null,
        asyncLambda,
      ]);
    });

    it("with an async lambda and env", () => {
      assertSameFun(define(newUniq), [env, asyncLambda], 1, [
        env,
        lambda,
        newUniq,
        null,
        asyncLambda,
      ]);
    });

    it("without new uniq", () => {
      assertSameFun(define(), [env], 1, [env, lambda]);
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
      const [unready1, unready2] = [1, 2].map(() =>
        Type.mapGet(Type.componentMetadataStruct(), Type.atom("unready")),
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

  describe("cons()", () => {
    const head = Type.integer(1);

    it("onto an empty list", () => {
      const result = Type.cons(head, Type.list());
      assert.deepStrictEqual(result, Type.list([head]));
    });

    it("onto a proper list", () => {
      const tail = Type.list([Type.integer(2), Type.integer(3)]);
      const result = Type.cons(head, tail);

      const expected = Type.list([head, Type.integer(2), Type.integer(3)]);

      assert.deepStrictEqual(result, expected);
    });

    it("onto an improper list", () => {
      const tail = Type.improperList([Type.integer(2), Type.integer(3)]);
      const result = Type.cons(head, tail);

      const expected = Type.improperList([
        head,
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("onto a non-list term", () => {
      const result = Type.cons(head, Type.integer(2));
      const expected = Type.improperList([head, Type.integer(2)]);

      assert.deepStrictEqual(result, expected);
    });

    it("doesn't mutate the tail", () => {
      const tail = Type.list([Type.integer(2)]);
      Type.cons(head, tail);

      assert.deepStrictEqual(tail, Type.list([Type.integer(2)]));
    });

    it("onto an empty list gives a proper list of 1 item", () => {
      const result = Type.cons(head, Type.list());

      assert.isTrue(Type.isProperList(result));
      assert.strictEqual(Type.listLength(result), 1);
    });

    it("shares a proper tail", () => {
      const tail = Type.list([Type.integer(2), Type.integer(3)]);
      const result = Type.cons(head, tail);

      assert.strictEqual(Type.listTail(result), tail);
      assert.strictEqual(Type.listDrop(result, 1), tail);
    });

    it("shares an improper tail", () => {
      const tail = Type.improperList([Type.integer(2), Type.integer(3)]);
      const result = Type.cons(head, tail);

      assert.strictEqual(Type.listTail(result), tail);
    });

    it("onto a long improper list", () => {
      const items = Array.from({length: 100_000}, (_, i) => Type.integer(i));
      const tail = Type.improperList(items);
      const result = Type.cons(head, tail);

      assert.strictEqual(Type.listLength(result), 100_001);
      assert.isFalse(Type.isProperList(result));
      assert.isTrue(Type.isImproperList(result));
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
  describe("emptyMapFor()", () => {
    it("returns an empty map that merges references differing only by trailing zero ID words for 32 pairs", () => {
      const map = Type.emptyMapFor(32);
      assert.deepStrictEqual(map, Type.map());

      const mapWithBoth = Type.mapPut(
        Type.mapPut(map, Type.reference("a@host", 1, [5]), Type.integer(1)),
        Type.reference("a@host", 1, [5, 0]),
        Type.integer(2),
      );

      assert.equal(Type.mapSize(mapWithBoth), 1);
    });

    it("returns an empty map that keeps such references apart for 33 pairs", () => {
      const map = Type.emptyMapFor(33);
      assert.equal(Type.mapSize(map), 0);

      const mapWithBoth = Type.mapPut(
        Type.mapPut(map, Type.reference("a@host", 1, [5]), Type.integer(1)),
        Type.reference("a@host", 1, [5, 0]),
        Type.integer(2),
      );

      assert.equal(Type.mapSize(mapWithBoth), 2);
    });
  });

  describe("encodeHashedKey()", () => {
    const refWithWords = (idWords) =>
      Type.reference("my_node@my_host", 1, idWords);

    it("adds the term's hash to the encoded map key", () => {
      const term = Type.tuple([Type.integer(1), Type.atom("b")]);

      assert.equal(
        Type.encodeHashedKey(term),
        `tuple(integer(1),a1:b)#${KeyHash.hash(term)}`,
      );
    });

    it("encodes equal terms built separately as the same key", () => {
      const build = () =>
        Type.map([
          [Type.bitstring("a"), refWithWords([5, 0])],
          [Type.float(1.5), Type.list([Type.integer(1)])],
        ]);

      assert.equal(
        Type.encodeHashedKey(build()),
        Type.encodeHashedKey(build()),
      );
    });

    it("encodes references with different numbers of trailing zero ID words as different keys", () => {
      const ref1 = refWithWords([5]);
      const ref2 = refWithWords([5, 0]);

      assert.notEqual(Type.encodeHashedKey(ref1), Type.encodeHashedKey(ref2));

      assert.notEqual(
        Type.encodeHashedKey(Type.tuple([ref1])),
        Type.encodeHashedKey(Type.tuple([ref2])),
      );
    });
  });

  describe("encodeMapKey()", () => {
    it("encodes boxed captures of the same function as the same map key", () => {
      const context = contextFixture();
      const capture1 = Type.functionCapture("MyModule", "my_fun", 2, context);

      const capture2 = Type.functionCapture("MyModule", "my_fun", 2, context);

      const expected = 'function_capture(["MyModule","my_fun",2])';

      assert.equal(Type.encodeMapKey(capture1), expected);
      assert.equal(Type.encodeMapKey(capture2), expected);
    });

    it("encodes boxed captures that differ in module, function or arity as different map keys", () => {
      const context = contextFixture();

      const encodedKeys = [
        Type.functionCapture("MyModule", "my_fun", 2, context),
        Type.functionCapture("OtherModule", "my_fun", 2, context),
        Type.functionCapture("MyModule", "other_fun", 2, context),
        Type.functionCapture("MyModule", "my_fun", 3, context),
      ].map((capture) => Type.encodeMapKey(capture));

      assert.equal(new Set(encodedKeys).size, 4);
    });

    it("encodes boxed atom value as map key", () => {
      const atom = Type.atom("abc");
      const result = Type.encodeMapKey(atom);

      assert.equal(result, "a3:abc");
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

    it("encodes boxed tuple values holding 0.0 and -0.0 as different map keys", () => {
      const tuple1 = Type.tuple([Type.float(0.0)]);
      const tuple2 = Type.tuple([Type.float(-0.0)]);

      assert.equal(Type.encodeMapKey(tuple1), "tuple(float(0))");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(float(-0))");
    });

    it("encodes boxed integer value as map key", () => {
      const integer = Type.integer(123);
      const result = Type.encodeMapKey(integer);

      assert.equal(result, "integer(123)");
    });

    it("encodes boxed integer value past 2^53 as map key", () => {
      const result = Type.encodeMapKey(Type.integer(9007199254740993n));
      assert.equal(result, "integer(9007199254740993)");
    });

    it("encodes empty boxed list value as map key", () => {
      const result = Type.encodeMapKey(Type.list());

      assert.equal(result, "list()");
    });

    it("encodes non-empty boxed list value as map key", () => {
      const list = Type.list([Type.integer(1), Type.atom("b")]);
      const result = Type.encodeMapKey(list);

      assert.equal(result, "list(integer(1),a1:b)");
    });

    // A string holding a comma must not read as two strings, or the two lists below would share a
    // key and a map holding both would keep one entry.
    it("encodes boxed list values whose strings would join the same way as different map keys", () => {
      const list1 = Type.list([Type.bitstring("yes,sir")]);
      const list2 = Type.list([Type.bitstring("yes"), Type.bitstring("ir")]);

      assert.equal(Type.encodeMapKey(list1), "list(s7:yes,sir)");
      assert.equal(Type.encodeMapKey(list2), "list(s3:yes,s2:ir)");
    });

    it("encodes boxed improper list value as map key", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      const result = Type.encodeMapKey(list);

      assert.equal(result, "improper_list(integer(1),integer(2))");
    });

    // An improper list's items end with its tail, like the proper list holding the same items, so a
    // map holding both would keep one entry if they shared a key.
    it("encodes a proper and an improper list holding the same items as different map keys", () => {
      const items = [Type.integer(1), Type.integer(2), Type.integer(3)];

      assert.notEqual(
        Type.encodeMapKey(Type.list(items)),
        Type.encodeMapKey(Type.improperList(items)),
      );
    });

    it("encodes a long boxed list value as map key", () => {
      const items = Array.from({length: 100_000}, () => Type.integer(1));
      const result = Type.encodeMapKey(Type.list(items));

      assert.isTrue(result.startsWith("list(integer(1),integer(1),"));
      assert.isTrue(result.endsWith(",integer(1))"));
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

      assert.equal(result, "map(a1:a:integer(1),a1:b:integer(2))");
    });

    it("encodes two equal maps built in different orders the same way", () => {
      const keys = Array.from({length: 33}, (_, i) => Type.integer(i));
      const map1 = Type.map(keys.map((key) => [key, key]));
      const map2 = Type.map(keys.toReversed().map((key) => [key, key]));

      assert.equal(Type.encodeMapKey(map1), Type.encodeMapKey(map2));
    });

    // A map sorts its atom keys by their first use, which differs between page loads, while an
    // encoded key can be kept past one.
    describe("atoms first used in another order than their names'", () => {
      // Gives two fresh atoms, the one with the bigger text numbered first or last.
      const buildAtoms = (biggerFirst) => {
        const atoms = [freshAtomName("a"), freshAtomName("b")]
          .map((name) => Type.atom(name))
          .sort((atom1, atom2) =>
            Type.encodeMapKey(atom1) < Type.encodeMapKey(atom2) ? -1 : 1,
          );

        for (const atom of biggerFirst ? atoms.toReversed() : atoms) {
          AtomOrder.number(Type.atomToString(atom));
        }

        return atoms;
      };

      for (const biggerFirst of [false, true]) {
        const label = biggerFirst ? "bigger first" : "smaller first";

        it(`atom keys, ${label}`, () => {
          const [smaller, bigger] = buildAtoms(biggerFirst);

          const map = Type.map([
            [smaller, Type.integer(2)],
            [bigger, Type.integer(1)],
          ]);

          const smallerStr = Type.encodeMapKey(smaller);
          const biggerStr = Type.encodeMapKey(bigger);

          assert.equal(
            Type.encodeMapKey(map),
            `map(${smallerStr}:integer(2),${biggerStr}:integer(1))`,
          );
        });

        it(`atom keys of a map of more than 32 keys, ${label}`, () => {
          const atoms = buildAtoms(biggerFirst);
          const integers = Array.from({length: 33}, (_, i) => Type.integer(i));
          const keys = [...atoms, ...integers];
          const map = Type.map(keys.map((key) => [key, Type.integer(0)]));

          const entryStrs = keys
            .map((key) => Type.encodeMapKey(key))
            .sort()
            .map((keyStr) => `${keyStr}:integer(0)`);

          assert.equal(Type.encodeMapKey(map), `map(${entryStrs.join(",")})`);
        });

        it(`atoms nested in container keys, ${label}`, () => {
          const [smaller, bigger] = buildAtoms(biggerFirst).sort(
            (atom1, atom2) =>
              Type.atomToString(atom1) < Type.atomToString(atom2) ? -1 : 1,
          );

          const map = Type.map([
            [Type.tuple([bigger]), Type.integer(1)],
            [Type.tuple([smaller]), Type.integer(2)],
          ]);

          const smallerStr = Type.encodeMapKey(smaller);
          const biggerStr = Type.encodeMapKey(bigger);

          assert.equal(
            Type.encodeMapKey(map),
            `map(tuple(${smallerStr}):integer(2),tuple(${biggerStr}):integer(1))`,
          );
        });
      }
    });

    it("encodes the entries of a boxed map with container keys after the others", () => {
      const map = Type.map([
        [Type.tuple([Type.integer(2)]), Type.integer(1)],
        [Type.bitstring("z"), Type.integer(2)],
        [Type.list([Type.integer(1)]), Type.integer(3)],
        [Type.atom("a"), Type.tuple([Type.integer(4)])],
        [Type.tuple([Type.integer(1)]), Type.integer(5)],
        [Type.integer(10), Type.integer(6)],
        [Type.integer(9), Type.integer(7)],
      ]);

      assert.equal(
        Type.encodeMapKey(map),
        "map(a1:a:tuple(integer(4)),integer(10):integer(6),integer(9):integer(7),s1:z:integer(2)," +
          "tuple(integer(1)):integer(5),tuple(integer(2)):integer(1),list(integer(1)):integer(3))",
      );
    });

    it("encodes two equal maps nested in maps and built in different orders the same way", () => {
      const keys = Array.from({length: 33}, (_, i) => Type.integer(i));

      const build = (orderedKeys) => {
        const small = Type.map(
          orderedKeys.slice(1, -1).map((key) => [Type.tuple([key]), key]),
        );

        const big = Type.map(orderedKeys.map((key) => [key, small]));

        return Type.map(
          orderedKeys.map((key) => [Type.map([[key, big]]), small]),
        );
      };

      assert.equal(
        Type.encodeMapKey(build(keys)),
        Type.encodeMapKey(build(keys.toReversed())),
      );
    });

    it("encodes boxed map values whose atoms would join the same way as different map keys", () => {
      const map1 = Type.map([
        [Type.atom("a"), Type.atom("b")],
        [Type.atom("c"), Type.atom("d")],
      ]);

      const map2 = Type.map([[Type.atom("a"), Type.atom("b),atom(c):atom(d")]]);

      assert.equal(Type.encodeMapKey(map1), "map(a1:a:a1:b,a1:c:a1:d)");

      assert.equal(Type.encodeMapKey(map2), "map(a1:a:a17:b),atom(c):atom(d)");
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

      assert.equal(result, "pid(11.222.3,15:my_node@my_host)");
    });

    it("encodes boxed pid values that differ in a segment or the node as different map keys", () => {
      const pid = Type.pid("my_node@my_host", [11, 222, 3]);
      const pidOtherSegment = Type.pid("my_node@my_host", [11, 222, 4]);
      const pidOtherNode = Type.pid("other_node@my_host", [11, 222, 3]);

      assert.equal(Type.encodeMapKey(pid), "pid(11.222.3,15:my_node@my_host)");

      assert.equal(
        Type.encodeMapKey(pidOtherSegment),
        "pid(11.222.4,15:my_node@my_host)",
      );

      assert.equal(
        Type.encodeMapKey(pidOtherNode),
        "pid(11.222.3,18:other_node@my_host)",
      );
    });

    it("encodes boxed port value as map key", () => {
      const port = Type.port("my_node@my_host", [11, 3]);
      const result = Type.encodeMapKey(port);

      assert.equal(result, "port(11.3,15:my_node@my_host)");
    });

    it("encodes a boxed pid and a boxed port with the same fields as different map keys", () => {
      const pid = Type.pid("my_node@my_host", [11, 3]);
      const port = Type.port("my_node@my_host", [11, 3]);

      assert.equal(Type.encodeMapKey(pid), "pid(11.3,15:my_node@my_host)");
      assert.equal(Type.encodeMapKey(port), "port(11.3,15:my_node@my_host)");
    });

    // A node name holding a comma or a parenthesis must not run into the next item of a tuple key.
    it("encodes boxed tuple values whose pid node names would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.pid("x", [1, 2, 3]), Type.integer(3)]);
      const tuple2 = Type.tuple([Type.pid("x),integer(3", [1, 2, 3])]);

      assert.notEqual(Type.encodeMapKey(tuple1), Type.encodeMapKey(tuple2));
    });

    it("encodes boxed tuple values whose port node names would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.port("x", [1, 2]), Type.integer(3)]);
      const tuple2 = Type.tuple([Type.port("x),integer(3", [1, 2])]);

      assert.notEqual(Type.encodeMapKey(tuple1), Type.encodeMapKey(tuple2));
    });

    it("reference type", () => {
      resetNodeTable();

      const node = ERTS.nodeTable.CLIENT_NODE;
      const creation = ERTS.nodeTable.clientCreation;
      const ref = Type.reference(node, creation, [3, 2, 1]);
      const result = Type.encodeMapKey(ref);

      assert.equal(result, "r0.1.2.3");
    });

    it("encodes references that differ only by trailing zero ID words as the same map key", () => {
      const encode = (idWords) =>
        Type.encodeMapKey(Type.reference("my_node@my_host", 1, idWords));

      assert.equal(encode([5, 0]), encode([5]));
      assert.equal(encode([5, 0, 0, 0, 0]), encode([5]));
      assert.equal(encode([0, 0]), encode([0]));
      assert.notEqual(encode([0, 5]), encode([5]));
    });

    it("encodes empty boxed tuple value as map key", () => {
      const result = Type.encodeMapKey(Type.tuple([]));

      assert.equal(result, "tuple()");
    });

    it("encodes non-empty boxed tuple value as map key", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("b")]);
      const result = Type.encodeMapKey(tuple);

      assert.equal(result, "tuple(integer(1),a1:b)");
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

      assert.equal(Type.encodeMapKey(tuple1), "tuple(a4:room,s4:a,sb,s1:c)");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(a4:room,s1:a,s1:b,s1:c)");
    });

    // An atom name holding a comma or a parenthesis must not run into the next item, or {:a, :b}
    // and {:"a),atom(b"} would share a key and a map holding both would keep one entry.
    it("encodes boxed tuple values whose atom names would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const tuple2 = Type.tuple([Type.atom("a),atom(b")]);

      assert.notEqual(Type.encodeMapKey(tuple1), Type.encodeMapKey(tuple2));
    });

    it("encodes a boxed tuple and a boxed list with the same items as different map keys", () => {
      const items = [Type.integer(1), Type.atom("b")];

      assert.notEqual(
        Type.encodeMapKey(Type.tuple(items)),
        Type.encodeMapKey(Type.list(items)),
      );
    });

    it("encodes boxed tuple values whose atom and integer would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([Type.atom("x"), Type.integer(1)]);
      const tuple2 = Type.tuple([Type.atom("x),integer(1")]);

      assert.equal(Type.encodeMapKey(tuple1), "tuple(a1:x,integer(1))");
      assert.equal(Type.encodeMapKey(tuple2), "tuple(a12:x),integer(1)");
    });

    it("encodes boxed tuple values whose pids would join the same way as different map keys", () => {
      const tuple1 = Type.tuple([
        Type.pid("a@b", [1, 2, 3]),
        Type.pid("c@d", [4, 5, 6]),
      ]);

      const tuple2 = Type.tuple([Type.pid("a@b),pid(4.5.6,c@d", [1, 2, 3])]);

      assert.notEqual(Type.encodeMapKey(tuple1), Type.encodeMapKey(tuple2));
    });

    it("encodes boxed list values whose atom names would join the same way as different map keys", () => {
      const list1 = Type.list([Type.atom("a"), Type.atom("b")]);
      const list2 = Type.list([Type.atom("a),atom(b")]);

      assert.notEqual(Type.encodeMapKey(list1), Type.encodeMapKey(list2));
    });

    it("encodes boxed 0.0 and -0.0 values as different map keys", () => {
      assert.equal(Type.encodeMapKey(Type.float(0.0)), "float(0)");
      assert.equal(Type.encodeMapKey(Type.float(-0.0)), "float(-0)");
    });

    describe("deeply nested terms", () => {
      const affixes = {
        compiledFun: ['compiled_function(["my_module",0,123,1,null],', ")"],
        improperList: ["improper_list(", ",integer(1))"],
        list: ["list(", ")"],
        mapKey: ["map(", ":integer(1))"],
        mapValue: ["map(a1:a:", ")"],
        nativeRecord: [
          'native_record(["nr","point",true,["x","y"]],',
          ",integer(1))",
        ],
        tuple: ["tuple(", ")"],
      };

      const expectedKey = (shape, depth) => {
        const levels = shape === "mix" ? Object.keys(affixes) : [shape];
        const prefixes = [];
        const suffixes = [];

        for (let i = 0; i < depth; ++i) {
          const [prefix, suffix] = affixes[levels[i % levels.length]];
          prefixes.push(prefix);
          suffixes.push(suffix);
        }

        return (
          prefixes.toReversed().join("") + "integer(1)" + suffixes.join("")
        );
      };

      // The strings are too long for a useful diff, so assert.equal would only slow a failure down.
      const assertKey = (shape, depth) => {
        const result = Type.encodeMapKey(deepTermFixture(shape, {depth}));
        assert.isTrue(result === expectedKey(shape, depth));
      };

      for (const shape of DEEP_TERM_SHAPES) {
        it(shape, () => {
          assertKey(shape, DEEP_NESTING);
        });

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [99, 100, 101, 102, 200, 201]) {
            assertKey(shape, depth);
          }
        });
      }

      it("empty containers at the 100th level", () => {
        for (const [leaf, key] of [
          [Type.list(), "list()"],
          [Type.tuple([]), "tuple()"],
          [Type.map(), "map()"],
        ]) {
          const term = deepTermFixture("tuple", {depth: 100, leaf});

          assert.equal(
            Type.encodeMapKey(term),
            "tuple(".repeat(100) + key + ")".repeat(100),
          );
        }
      });
    });

    describe("native record", () => {
      it("encodes the definition and the values", () => {
        assert.equal(
          Type.encodeMapKey(nativeRecordFixture()),
          'native_record(["nr","point",true,["x","y"]],integer(1),integer(2))',
        );
      });

      it("encodes equal records built from separate definitions the same way", () => {
        assert.equal(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(nativeRecordFixture()),
        );
      });

      it("encodes records with a different module differently", () => {
        assert.notEqual(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(nativeRecordFixture(undefined, {module: "other"})),
        );
      });

      it("encodes records with a different name differently", () => {
        assert.notEqual(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(nativeRecordFixture(undefined, {name: "other"})),
        );
      });

      it("encodes records with a different export differently", () => {
        assert.notEqual(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(
            nativeRecordFixture(undefined, {isExported: false}),
          ),
        );
      });

      it("encodes records with a different field order differently", () => {
        assert.notEqual(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(
            nativeRecordFixture(undefined, {fieldNames: ["y", "x"]}),
          ),
        );
      });

      it("encodes records with different values differently", () => {
        assert.notEqual(
          Type.encodeMapKey(nativeRecordFixture()),
          Type.encodeMapKey(
            nativeRecordFixture([Type.integer(1), Type.integer(3)]),
          ),
        );
      });

      it("encodes atoms that would join the same way as different map keys", () => {
        const record1 = nativeRecordFixture([Type.integer(1)], {
          module: 'a","b',
          name: "c",
          fieldNames: ["x"],
        });

        const record2 = nativeRecordFixture([Type.integer(1)], {
          module: "a",
          name: 'b","c',
          fieldNames: ["x"],
        });

        assert.notEqual(Type.encodeMapKey(record1), Type.encodeMapKey(record2));
      });
    });

    describe("functions", () => {
      const buildCompiledFun = ({
        module = "my_module",
        index = 0,
        oldUniq = 12345,
        arity = 1,
        env = [Type.integer(1)],
        newUniq = null,
      } = {}) =>
        Type.compiledFunction(
          Type.atom(module),
          "-my_fun/0-fun-0-",
          arity,
          index,
          oldUniq,
          env,
          () => null,
          newUniq,
        );

      const buildCapture = (module, fun) =>
        Type.functionCapture(module, fun, 2, {
          module: Type.alias("MyModule"),
        });

      it("encodes a compiled fun by its module, index, oldUniq, arity, newUniq and env", () => {
        assert.equal(
          Type.encodeMapKey(buildCompiledFun()),
          'compiled_function(["my_module",0,12345,1,null],integer(1))',
        );
      });

      it("encodes a compiled fun's newUniq by its bitstring key", () => {
        const newUniq = Type.bitstring("map_key_test_nu1");

        assert.equal(
          Type.encodeMapKey(buildCompiledFun({newUniq})),
          `compiled_function(["my_module",0,12345,1,"${Bitstring.encodeMapKey(newUniq)}"],integer(1))`,
        );
      });

      it("encodes compiled funs with a different newUniq differently", () => {
        assert.notEqual(
          Type.encodeMapKey(
            buildCompiledFun({newUniq: Type.bitstring("map_key_test_nu1")}),
          ),
          Type.encodeMapKey(
            buildCompiledFun({newUniq: Type.bitstring("map_key_test_nu2")}),
          ),
        );
      });

      it("encodes compiled funs made separately from the same definition the same way", () => {
        assert.equal(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun()),
        );
      });

      it("encodes compiled funs with a different env differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun({env: [Type.float(1.0)]})),
        );
      });

      it("encodes compiled funs with a different module differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun({module: "other_module"})),
        );
      });

      it("encodes compiled funs with a different index differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun({index: 1})),
        );
      });

      it("encodes compiled funs with a different oldUniq differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun({oldUniq: 54321})),
        );
      });

      it("encodes compiled funs with a different arity differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun()),
          Type.encodeMapKey(buildCompiledFun({arity: 2})),
        );
      });

      it("encodes compiled funs whose module and index would join the same way differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCompiledFun({module: "a,1", index: 2})),
          Type.encodeMapKey(buildCompiledFun({module: "a", index: 1})),
        );
      });

      it("encodes a capture by its module, function and arity", () => {
        assert.equal(
          Type.encodeMapKey(buildCapture("MyModule", "my_fun")),
          'function_capture(["MyModule","my_fun",2])',
        );
      });

      it("encodes two captures of one function the same way", () => {
        assert.equal(
          Type.encodeMapKey(buildCapture("MyModule", "my_fun")),
          Type.encodeMapKey(buildCapture("MyModule", "my_fun")),
        );
      });

      it("encodes captures whose module and function would join the same way differently", () => {
        assert.notEqual(
          Type.encodeMapKey(buildCapture('a","b', "c")),
          Type.encodeMapKey(buildCapture("a", 'b","c')),
        );
      });
    });
  });

  it("errorStruct()", () => {
    const result = Type.errorStruct("Aaa.Bbb", "abc");

    const expected = Type.map([
      [Type.atom("message"), Type.bitstring("abc")],
      [Type.atom("__struct__"), Type.alias("Aaa.Bbb")],
      [Type.atom("__exception__"), Type.boolean(true)],
    ]);

    assert.deepStrictEqual(result, expected);
  });

  it("existingAtom()", () => {
    const name = freshAtomName();

    assert.isNull(Type.existingAtom(name));
    assert.isNull(Type.existingAtom(name));

    const atom = Type.atom(name);

    assert.strictEqual(Type.existingAtom(name), atom);
  });

  describe("flattenedListToArray()", () => {
    const [one, two, three, four] = [1, 2, 3, 4].map((value) =>
      Type.integer(value),
    );

    it("empty list", () => {
      assert.deepStrictEqual(Type.flattenedListToArray(Type.list()), []);
    });

    it("flat list", () => {
      const list = Type.list([one, two, three]);

      assert.deepStrictEqual(Type.flattenedListToArray(list), [
        one,
        two,
        three,
      ]);
    });

    it("nested lists", () => {
      const list = Type.list([one, Type.list([two, Type.list([three])]), four]);

      assert.deepStrictEqual(Type.flattenedListToArray(list), [
        one,
        two,
        three,
        four,
      ]);
    });

    it("empty nested lists", () => {
      const list = Type.list([
        Type.list(),
        one,
        Type.list([Type.list(), Type.list()]),
      ]);

      assert.deepStrictEqual(Type.flattenedListToArray(list), [one]);
    });

    it("improper list", () => {
      assert.isNull(Type.flattenedListToArray(Type.improperList([one, two])));
    });

    it("improper nested list", () => {
      const list = Type.list([one, Type.improperList([two, three]), four]);

      assert.isNull(Type.flattenedListToArray(list));
    });

    it("list nested deeper than the JS stack", () => {
      const list = deepTermFixture("list");

      assert.deepStrictEqual(Type.flattenedListToArray(list), [one]);
    });
  });

  describe("float()", () => {
    it("returns a float term", () => {
      const result = Type.float(1.23);

      assert.isTrue(Type.isFloat(result));
      assert.equal(Type.typeOf(result), "float");
    });

    it("keeps the number", () => {
      assert.equal(Type.floatToNumber(Type.float(1.23)), 1.23);
    });

    it("keeps the sign of negative zero", () => {
      assert.isTrue(Object.is(Type.floatToNumber(Type.float(-0)), -0));
    });

    it("a float with an integer value is not an integer", () => {
      const result = Type.float(1);

      assert.isFalse(Type.isInteger(result));
      assert.notStrictEqual(result, 1);
    });
  });

  describe("floatToNumber()", () => {
    it("positive float", () => {
      assert.equal(Type.floatToNumber(Type.float(1.5)), 1.5);
    });

    it("negative float", () => {
      assert.equal(Type.floatToNumber(Type.float(-2.25)), -2.25);
    });

    it("negative zero", () => {
      assert.isTrue(Object.is(Type.floatToNumber(Type.float(-0.0)), -0));
    });
  });

  it("functionCapture()", () => {
    const capturedModule = "MyModule";
    const capturedFunction = "my_fun";
    const arity = 2;

    const context = contextFixture({
      module: "Aaa.Bbb",
      vars: {a: Type.integer(1), b: Type.integer(2)},
    });

    const result = Type.functionCapture(
      capturedModule,
      capturedFunction,
      arity,
      context,
    );

    const expected = {
      type: "anonymous_function",
      arity: arity,
      capturedFunction: capturedFunction,
      capturedModule: capturedModule,
      context: contextFixture({module: "Aaa.Bbb", vars: {}}),
      name: null,
      env: null,
      index: null,
      lambda: null,
      newUniq: null,
      oldIndex: null,
      oldUniq: null,
    };

    assert.deepStrictEqual(result, expected);
  });

  describe("ignoringNewAtoms()", () => {
    let hook;

    beforeEach(() => {
      hook = sinon.spy();
      Type.newAtomHook = hook;
    });

    afterEach(() => {
      Type.newAtomHook = null;
    });

    it("returns the function's result, and calls the hook only for what comes after", () => {
      const result = Type.ignoringNewAtoms(() =>
        Type.ignoringNewAtoms(() => Type.atom("type_test_ignored_atom_1")),
      );

      assert.strictEqual(result, Type.atom("type_test_ignored_atom_1"));
      sinon.assert.notCalled(hook);

      Type.atom("type_test_ignored_atom_2");
      sinon.assert.calledOnceWithExactly(hook, "type_test_ignored_atom_2");
    });

    it("puts the hook back and tells it of the atoms when the function raises", () => {
      assert.throws(
        () =>
          Type.ignoringNewAtoms(() => {
            Type.ignoringNewAtoms(() => Type.atom("type_test_ignored_atom_3"));
            Type.atom("type_test_ignored_atom_4");
            throw new Error("my_error");
          }),
        "my_error",
      );

      assert.strictEqual(Type.newAtomHook, hook);
      sinon.assert.calledOnceWithExactly(hook, "type_test_ignored_atom_4");
    });

    it("calls the function when there's no hook", () => {
      Type.newAtomHook = null;

      const result = Type.ignoringNewAtoms(() => Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(1));
      assert.isNull(Type.newAtomHook);
    });
  });

  describe("improperList()", () => {
    it("empty list", () => {
      assert.throw(
        () => Type.improperList([]),
        HologramInterpreterError,
        "improper list must have at least 2 items, received 0",
      );
    });

    it("1 item list", () => {
      assert.throw(
        () => Type.improperList([Type.integer(1)]),
        HologramInterpreterError,
        "improper list must have at least 2 items, received 1",
      );
    });

    it("2 items list", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.improperList(data);

      assert.isTrue(Type.isImproperList(result));
      assert.strictEqual(Type.listLength(result), 2);
      assert.strictEqual(Type.listHead(result), data[0]);
      assert.strictEqual(Type.listTail(result), data[1]);
    });

    it("3 items list", () => {
      const data = [Type.integer(1), Type.integer(2), Type.integer(3)];
      const result = Type.improperList(data);

      assert.isTrue(Type.isImproperList(result));
      assert.strictEqual(Type.listLength(result), 3);
      assert.deepStrictEqual(Type.listToArray(result), data);
    });

    // [1 | [2]] is [1, 2] on the BEAM.
    it("a proper list as the last item gives a proper list", () => {
      const result = Type.improperList([
        Type.integer(1),
        Type.list([Type.integer(2)]),
      ]);

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      assert.isTrue(Type.isProperList(result));
    });

    // [1 | [2 | 3]] is [1, 2 | 3] on the BEAM.
    it("an improper list as the last item gives a longer improper list", () => {
      const result = Type.improperList([
        Type.integer(1),
        Type.improperList([Type.integer(2), Type.integer(3)]),
      ]);

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
      assert.strictEqual(Type.listLength(result), 3);
    });
  });

  describe("integer()", () => {
    it("safe number stays a number", () => {
      assert.strictEqual(Type.integer(1), 1);
    });

    it("max safe number", () => {
      assert.strictEqual(Type.integer(2 ** 53 - 1), 2 ** 53 - 1);
    });

    it("min safe number", () => {
      assert.strictEqual(Type.integer(-(2 ** 53 - 1)), -(2 ** 53 - 1));
    });

    it("number past 2^53 becomes a BigInt", () => {
      assert.strictEqual(Type.integer(2 ** 53), 2n ** 53n);
    });

    it("negative zero becomes zero", () => {
      assert.isTrue(Object.is(Type.integer(-0), 0));
    });

    it("non-integer number throws RangeError", () => {
      assert.throws(() => Type.integer(1.5), RangeError);
    });

    it("BigInt inside the safe range becomes a number", () => {
      assert.strictEqual(Type.integer(1n), 1);
    });

    it("max safe BigInt becomes a number", () => {
      assert.strictEqual(Type.integer(2n ** 53n - 1n), 2 ** 53 - 1);
    });

    it("min safe BigInt becomes a number", () => {
      assert.strictEqual(Type.integer(-(2n ** 53n - 1n)), -(2 ** 53 - 1));
    });

    it("BigInt past 2^53 stays a BigInt", () => {
      assert.strictEqual(Type.integer(2n ** 53n), 2n ** 53n);
    });

    it("negative BigInt past -2^53 stays a BigInt", () => {
      assert.strictEqual(Type.integer(-(2n ** 53n)), -(2n ** 53n));
    });

    it("numeric string", () => {
      assert.strictEqual(Type.integer("123"), 123);
    });

    it("numeric string past 2^53", () => {
      assert.strictEqual(Type.integer("9007199254740993"), 9007199254740993n);
    });

    it("equal integers are ===", () => {
      assert.strictEqual(Type.integer(2n ** 60n), Type.integer(2n ** 60n));
      assert.strictEqual(Type.integer(5n), Type.integer(5));
    });
  });

  describe("integerAbs()", () => {
    it("positive number", () => {
      assert.strictEqual(Type.integerAbs(5), 5);
    });

    it("negative number", () => {
      assert.strictEqual(Type.integerAbs(-5), 5);
    });

    it("zero", () => {
      assert.isTrue(Object.is(Type.integerAbs(0), 0));
    });

    it("min safe number", () => {
      assert.strictEqual(Type.integerAbs(-(2 ** 53 - 1)), 2 ** 53 - 1);
    });

    it("positive BigInt", () => {
      assert.strictEqual(Type.integerAbs(2n ** 60n), 2n ** 60n);
    });

    it("negative BigInt", () => {
      assert.strictEqual(Type.integerAbs(-(2n ** 60n)), 2n ** 60n);
    });

    it("-2^53", () => {
      assert.strictEqual(Type.integerAbs(-(2n ** 53n)), 2n ** 53n);
    });
  });

  describe("integerAdd()", () => {
    it("numbers", () => {
      assert.strictEqual(Type.integerAdd(1, 2), 3);
    });

    it("negative numbers", () => {
      assert.strictEqual(Type.integerAdd(-1, -2), -3);
    });

    it("never returns negative zero", () => {
      assert.isTrue(Object.is(Type.integerAdd(-5, 5), 0));
    });

    it("max safe number", () => {
      assert.strictEqual(Type.integerAdd(2 ** 53 - 2, 1), 2 ** 53 - 1);
    });

    it("crosses 2^53 up", () => {
      assert.strictEqual(Type.integerAdd(2 ** 53 - 1, 1), 2n ** 53n);
    });

    it("crosses -2^53 down", () => {
      assert.strictEqual(Type.integerAdd(-(2 ** 53 - 1), -1), -(2n ** 53n));
    });

    it("two max safe numbers", () => {
      assert.strictEqual(
        Type.integerAdd(2 ** 53 - 1, 2 ** 53 - 1),
        2n ** 54n - 2n,
      );
    });

    it("number and BigInt", () => {
      assert.strictEqual(Type.integerAdd(1, 2n ** 60n), 2n ** 60n + 1n);
    });

    it("BigInt and number", () => {
      assert.strictEqual(Type.integerAdd(2n ** 60n, 1), 2n ** 60n + 1n);
    });

    it("BigInts landing in the safe range", () => {
      assert.strictEqual(Type.integerAdd(2n ** 60n, -(2n ** 60n) + 5n), 5);
    });

    it("BigInt and number landing in the safe range", () => {
      assert.strictEqual(Type.integerAdd(2n ** 53n, -1), 2 ** 53 - 1);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest integer below the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerAdd(max - 1n, 1) === max);
      assert.isTrue(Type.integerAdd(-max + 1n, -1) === -max);
    });

    it("sum at the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerAdd(max, 1) === null);
      assert.isTrue(Type.integerAdd(1, max) === null);
      assert.isTrue(Type.integerAdd(-max, -1) === null);
    });

    it("BigInts with a sum past the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerAdd(max, max) === null);
      assert.isTrue(Type.integerAdd(-max, -max) === null);
    });
  });

  describe("integerBand()", () => {
    it("32-bit numbers", () => {
      assert.strictEqual(Type.integerBand(5, 3), 1);
    });

    it("negative 32-bit numbers", () => {
      assert.strictEqual(Type.integerBand(-5, 15), 11);
    });

    it("numbers past 32 bits", () => {
      assert.strictEqual(
        Type.integerBand(2 ** 40 + 5, 2 ** 40 + 3),
        2 ** 40 + 1,
      );
    });

    it("negative numbers past 32 bits", () => {
      assert.strictEqual(Type.integerBand(-(2 ** 40), 2 ** 41 + 7), 2 ** 41);
    });

    it("max safe number and min safe number", () => {
      assert.strictEqual(
        Type.integerBand(2 ** 53 - 1, -(2 ** 53 - 1)),
        Number((2n ** 53n - 1n) & -(2n ** 53n - 1n)),
      );
    });

    it("BigInts landing in the safe range", () => {
      assert.strictEqual(Type.integerBand(2n ** 60n + 5n, 2n ** 61n + 3n), 1);
    });

    it("BigInts staying past 2^53", () => {
      assert.strictEqual(
        Type.integerBand(2n ** 60n + 5n, 2n ** 60n + 3n),
        2n ** 60n + 1n,
      );
    });

    it("negative number and BigInt", () => {
      assert.strictEqual(Type.integerBand(-1, 2n ** 60n), 2n ** 60n);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest integer below the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBand(max, -1) === max);
      assert.isTrue(Type.integerBand(-max, -1) === -max);
    });

    it("negative BigInts with a result at the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBand(-max, -(2n ** 4_194_239n)) === null);
      assert.isTrue(Type.integerBand(-max, -max + 1n) === null);
    });

    it("negative number and BigInt with a result at the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBand(-2, -max) === null);
    });
  });

  describe("integerBnot()", () => {
    it("32-bit number", () => {
      assert.strictEqual(Type.integerBnot(5), -6);
    });

    it("minus one", () => {
      assert.isTrue(Object.is(Type.integerBnot(-1), 0));
    });

    it("number past 32 bits", () => {
      assert.strictEqual(Type.integerBnot(2 ** 40), -(2 ** 40) - 1);
    });

    it("max safe number", () => {
      assert.strictEqual(Type.integerBnot(2 ** 53 - 1), -(2n ** 53n));
    });

    it("min safe number", () => {
      assert.strictEqual(Type.integerBnot(-(2 ** 53 - 1)), 2 ** 53 - 2);
    });

    it("BigInt landing in the safe range", () => {
      assert.strictEqual(Type.integerBnot(-(2n ** 53n)), 2 ** 53 - 1);
    });

    it("BigInt staying past 2^53", () => {
      assert.strictEqual(Type.integerBnot(2n ** 60n), -(2n ** 60n) - 1n);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest integer below the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBnot(max - 1n) === -max);
      assert.isTrue(Type.integerBnot(-max) === max - 1n);
    });

    it("result at the integer size limit", () => {
      assert.isTrue(Type.integerBnot(2n ** 4_194_240n - 1n) === null);
    });
  });

  describe("integerBor()", () => {
    it("32-bit numbers", () => {
      assert.strictEqual(Type.integerBor(5, 3), 7);
    });

    it("negative 32-bit numbers", () => {
      assert.strictEqual(Type.integerBor(-16, 5), -11);
    });

    it("numbers past 32 bits", () => {
      assert.strictEqual(
        Type.integerBor(2 ** 40, 2 ** 41 + 1),
        3 * 2 ** 40 + 1,
      );
    });

    it("negative numbers past 32 bits", () => {
      assert.strictEqual(Type.integerBor(-(2 ** 40), 1), -(2 ** 40) + 1);
    });

    it("numbers crossing 2^53", () => {
      assert.strictEqual(Type.integerBor(2 ** 52, 2 ** 52 - 1), 2 ** 53 - 1);
    });

    it("number and BigInt", () => {
      assert.strictEqual(Type.integerBor(1, 2n ** 60n), 2n ** 60n + 1n);
    });

    it("BigInt and negative number landing in the safe range", () => {
      assert.strictEqual(Type.integerBor(2n ** 60n, -1), -1);
    });
  });

  describe("integerBsl()", () => {
    it("shift of 0", () => {
      assert.strictEqual(Type.integerBsl(5, 0), 5);
    });

    it("shift of 1", () => {
      assert.strictEqual(Type.integerBsl(5, 1), 10);
    });

    it("shift of 31", () => {
      assert.strictEqual(Type.integerBsl(1, 31), 2 ** 31);
    });

    it("shift of 32", () => {
      assert.strictEqual(Type.integerBsl(1, 32), 2 ** 32);
    });

    it("shift of 52", () => {
      assert.strictEqual(Type.integerBsl(1, 52), 2 ** 52);
    });

    it("shift of 53", () => {
      assert.strictEqual(Type.integerBsl(1, 53), 2n ** 53n);
    });

    it("shift of 54", () => {
      assert.strictEqual(Type.integerBsl(1, 54), 2n ** 54n);
    });

    it("shift of 64", () => {
      assert.strictEqual(Type.integerBsl(-1, 64), -(2n ** 64n));
    });

    it("negative number", () => {
      assert.strictEqual(Type.integerBsl(-3, 40), -3 * 2 ** 40);
    });

    it("crosses 2^53 up", () => {
      assert.strictEqual(Type.integerBsl(2 ** 52 + 1, 1), 2n ** 53n + 2n);
    });

    it("crosses -2^53 down", () => {
      assert.strictEqual(Type.integerBsl(-(2 ** 52), 1), -(2n ** 53n));
    });

    it("zero", () => {
      assert.isTrue(Object.is(Type.integerBsl(0, 10), 0));
    });

    it("negative shift", () => {
      assert.strictEqual(Type.integerBsl(16, -2), 4);
    });

    it("negative shift of a negative number", () => {
      assert.strictEqual(Type.integerBsl(-5, -1), -3);
    });

    it("negative shift of 100", () => {
      assert.strictEqual(Type.integerBsl(-1, -100), -1);
    });

    it("BigInt", () => {
      assert.strictEqual(Type.integerBsl(2n ** 60n, 2), 2n ** 62n);
    });

    it("BigInt with negative shift landing in the safe range", () => {
      assert.strictEqual(Type.integerBsl(2n ** 60n, -10), 2 ** 50);
    });

    it("BigInt shift", () => {
      assert.strictEqual(Type.integerBsl(5, -(2n ** 60n)), 0);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest power of 2 below the integer size limit", () => {
      const result = Type.integerBsl(1, 4_194_239);

      assert.isTrue(result > 0n);
      assert.equal(result.toString(2).length, 4_194_240);
    });

    it("1 shifted to the integer size limit", () => {
      assert.isTrue(Type.integerBsl(1, 4_194_240) === null);
    });

    it("-1 shifted to just below the integer size limit", () => {
      assert.isTrue(Type.integerBsl(-1, 4_194_239) === -(2n ** 4_194_239n));
    });

    it("-1 shifted to the integer size limit", () => {
      assert.isTrue(Type.integerBsl(-1, 4_194_240) === null);
    });

    it("positive number with a huge BigInt shift", () => {
      assert.isTrue(Type.integerBsl(1, 2n ** 64n) === null);
    });

    it("negative number with a huge BigInt shift", () => {
      assert.isTrue(Type.integerBsl(-1, 2n ** 64n) === null);
    });

    it("zero with a huge BigInt shift", () => {
      assert.strictEqual(Type.integerBsl(0, 2n ** 64n), 0);
    });

    it("negative number with a huge negative BigInt shift", () => {
      assert.strictEqual(Type.integerBsl(-1, -(2n ** 64n)), -1);
    });

    it("BigInt near the integer size limit", () => {
      const integer = Type.integerBsl(1, 4_194_239);

      assert.isTrue(Type.integerBsl(integer, 0) === integer);
      assert.isTrue(Type.integerBsl(integer, 1) === null);
      assert.isTrue(Type.integerBsl(2n ** 4_194_238n, 1) === integer);
    });

    it("BigInt of many bits shifted to the integer size limit", () => {
      const shift = 4_194_176;
      const result = Type.integerBsl(2n ** 64n - 1n, shift);

      assert.isTrue(result === (2n ** 64n - 1n) << BigInt(shift));
      assert.isTrue(Type.integerBsl(2n ** 64n, shift) === null);
      assert.isTrue(Type.integerBsl(-(2n ** 64n), shift) === null);
    });
  });

  describe("integerBsr()", () => {
    it("shift of 0", () => {
      assert.strictEqual(Type.integerBsr(5, 0), 5);
    });

    it("shift of 1", () => {
      assert.strictEqual(Type.integerBsr(5, 1), 2);
    });

    it("shift of 31", () => {
      assert.strictEqual(Type.integerBsr(2 ** 40, 31), 2 ** 9);
    });

    it("shift of 32", () => {
      assert.strictEqual(Type.integerBsr(2 ** 40, 32), 2 ** 8);
    });

    it("shift of 52", () => {
      assert.strictEqual(Type.integerBsr(2 ** 53 - 1, 52), 1);
    });

    it("shift of 53", () => {
      assert.strictEqual(Type.integerBsr(2 ** 53 - 1, 53), 0);
    });

    it("shift of 54", () => {
      assert.strictEqual(Type.integerBsr(-(2 ** 53 - 1), 54), -1);
    });

    it("shift of 64", () => {
      assert.strictEqual(Type.integerBsr(2 ** 53 - 1, 64), 0);
    });

    it("negative number rounds toward negative infinity", () => {
      assert.strictEqual(Type.integerBsr(-5, 1), -3);
    });

    it("negative number past 32 bits", () => {
      assert.strictEqual(Type.integerBsr(-(2 ** 40) - 1, 8), -(2 ** 32) - 1);
    });

    it("small negative number shifted out", () => {
      assert.strictEqual(Type.integerBsr(-1, 10), -1);
    });

    it("small positive number shifted out", () => {
      assert.isTrue(Object.is(Type.integerBsr(1, 10), 0));
    });

    it("negative number by 100", () => {
      assert.strictEqual(Type.integerBsr(-1, 100), -1);
    });

    it("positive number by 100", () => {
      assert.strictEqual(Type.integerBsr(5, 100), 0);
    });

    it("negative shift", () => {
      assert.strictEqual(Type.integerBsr(5, -2), 20);
    });

    it("negative shift crossing 2^53", () => {
      assert.strictEqual(Type.integerBsr(1, -53), 2n ** 53n);
    });

    it("BigInt crossing 2^53 down", () => {
      assert.strictEqual(Type.integerBsr(2n ** 53n, 1), 2 ** 52);
    });

    it("negative BigInt crossing -2^53 up", () => {
      assert.strictEqual(
        Type.integerBsr(-(2n ** 60n) - 1n, 10),
        -(2 ** 50) - 1,
      );
    });

    it("BigInt staying past 2^53", () => {
      assert.strictEqual(Type.integerBsr(2n ** 64n, 1), 2n ** 63n);
    });

    it("BigInt shift", () => {
      assert.strictEqual(Type.integerBsr(-5, 2n ** 60n), -1);
    });

    it("matches BigInt shifts across the safe range", () => {
      const integers = [
        0,
        1,
        -1,
        5,
        -5,
        2 ** 31 - 1,
        -(2 ** 31),
        2 ** 32 + 7,
        -(2 ** 40) - 3,
        2 ** 53 - 1,
        -(2 ** 53 - 1),
      ];

      const shifts = [0, 1, 31, 32, 52, 53, 54, 64];

      for (const integer of integers) {
        for (const shift of shifts) {
          assert.strictEqual(
            Type.integerBsr(integer, shift),
            Type.integer(BigInt(integer) >> BigInt(shift)),
            `${integer} bsr ${shift}`,
          );

          assert.strictEqual(
            Type.integerBsl(integer, shift),
            Type.integer(BigInt(integer) << BigInt(shift)),
            `${integer} bsl ${shift}`,
          );
        }
      }
    });

    it("positive number with a huge negative BigInt shift", () => {
      assert.isTrue(Type.integerBsr(1, -(2n ** 64n)) === null);
    });

    it("negative shift to the integer size limit", () => {
      assert.isTrue(Type.integerBsr(1, -4_194_240) === null);
    });

    it("zero with a huge negative BigInt shift", () => {
      assert.strictEqual(Type.integerBsr(0, -(2n ** 64n)), 0);
    });

    it("negative number with a huge BigInt shift", () => {
      assert.strictEqual(Type.integerBsr(-1, 2n ** 64n), -1);
    });
  });

  describe("integerBxor()", () => {
    it("32-bit numbers", () => {
      assert.strictEqual(Type.integerBxor(5, 3), 6);
    });

    it("equal numbers", () => {
      assert.isTrue(Object.is(Type.integerBxor(-7, -7), 0));
    });

    it("numbers past 32 bits", () => {
      assert.strictEqual(Type.integerBxor(2 ** 40 + 5, 3), 2 ** 40 + 6);
    });

    it("negative numbers past 32 bits", () => {
      assert.strictEqual(Type.integerBxor(-(2 ** 40), -1), 2 ** 40 - 1);
    });

    it("numbers crossing -2^53 down", () => {
      assert.strictEqual(Type.integerBxor(2 ** 53 - 1, -1), -(2n ** 53n));
    });

    it("BigInts landing in the safe range", () => {
      assert.strictEqual(Type.integerBxor(2n ** 60n + 5n, 2n ** 60n), 5);
    });

    it("number and BigInt", () => {
      assert.strictEqual(Type.integerBxor(5, 2n ** 60n), 2n ** 60n + 5n);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest integer below the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBxor(max - 1n, 1) === max);
      assert.isTrue(Type.integerBxor(max - 1n, -1) === -max);
    });

    it("result at the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerBxor(max, -1) === null);
      assert.isTrue(Type.integerBxor(-1, max) === null);
      assert.isTrue(Type.integerBxor(-max, 1) === null);
    });
  });

  describe("integerDiv()", () => {
    it("positive by positive", () => {
      assert.strictEqual(Type.integerDiv(7, 2), 3);
    });

    it("negative by positive", () => {
      assert.strictEqual(Type.integerDiv(-7, 2), -3);
    });

    it("positive by negative", () => {
      assert.strictEqual(Type.integerDiv(7, -2), -3);
    });

    it("negative by negative", () => {
      assert.strictEqual(Type.integerDiv(-7, -2), 3);
    });

    it("never returns negative zero", () => {
      assert.isTrue(Object.is(Type.integerDiv(0, -2), 0));
      assert.isTrue(Object.is(Type.integerDiv(-1, 2), 0));
      assert.isTrue(Object.is(Type.integerDiv(1, -2), 0));
    });

    it("max safe number by 3 is exact", () => {
      assert.strictEqual(
        Type.integerDiv(2 ** 53 - 1, 3),
        Number((2n ** 53n - 1n) / 3n),
      );
    });

    it("max safe number by 2", () => {
      assert.strictEqual(Type.integerDiv(2 ** 53 - 1, 2), 2 ** 52 - 1);
    });

    it("min safe number by -1", () => {
      assert.strictEqual(Type.integerDiv(-(2 ** 53 - 1), -1), 2 ** 53 - 1);
    });

    it("BigInt by number", () => {
      assert.strictEqual(Type.integerDiv(2n ** 60n, 2), 2n ** 59n);
    });

    it("BigInt by number landing in the safe range", () => {
      assert.strictEqual(Type.integerDiv(2n ** 60n, 2 ** 10), 2 ** 50);
    });

    it("number by BigInt", () => {
      assert.isTrue(Object.is(Type.integerDiv(-5, 2n ** 60n), 0));
    });

    it("negative BigInt by number truncates toward zero", () => {
      assert.strictEqual(Type.integerDiv(-(2n ** 60n) - 1n, 2), -(2n ** 59n));
    });
  });

  describe("integerMultiply()", () => {
    it("numbers", () => {
      assert.strictEqual(Type.integerMultiply(2, 3), 6);
    });

    it("negative numbers", () => {
      assert.strictEqual(Type.integerMultiply(-2, 3), -6);
    });

    it("never returns negative zero", () => {
      assert.isTrue(Object.is(Type.integerMultiply(0, -5), 0));
      assert.isTrue(Object.is(Type.integerMultiply(-5, 0), 0));
    });

    it("crosses 2^53 up", () => {
      assert.strictEqual(Type.integerMultiply(2 ** 52, 2), 2n ** 53n);
    });

    it("crosses -2^53 down", () => {
      assert.strictEqual(Type.integerMultiply(2 ** 52, -2), -(2n ** 53n));
    });

    it("product just above 2^53 is exact", () => {
      assert.strictEqual(
        Type.integerMultiply(94906267, 94906267),
        94906267n * 94906267n,
      );
    });

    it("number and BigInt", () => {
      assert.strictEqual(Type.integerMultiply(3, 2n ** 60n), 3n * 2n ** 60n);
    });

    it("BigInt and number landing in the safe range", () => {
      assert.isTrue(Object.is(Type.integerMultiply(2n ** 60n, 0), 0));
    });

    it("BigInts", () => {
      assert.strictEqual(
        Type.integerMultiply(2n ** 60n, -(2n ** 60n)),
        -(2n ** 120n),
      );
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("product just below the integer size limit", () => {
      const left = 2n ** 4_194_175n - 1n;
      const right = 2n ** 64n + 1n;

      assert.isTrue(Type.integerMultiply(left, right) === left * right);
      assert.isTrue(Type.integerMultiply(-left, right) === -left * right);
    });

    it("product at the integer size limit", () => {
      const half = 2n ** 2_097_120n;

      assert.isTrue(Type.integerMultiply(half, half) === null);
      assert.isTrue(Type.integerMultiply(-half, half) === null);
    });

    it("number and BigInt with a product at the integer size limit", () => {
      const integer = 2n ** 4_194_239n;

      assert.isTrue(Type.integerMultiply(2, integer) === null);
      assert.isTrue(Type.integerMultiply(integer, -2) === null);
    });
  });

  describe("integerNegate()", () => {
    it("positive number", () => {
      assert.strictEqual(Type.integerNegate(5), -5);
    });

    it("negative number", () => {
      assert.strictEqual(Type.integerNegate(-5), 5);
    });

    it("zero", () => {
      assert.isTrue(Object.is(Type.integerNegate(0), 0));
    });

    it("max safe number", () => {
      assert.strictEqual(Type.integerNegate(2 ** 53 - 1), -(2 ** 53 - 1));
    });

    it("2^53", () => {
      assert.strictEqual(Type.integerNegate(2n ** 53n), -(2n ** 53n));
    });

    it("-2^53", () => {
      assert.strictEqual(Type.integerNegate(-(2n ** 53n)), 2n ** 53n);
    });
  });

  describe("integerRem()", () => {
    it("positive by positive", () => {
      assert.strictEqual(Type.integerRem(7, 2), 1);
    });

    it("negative by positive", () => {
      assert.strictEqual(Type.integerRem(-7, 2), -1);
    });

    it("positive by negative", () => {
      assert.strictEqual(Type.integerRem(7, -2), 1);
    });

    it("negative by negative", () => {
      assert.strictEqual(Type.integerRem(-7, -2), -1);
    });

    it("never returns negative zero", () => {
      assert.isTrue(Object.is(Type.integerRem(-4, 2), 0));
      assert.isTrue(Object.is(Type.integerRem(-4, -2), 0));
    });

    it("max safe number", () => {
      assert.strictEqual(Type.integerRem(2 ** 53 - 1, 3), 1);
    });

    it("BigInt by number", () => {
      assert.strictEqual(Type.integerRem(2n ** 60n + 5n, 8), 5);
    });

    it("negative BigInt by number", () => {
      assert.strictEqual(Type.integerRem(-(2n ** 60n) - 5n, 8), -5);
    });

    it("number by BigInt", () => {
      assert.strictEqual(Type.integerRem(-5, 2n ** 60n), -5);
    });

    it("BigInt by BigInt", () => {
      assert.strictEqual(Type.integerRem(2n ** 61n + 3n, 2n ** 60n), 3);
    });
  });

  describe("integerSubtract()", () => {
    it("numbers", () => {
      assert.strictEqual(Type.integerSubtract(5, 3), 2);
    });

    it("negative result", () => {
      assert.strictEqual(Type.integerSubtract(3, 5), -2);
    });

    it("never returns negative zero", () => {
      assert.isTrue(Object.is(Type.integerSubtract(5, 5), 0));
    });

    it("crosses 2^53 up", () => {
      assert.strictEqual(Type.integerSubtract(2 ** 53 - 1, -1), 2n ** 53n);
    });

    it("crosses -2^53 down", () => {
      assert.strictEqual(Type.integerSubtract(-(2 ** 53 - 1), 1), -(2n ** 53n));
    });

    it("number and BigInt", () => {
      assert.strictEqual(Type.integerSubtract(1, 2n ** 60n), 1n - 2n ** 60n);
    });

    it("BigInts landing in the safe range", () => {
      assert.strictEqual(Type.integerSubtract(2n ** 60n + 7n, 2n ** 60n), 7);
    });

    it("BigInt and number landing in the safe range", () => {
      assert.strictEqual(Type.integerSubtract(2n ** 53n, 1), 2 ** 53 - 1);
    });

    // The tests near the BEAM's integer size limit compare inside isTrue, so a failure doesn't
    // print a million-digit integer.

    it("largest integer below the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerSubtract(max - 1n, -1) === max);
      assert.isTrue(Type.integerSubtract(-max + 1n, 1) === -max);
    });

    it("difference at the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerSubtract(max, -1) === null);
      assert.isTrue(Type.integerSubtract(-1, max) === null);
      assert.isTrue(Type.integerSubtract(-max, 1) === null);
    });

    it("BigInts with a difference past the integer size limit", () => {
      const max = 2n ** 4_194_240n - 1n;

      assert.isTrue(Type.integerSubtract(max, -max) === null);
      assert.isTrue(Type.integerSubtract(-max, max) === null);
    });
  });

  describe("integerToBigInt()", () => {
    it("positive integer", () => {
      assert.equal(Type.integerToBigInt(Type.integer(123)), 123n);
    });

    it("negative integer", () => {
      assert.equal(Type.integerToBigInt(Type.integer(-123)), -123n);
    });

    it("integer beyond 2^53", () => {
      const value = 2n ** 60n + 1n;
      assert.equal(Type.integerToBigInt(Type.integer(value)), value);
    });

    it("returns a BigInt for a number-backed integer", () => {
      assert.strictEqual(Type.integerToBigInt(Type.integer(7)), 7n);
    });

    it("reads a float term's value as it is", () => {
      assert.strictEqual(Type.integerToBigInt(Type.float(1.5)), 1.5);
    });
  });

  describe("integerToNumber()", () => {
    it("positive integer", () => {
      assert.equal(Type.integerToNumber(Type.integer(123)), 123);
    });

    it("negative integer", () => {
      assert.equal(Type.integerToNumber(Type.integer(-123)), -123);
    });

    it("integer beyond 2^53 loses precision", () => {
      const result = Type.integerToNumber(Type.integer(2n ** 60n + 1n));

      assert.equal(result, Number(2n ** 60n + 1n));
      assert.equal(result, 2 ** 60);
    });

    it("returns a number for a BigInt-backed integer", () => {
      assert.strictEqual(
        Type.integerToNumber(Type.integer(2n ** 53n)),
        2 ** 53,
      );
    });

    it("reads a float term's value", () => {
      assert.strictEqual(Type.integerToNumber(Type.float(1.5)), 1.5);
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
      const term = clauseFunFixture(1, [], contextFixture());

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

  describe("isAtomTextTooLong()", () => {
    it("empty text", () => {
      assert.isFalse(Type.isAtomTextTooLong(""));
    });

    it("255 ASCII characters", () => {
      assert.isFalse(Type.isAtomTextTooLong("a".repeat(255)));
    });

    it("256 ASCII characters", () => {
      assert.isTrue(Type.isAtomTextTooLong("a".repeat(256)));
    });

    it("255 emoji", () => {
      assert.isFalse(Type.isAtomTextTooLong("😀".repeat(255)));
    });

    it("256 emoji", () => {
      assert.isTrue(Type.isAtomTextTooLong("😀".repeat(256)));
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

  describe("isEmptyList()", () => {
    it("empty list", () => {
      assert.isTrue(Type.isEmptyList(Type.list()));
    });

    it("non-empty proper list", () => {
      assert.isFalse(Type.isEmptyList(Type.list([Type.integer(1)])));
    });

    it("improper list", () => {
      const term = Type.improperList([Type.integer(1), Type.integer(2)]);
      assert.isFalse(Type.isEmptyList(term));
    });

    it("not a list", () => {
      assert.isFalse(Type.isEmptyList(Type.atom("abc")));
    });
  });

  describe("isException()", () => {
    const exceptionKey = Type.atom("__exception__");
    const structKey = Type.atom("__struct__");

    it("exception struct", () => {
      assert.isTrue(Type.isException(Type.errorStruct("MyError", "abc")));
    });

    it("exception struct whose marker isn't true", () => {
      const term = Type.struct("MyError", [[exceptionKey, Type.nil()]]);

      assert.isTrue(Type.isException(term));
    });

    it("struct that isn't an exception", () => {
      assert.isFalse(Type.isException(Type.struct("MyStruct", [])));
    });

    it("map with the marker that isn't a struct", () => {
      const term = Type.map([[exceptionKey, Type.boolean(true)]]);

      assert.isFalse(Type.isException(term));
    });

    it("map with the marker whose struct key doesn't hold an atom", () => {
      const term = Type.map([
        [exceptionKey, Type.boolean(true)],
        [structKey, Type.integer(1)],
      ]);

      assert.isFalse(Type.isException(term));
    });

    it("not a map", () => {
      assert.isFalse(Type.isException(Type.atom("abc")));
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
    it("returns true for float", () => {
      const result = Type.isFloat(Type.float(1.23));
      assert.isTrue(result);
    });

    it("returns false for values of types other than float", () => {
      const result = Type.isFloat(Type.atom("abc"));
      assert.isFalse(result);
    });

    it("returns false for an integer", () => {
      assert.isFalse(Type.isFloat(Type.integer(1)));
    });

    it("returns false for a plain object with a float type field", () => {
      assert.isFalse(Type.isFloat({type: "float", value: 1}));
    });

    it("returns false for null", () => {
      assert.isFalse(Type.isFloat(null));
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

    it("returns true for an integer past 2^53", () => {
      assert.isTrue(Type.isInteger(Type.integer(2n ** 60n)));
    });

    it("returns true for a negative integer past -2^53", () => {
      assert.isTrue(Type.isInteger(Type.integer(-(2n ** 60n))));
    });

    it("returns false for a float term", () => {
      assert.isFalse(Type.isInteger(Type.float(1.0)));
    });

    it("returns false for a non-integer JS number", () => {
      assert.isFalse(Type.isInteger(1.5));
    });

    it("returns false for a JS number past 2^53", () => {
      assert.isFalse(Type.isInteger(2 ** 60));
    });

    it("returns false for a BigInt inside the safe range", () => {
      assert.isFalse(Type.isInteger(5n));
    });

    it("returns false for NaN", () => {
      assert.isFalse(Type.isInteger(NaN));
    });

    it("returns false for Infinity", () => {
      assert.isFalse(Type.isInteger(Infinity));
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

    // [{:a, 1} | {:b, 2}]
    it("not a keyword list, improper list with a keyword tuple tail", () => {
      const term = Type.improperList([
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.tuple([Type.atom("b"), Type.integer(2)]),
      ]);

      assert.isFalse(Type.isKeywordList(term));
    });

    // [{:a, 1} | 5]
    it("not a keyword list, improper list with a non-tuple tail", () => {
      const term = Type.improperList([
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.integer(5),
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

  describe("isMatchPattern()", () => {
    it("returns true if the given object is a match pattern", () => {
      const pattern = Type.matchPattern(
        Type.variablePattern("x"),
        Type.integer(1),
      );

      assert.isTrue(Type.isMatchPattern(pattern));
    });

    it("returns false if the given object is not a match pattern", () => {
      assert.isFalse(Type.isMatchPattern(Type.atom("abc")));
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

  describe("isNativeRecord()", () => {
    it("returns true if the term is a native record", () => {
      assert.isTrue(Type.isNativeRecord(nativeRecordFixture()));
    });

    it("returns false if the term is a tuple", () => {
      const term = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assert.isFalse(Type.isNativeRecord(term));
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

  describe("isNonemptyList()", () => {
    it("empty list", () => {
      assert.isFalse(Type.isNonemptyList(Type.list()));
    });

    it("non-empty proper list", () => {
      assert.isTrue(Type.isNonemptyList(Type.list([Type.integer(1)])));
    });

    it("improper list", () => {
      const term = Type.improperList([Type.integer(1), Type.integer(2)]);
      assert.isTrue(Type.isNonemptyList(term));
    });

    it("not a list", () => {
      for (const term of [
        Type.atom("abc"),
        Type.integer(1),
        Type.integer(9007199254740992n),
        Type.float(1.0),
        Type.tuple([Type.integer(1)]),
      ]) {
        assert.isFalse(Type.isNonemptyList(term));
      }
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

  describe("isPastIntegerLimit()", () => {
    const limit = 1n << 4_194_240n;

    it("small integer", () => {
      assert.isFalse(Type.isPastIntegerLimit(1n));
    });

    it("integer too big for a float", () => {
      assert.isFalse(Type.isPastIntegerLimit(1n << 2_000n));
    });

    it("biggest integer within the limit", () => {
      assert.isFalse(Type.isPastIntegerLimit(limit - 1n));
    });

    it("smallest integer past the limit", () => {
      assert.isTrue(Type.isPastIntegerLimit(limit));
    });

    it("biggest negative integer within the limit in magnitude", () => {
      assert.isFalse(Type.isPastIntegerLimit(1n - limit));
    });

    it("smallest negative integer past the limit in magnitude", () => {
      assert.isTrue(Type.isPastIntegerLimit(-limit));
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
      const term = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [1, 2, 3],
      );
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

    it("returns true if the term is an empty tuple", () => {
      assert.isTrue(Type.isTuple(Type.tuple()));
    });

    it("returns false if the term is not a tuple", () => {
      const term = Type.atom("abc");
      assert.isFalse(Type.isTuple(term));
    });

    it("returns false if the term is a list", () => {
      const term = Type.list([Type.integer(1), Type.integer(2)]);
      assert.isFalse(Type.isTuple(term));
    });

    it("returns false if the term is an empty list", () => {
      assert.isFalse(Type.isTuple(Type.list()));
    });

    it("returns false if the term is a map", () => {
      const term = Type.map([[Type.atom("a"), Type.integer(1)]]);
      assert.isFalse(Type.isTuple(term));
    });
  });

  describe("isTupleOfSize()", () => {
    it("tuple of the size", () => {
      const term = Type.tuple([Type.integer(1), Type.integer(2)]);
      assert.isTrue(Type.isTupleOfSize(term, 2));
    });

    it("empty tuple", () => {
      assert.isTrue(Type.isTupleOfSize(Type.tuple(), 0));
      assert.isFalse(Type.isTupleOfSize(Type.tuple(), 1));
    });

    it("tuple of another size", () => {
      const term = Type.tuple([Type.integer(1), Type.integer(2)]);

      assert.isFalse(Type.isTupleOfSize(term, 1));
      assert.isFalse(Type.isTupleOfSize(term, 3));
    });

    it("not a tuple", () => {
      for (const term of [
        Type.atom("ab"),
        Type.integer(2),
        Type.integer(9007199254740992n),
        Type.float(2.0),
        Type.bitstring("ab"),
        Type.list([Type.integer(1), Type.integer(2)]),
      ]) {
        assert.isFalse(Type.isTupleOfSize(term, 2));
      }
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

      assert.isTrue(Type.isEmptyList(result));
      assert.isTrue(Type.isProperList(result));
      assert.strictEqual(Type.listLength(result), 0);
    });

    it("empty is the same list with and without an array", () => {
      assert.strictEqual(Type.list(), Type.list([]));
    });

    it("non-empty", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.list(data);

      assert.isTrue(Type.isProperList(result));
      assert.strictEqual(Type.listLength(result), 2);
      assert.deepStrictEqual(Type.listToArray(result), data);
    });

    it("doesn't keep the given array", () => {
      const data = [Type.integer(1), Type.integer(2)];
      const result = Type.list(data);

      data.push(Type.integer(3));

      assert.strictEqual(Type.listLength(result), 2);
    });

    it("long list", () => {
      const items = Array.from({length: 100_000}, (_, i) => Type.integer(i));
      const list = Type.list(items);

      assert.strictEqual(Type.listLength(list), 100_000);
      assert.deepStrictEqual(Type.listToArray(list), items);
      assert.isTrue(Type.isEmptyList(Type.listDrop(list, 100_000)));

      let count = 0;

      for (const item of Type.listItems(list)) {
        assert.strictEqual(item, items[count]);
        ++count;
      }

      assert.strictEqual(count, 100_000);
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

  describe("listDrop()", () => {
    const properList = Type.list([
      Type.integer(1),
      Type.integer(2),
      Type.integer(3),
    ]);

    const improperList = Type.improperList([
      Type.integer(1),
      Type.integer(2),
      Type.integer(3),
    ]);

    it("0 cells of a proper list", () => {
      assert.strictEqual(Type.listDrop(properList, 0), properList);
    });

    it("0 cells of an improper list", () => {
      assert.strictEqual(Type.listDrop(improperList, 0), improperList);
    });

    it("0 cells of an empty list", () => {
      const list = Type.list();
      assert.strictEqual(Type.listDrop(list, 0), list);
    });

    it("some cells of a proper list", () => {
      const result = Type.listDrop(properList, 2);
      assert.deepStrictEqual(result, Type.list([Type.integer(3)]));
    });

    it("some cells of an improper list", () => {
      const result = Type.listDrop(improperList, 1);
      const expected = Type.improperList([Type.integer(2), Type.integer(3)]);

      assert.deepStrictEqual(result, expected);
    });

    it("all cells of a proper list", () => {
      assert.deepStrictEqual(Type.listDrop(properList, 3), Type.list());
    });

    it("all heads of an improper list", () => {
      assert.deepStrictEqual(Type.listDrop(improperList, 2), Type.integer(3));
    });

    it("returns the cell a proper list was built on", () => {
      const rest = Type.list([Type.integer(2), Type.integer(3)]);
      const list = Type.cons(Type.integer(1), rest);

      assert.strictEqual(Type.listDrop(list, 1), rest);
    });

    it("returns the cell an improper list was built on", () => {
      const rest = Type.improperList([Type.integer(3), Type.integer(4)]);
      const list = Type.cons(Type.integer(1), Type.cons(Type.integer(2), rest));

      assert.strictEqual(Type.listDrop(list, 2), rest);
    });

    it("doesn't mutate the list", () => {
      Type.listDrop(properList, 2);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(properList, expected);
    });
  });

  describe("listHead()", () => {
    it("proper list", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(Type.listHead(list), Type.integer(1));
    });

    it("improper list", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(Type.listHead(list), Type.integer(1));
    });
  });

  describe("listItems()", () => {
    it("empty list", () => {
      assert.deepStrictEqual([...Type.listItems(Type.list())], []);
    });

    it("proper list", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const result = [...Type.listItems(list)];

      assert.deepStrictEqual(result, [Type.integer(1), Type.integer(2)]);
    });

    it("improper list yields its tail last", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = [...Type.listItems(list)];

      assert.deepStrictEqual(result, [
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);
    });

    it("works with for...of", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const result = [];

      for (const item of Type.listItems(list)) {
        result.push(item);
      }

      assert.deepStrictEqual(result, [Type.integer(1), Type.integer(2)]);
    });

    it("is not an array", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const result = Type.listItems(list);

      assert.isFalse(Array.isArray(result));
      assert.isUndefined(result.length);
    });

    it("can be stepped with next() past its end", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      const iterator = Type.listItems(list);

      assert.deepStrictEqual(iterator.next(), {
        value: Type.integer(1),
        done: false,
      });

      assert.deepStrictEqual(iterator.next(), {
        value: Type.integer(2),
        done: false,
      });

      assert.deepStrictEqual(iterator.next(), {value: undefined, done: true});
      assert.deepStrictEqual(iterator.next(), {value: undefined, done: true});
    });

    it("can be resumed after a break in for...of", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const iterator = Type.listItems(list);

      for (const _item of iterator) {
        break;
      }

      assert.deepStrictEqual(iterator.next(), {
        value: Type.integer(2),
        done: false,
      });
    });
  });

  describe("listLength()", () => {
    it("empty list", () => {
      assert.strictEqual(Type.listLength(Type.list()), 0);
    });

    it("proper list", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.strictEqual(Type.listLength(list), 2);
    });

    it("improper list counts its tail", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.strictEqual(Type.listLength(list), 3);
    });
  });

  describe("listTail()", () => {
    it("proper list of 1 item", () => {
      const list = Type.list([Type.integer(1)]);
      assert.deepStrictEqual(Type.listTail(list), Type.list());
    });

    it("proper list of more items", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(Type.listTail(list), Type.list([Type.integer(2)]));
    });

    it("improper list of 2 items", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(Type.listTail(list), Type.integer(2));
    });

    it("improper list of 3 items", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const expected = Type.improperList([Type.integer(2), Type.integer(3)]);

      assert.deepStrictEqual(Type.listTail(list), expected);
    });

    it("returns the proper list the list was built on", () => {
      const tail = Type.list([Type.integer(2)]);
      const list = Type.cons(Type.integer(1), tail);

      assert.strictEqual(Type.listTail(list), tail);
    });

    it("returns the improper list the list was built on", () => {
      const tail = Type.improperList([Type.integer(2), Type.integer(3)]);
      const list = Type.cons(Type.integer(1), tail);

      assert.strictEqual(Type.listTail(list), tail);
    });
  });

  describe("listToArray()", () => {
    it("empty list", () => {
      assert.deepStrictEqual(Type.listToArray(Type.list()), []);
    });

    it("proper list", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const result = Type.listToArray(list);

      assert.deepStrictEqual(result, [Type.integer(1), Type.integer(2)]);
    });

    it("improper list of 2 items", () => {
      const list = Type.improperList([Type.integer(1), Type.integer(2)]);
      const result = Type.listToArray(list);

      assert.deepStrictEqual(result, [Type.integer(1), Type.integer(2)]);
    });

    it("improper list of 3 items", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = Type.listToArray(list);

      assert.deepStrictEqual(result, [
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);
    });

    it("round-trips a proper list through list()", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(Type.list(Type.listToArray(list)), list);
    });

    it("round-trips an improper list through improperList()", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(Type.improperList(Type.listToArray(list)), list);
    });

    it("returns a new array on each call", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      assert.notStrictEqual(Type.listToArray(list), Type.listToArray(list));
    });
  });

  describe("map()", () => {
    it("native record keys", () => {
      const map = Type.map([
        [nativeRecordFixture(), Type.atom("a")],
        [nativeRecordFixture(undefined, {isExported: false}), Type.atom("b")],
        [nativeRecordFixture(), Type.atom("c")],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(
        Type.mapGet(map, nativeRecordFixture()),
        Type.atom("c"),
      );

      assert.deepStrictEqual(
        Type.mapGet(map, nativeRecordFixture(undefined, {isExported: false})),
        Type.atom("b"),
      );
    });

    it("empty map", () => {
      assert.equal(Type.mapSize(Type.map()), 0);
      assert.deepStrictEqual(Type.mapEntries(Type.map()), []);
    });

    it("builds a new term each time, the empty map included", () => {
      assert.notStrictEqual(Type.map(), Type.map());
    });

    it("lists the entries in key order whatever the input order", () => {
      const map = Type.map([
        [Type.float(2.0), Type.atom("v1")],
        [Type.bitstring("b"), Type.atom("v2")],
        [Type.integer(1), Type.atom("v3")],
        [Type.bitstring("a"), Type.atom("v4")],
      ]);

      // Keys 1, 2.0, "a", "b". The values tell them apart without the cache a binary key
      // fills while the map sorts it.
      assert.deepStrictEqual(Type.mapValues(map), [
        Type.atom("v3"),
        Type.atom("v1"),
        Type.atom("v4"),
        Type.atom("v2"),
      ]);
    });

    it("if the same key appears more than once, the latter (right-most) value is used and the previous values are ignored", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
        [Type.atom("a"), Type.integer(3)],
        [Type.atom("b"), Type.integer(4)],
        [Type.atom("a"), Type.integer(5)],
        [Type.atom("b"), Type.integer(6)],
      ]);

      assert.deepStrictEqual(Type.mapEntries(map), [
        [Type.atom("a"), Type.integer(5)],
        [Type.atom("b"), Type.integer(6)],
      ]);
    });

    describe("references that differ only by trailing zero ID words, given first", () => {
      const ref1 = Type.reference("a@host", 1, [5]);
      const ref2 = Type.reference("a@host", 1, [5, 0]);

      const pairsWithBoth = (count) => [
        [ref1, Type.atom("v1")],
        [ref2, Type.atom("v2")],
        ...Array.from({length: count - 2}, (_item, i) => [
          Type.integer(i),
          Type.integer(i),
        ]),
      ];

      it("are two keys among more than 32 pairs", () => {
        const map = Type.map(pairsWithBoth(34));

        assert.equal(Type.mapSize(map), 34);
        assert.strictEqual(Type.mapGet(map, ref1), Type.atom("v1"));
        assert.strictEqual(Type.mapGet(map, ref2), Type.atom("v2"));
      });

      it("are one key among 32 pairs", () => {
        const map = Type.map(pairsWithBoth(32));

        assert.equal(Type.mapSize(map), 31);
        assert.strictEqual(Type.mapGet(map, ref1), Type.atom("v2"));
      });
    });

    it("more than 32 pairs with 32 distinct keys or fewer give the same map as the distinct pairs", () => {
      const pairs = Array.from({length: 34}, (_item, i) => [
        Type.integer(i % 3),
        Type.integer(i),
      ]);

      assert.deepStrictEqual(
        Type.map(pairs),
        Type.map([
          [Type.integer(0), Type.integer(33)],
          [Type.integer(1), Type.integer(31)],
          [Type.integer(2), Type.integer(32)],
        ]),
      );
    });

    it("keeps keys apart whose strings would join the same way", () => {
      const key1 = Type.list([Type.bitstring("yes,sir")]);
      const key2 = Type.list([Type.bitstring("yes"), Type.bitstring("ir")]);

      const map = Type.map([
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(Type.mapGet(map, key1), Type.integer(1));
      assert.deepStrictEqual(Type.mapGet(map, key2), Type.integer(2));
    });

    it("keeps tuple keys apart whose atom names would join the same way", () => {
      const key1 = Type.tuple([Type.atom("a"), Type.atom("b")]);
      const key2 = Type.tuple([Type.atom("a),atom(b")]);

      const map = Type.map([
        [key1, Type.integer(1)],
        [key2, Type.integer(2)],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(Type.mapGet(map, key1), Type.integer(1));
      assert.deepStrictEqual(Type.mapGet(map, key2), Type.integer(2));
    });

    it("keeps 0.0 and -0.0 keys apart", () => {
      const map = Type.map([
        [Type.float(0.0), Type.integer(1)],
        [Type.float(-0.0), Type.integer(2)],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(
        Type.mapGet(map, Type.float(0.0)),
        Type.integer(1),
      );

      assert.deepStrictEqual(
        Type.mapGet(map, Type.float(-0.0)),
        Type.integer(2),
      );
    });

    it("keeps different pid keys apart", () => {
      const pid1 = Type.pid("my_node@my_host", [11, 222, 3]);
      const pid2 = Type.pid("my_node@my_host", [11, 222, 4]);

      const map = Type.map([
        [pid1, Type.integer(1)],
        [pid2, Type.integer(2)],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(Type.mapGet(map, pid1), Type.integer(1));
      assert.deepStrictEqual(Type.mapGet(map, pid2), Type.integer(2));
    });

    it("keeps a proper and an improper list holding the same items apart", () => {
      const proper = Type.list([Type.integer(1), Type.integer(2)]);
      const improper = Type.improperList([Type.integer(1), Type.integer(2)]);

      const map = Type.map([
        [proper, Type.integer(1)],
        [improper, Type.integer(2)],
      ]);

      assert.equal(Type.mapSize(map), 2);
      assert.deepStrictEqual(Type.mapGet(map, proper), Type.integer(1));
      assert.deepStrictEqual(Type.mapGet(map, improper), Type.integer(2));
    });

    it("keeps every key readable past 32 keys and back", () => {
      const keys = Array.from({length: 33}, (_, i) => Type.integer(i));
      const big = Type.map(keys.map((key) => [key, key]));
      const small = Type.mapDelete(big, Type.integer(32));

      assert.equal(Type.mapSize(big), 33);
      assert.equal(Type.mapSize(small), 32);

      for (const key of keys) {
        assert.deepStrictEqual(Type.mapGet(big, key), key);
      }

      for (const key of keys.slice(0, 32)) {
        assert.deepStrictEqual(Type.mapGet(small, key), key);
      }

      assert.isFalse(Type.mapHas(small, Type.integer(32)));
    });
  });

  const sortedByKey = (items, keyOf = (item) => item) =>
    [...items].sort((a, b) =>
      Type.encodeMapKey(keyOf(a)).localeCompare(Type.encodeMapKey(keyOf(b))),
    );

  const abMap = Type.map([
    [Type.atom("a"), Type.integer(1)],
    [Type.atom("b"), Type.integer(2)],
  ]);

  const mixedKeysMap = Type.map([
    [Type.integer(1), Type.atom("int")],
    [Type.float(2.0), Type.atom("float")],
    [Type.tuple([Type.atom("t"), Type.integer(3)]), Type.atom("tuple")],
    [Type.map([[Type.atom("k"), Type.integer(4)]]), Type.atom("map")],
  ]);

  describe("mapDelete()", () => {
    it("empty map", () => {
      const emptyMap = Type.map();
      assert.equal(Type.mapDelete(emptyMap, Type.atom("a")), emptyMap);
    });

    it("removes the key", () => {
      const result = Type.mapDelete(abMap, Type.atom("a"));

      assert.deepStrictEqual(
        result,
        Type.map([[Type.atom("b"), Type.integer(2)]]),
      );
    });

    it("leaves the given map unchanged", () => {
      const before = structuredClone(abMap);
      Type.mapDelete(abMap, Type.atom("a"));

      assert.deepStrictEqual(abMap, before);
    });

    it("returns the same map for a missing key", () => {
      assert.strictEqual(Type.mapDelete(abMap, Type.atom("c")), abMap);
    });
  });

  describe("mapEntries()", () => {
    it("empty map", () => {
      assert.deepStrictEqual(Type.mapEntries(Type.map()), []);
    });

    it("non-empty map", () => {
      assert.deepStrictEqual(
        sortedByKey(Type.mapEntries(abMap), ([key, _value]) => key),
        [
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ],
      );
    });
  });

  describe("mapGet()", () => {
    it("empty map", () => {
      assert.isUndefined(Type.mapGet(Type.map(), Type.atom("a")));
    });

    it("existing key", () => {
      assert.deepStrictEqual(
        Type.mapGet(abMap, Type.atom("b")),
        Type.integer(2),
      );
    });

    it("missing key", () => {
      assert.isUndefined(Type.mapGet(abMap, Type.atom("c")));
    });

    it("integer key", () => {
      assert.deepStrictEqual(
        Type.mapGet(mixedKeysMap, Type.integer(1)),
        Type.atom("int"),
      );
    });

    it("float key", () => {
      assert.deepStrictEqual(
        Type.mapGet(mixedKeysMap, Type.float(2.0)),
        Type.atom("float"),
      );
    });

    it("integer and float keys are different keys", () => {
      assert.isUndefined(Type.mapGet(mixedKeysMap, Type.float(1.0)));
      assert.isUndefined(Type.mapGet(mixedKeysMap, Type.integer(2)));
    });

    it("tuple key", () => {
      const key = Type.tuple([Type.atom("t"), Type.integer(3)]);

      assert.deepStrictEqual(
        Type.mapGet(mixedKeysMap, key),
        Type.atom("tuple"),
      );
    });

    it("map key", () => {
      const key = Type.map([[Type.atom("k"), Type.integer(4)]]);
      assert.deepStrictEqual(Type.mapGet(mixedKeysMap, key), Type.atom("map"));
    });
  });

  describe("mapHas()", () => {
    it("empty map", () => {
      assert.isFalse(Type.mapHas(Type.map(), Type.atom("a")));
    });

    it("existing key", () => {
      assert.isTrue(Type.mapHas(abMap, Type.atom("a")));
    });

    it("missing key", () => {
      assert.isFalse(Type.mapHas(abMap, Type.atom("c")));
    });

    it("keys of different types", () => {
      assert.isTrue(Type.mapHas(mixedKeysMap, Type.integer(1)));
      assert.isTrue(Type.mapHas(mixedKeysMap, Type.float(2.0)));
      assert.isFalse(Type.mapHas(mixedKeysMap, Type.float(1.0)));
      assert.isFalse(Type.mapHas(mixedKeysMap, Type.integer(2)));

      assert.isTrue(
        Type.mapHas(
          mixedKeysMap,
          Type.tuple([Type.atom("t"), Type.integer(3)]),
        ),
      );

      assert.isTrue(
        Type.mapHas(
          mixedKeysMap,
          Type.map([[Type.atom("k"), Type.integer(4)]]),
        ),
      );
    });
  });

  describe("mapKeys()", () => {
    it("empty map", () => {
      assert.deepStrictEqual(Type.mapKeys(Type.map()), []);
    });

    it("non-empty map", () => {
      assert.deepStrictEqual(sortedByKey(Type.mapKeys(abMap)), [
        Type.atom("a"),
        Type.atom("b"),
      ]);
    });
  });

  describe("mapMerge()", () => {
    it("disjoint keys", () => {
      const map2 = Type.map([[Type.atom("c"), Type.integer(3)]]);

      assert.deepStrictEqual(
        Type.mapMerge(abMap, map2),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
          [Type.atom("c"), Type.integer(3)],
        ]),
      );
    });

    it("shared keys take the value from the second map", () => {
      const map2 = Type.map([
        [Type.atom("b"), Type.integer(20)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(
        Type.mapMerge(abMap, map2),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(20)],
          [Type.atom("c"), Type.integer(3)],
        ]),
      );
    });

    it("empty first map", () => {
      assert.strictEqual(Type.mapMerge(Type.map(), abMap), abMap);
    });

    it("empty second map", () => {
      assert.strictEqual(Type.mapMerge(abMap, Type.map()), abMap);
    });

    it("returns the first map when it already holds every entry", () => {
      const map2 = Type.map([
        [Type.atom("b"), Type.mapGet(abMap, Type.atom("b"))],
      ]);

      assert.strictEqual(Type.mapMerge(abMap, map2), abMap);
    });

    it("leaves both given maps unchanged", () => {
      const map2 = Type.map([[Type.atom("b"), Type.integer(20)]]);
      const map1Before = structuredClone(abMap);
      const map2Before = structuredClone(map2);

      Type.mapMerge(abMap, map2);

      assert.deepStrictEqual(abMap, map1Before);
      assert.deepStrictEqual(map2, map2Before);
    });
  });

  describe("mapPut()", () => {
    it("empty map", () => {
      assert.deepStrictEqual(
        Type.mapPut(Type.map(), Type.atom("a"), Type.integer(1)),
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      );
    });

    it("adds a missing key", () => {
      assert.deepStrictEqual(
        Type.mapPut(abMap, Type.atom("c"), Type.integer(3)),
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
          [Type.atom("c"), Type.integer(3)],
        ]),
      );
    });

    it("replaces the value of an existing key", () => {
      assert.deepStrictEqual(
        Type.mapPut(abMap, Type.atom("a"), Type.integer(10)),
        Type.map([
          [Type.atom("a"), Type.integer(10)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      );
    });

    it("leaves the given map unchanged", () => {
      const before = structuredClone(abMap);
      Type.mapPut(abMap, Type.atom("a"), Type.integer(10));

      assert.deepStrictEqual(abMap, before);
    });

    it("leaves an old map's entries as they were after a put", () => {
      const updated = Type.mapPut(abMap, Type.atom("a"), Type.integer(10));

      assert.deepStrictEqual(
        Type.mapGet(updated, Type.atom("a")),
        Type.integer(10),
      );
      assert.deepStrictEqual(
        Type.mapGet(abMap, Type.atom("a")),
        Type.integer(1),
      );
    });

    it("returns the same map when the key already holds the same value object", () => {
      const value = Type.mapGet(abMap, Type.atom("a"));

      assert.strictEqual(Type.mapPut(abMap, Type.atom("a"), value), abMap);
    });
  });

  describe("mapSize()", () => {
    it("empty map", () => {
      assert.equal(Type.mapSize(Type.map()), 0);
    });

    it("non-empty map", () => {
      assert.equal(Type.mapSize(abMap), 2);
    });
  });

  describe("mapValues()", () => {
    it("empty map", () => {
      assert.deepStrictEqual(Type.mapValues(Type.map()), []);
    });

    it("non-empty map", () => {
      const values = Type.mapValues(abMap).toSorted((a, b) =>
        a.value < b.value ? -1 : 1,
      );

      assert.deepStrictEqual(values, [Type.integer(1), Type.integer(2)]);
    });
  });

  it("matchPlaceholder()", () => {
    assert.deepStrictEqual(Type.matchPlaceholder(), {
      type: "match_placeholder",
    });
  });

  it("maxInteger()", () => {
    const result = Type.maxInteger();

    // Compared outside of assert.equal(), which would print the whole integer on a failure
    assert.isTrue(result === 2n ** 4_194_240n - 1n);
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

  describe("nativeRecord()", () => {
    it("builds a native record from a definition and values", () => {
      const definition = Type.nativeRecordDefinition(
        Type.atom("nr"),
        Type.atom("point"),
        true,
        [Type.atom("x"), Type.atom("y")],
      );

      const values = [Type.integer(1), Type.integer(2)];
      const result = Type.nativeRecord(definition, values);

      assert.equal(Type.typeOf(result), "native_record");
      assert.equal(Type.nativeRecordDefinitionOf(result), definition);
      assert.equal(Type.nativeRecordValues(result), values);
    });

    it("records built from the same definition share it", () => {
      const record = nativeRecordFixture();
      const definition = Type.nativeRecordDefinitionOf(record);

      const result = Type.nativeRecord(definition, [
        Type.integer(3),
        Type.integer(4),
      ]);

      assert.equal(Type.nativeRecordDefinitionOf(result), definition);
    });
  });

  describe("nativeRecordDefinition()", () => {
    it("freezes the definition and its field names", () => {
      const definition = Type.nativeRecordDefinitionOf(nativeRecordFixture());

      assert.isTrue(Object.isFrozen(definition));
      assert.isTrue(
        Object.isFrozen(Type.nativeRecordFieldNames(nativeRecordFixture())),
      );
    });

    it("copies the field names", () => {
      const fieldNames = [Type.atom("x")];

      const record = Type.nativeRecord(
        Type.nativeRecordDefinition(
          Type.atom("nr"),
          Type.atom("point"),
          true,
          fieldNames,
        ),
        [Type.integer(1)],
      );

      fieldNames.push(Type.atom("y"));

      assert.deepStrictEqual(Type.nativeRecordFieldNames(record), [
        Type.atom("x"),
      ]);
    });

    it("allows a record with no fields", () => {
      const record = nativeRecordFixture([], {fieldNames: []});

      assert.deepStrictEqual(Type.nativeRecordFieldNames(record), []);
      assert.deepStrictEqual(Type.nativeRecordValues(record), []);
    });
  });

  describe("nativeRecordDefinitionFieldIndex()", () => {
    const definition = Type.nativeRecordDefinitionOf(nativeRecordFixture());

    it("returns the index of each field in declaration order", () => {
      assert.strictEqual(
        Type.nativeRecordDefinitionFieldIndex(definition, "x"),
        0,
      );

      assert.strictEqual(
        Type.nativeRecordDefinitionFieldIndex(definition, "y"),
        1,
      );
    });

    it("returns undefined for a field the definition doesn't have", () => {
      assert.isUndefined(
        Type.nativeRecordDefinitionFieldIndex(definition, "z"),
      );
    });
  });

  it("nativeRecordDefinitionFieldNames()", () => {
    const definition = Type.nativeRecordDefinitionOf(nativeRecordFixture());

    assert.deepStrictEqual(Type.nativeRecordDefinitionFieldNames(definition), [
      Type.atom("x"),
      Type.atom("y"),
    ]);
  });

  describe("nativeRecordDefinitionIsExported()", () => {
    it("exported", () => {
      const definition = Type.nativeRecordDefinitionOf(nativeRecordFixture());
      assert.isTrue(Type.nativeRecordDefinitionIsExported(definition));
    });

    it("not exported", () => {
      const definition = Type.nativeRecordDefinitionOf(
        nativeRecordFixture(undefined, {isExported: false}),
      );

      assert.isFalse(Type.nativeRecordDefinitionIsExported(definition));
    });
  });

  it("nativeRecordFieldNames()", () => {
    assert.deepStrictEqual(Type.nativeRecordFieldNames(nativeRecordFixture()), [
      Type.atom("x"),
      Type.atom("y"),
    ]);
  });

  describe("nativeRecordGet()", () => {
    it("returns the value of each field", () => {
      const record = nativeRecordFixture();

      assert.deepStrictEqual(
        Type.nativeRecordGet(record, "x"),
        Type.integer(1),
      );

      assert.deepStrictEqual(
        Type.nativeRecordGet(record, "y"),
        Type.integer(2),
      );
    });

    it("returns undefined for a field the record doesn't have", () => {
      assert.isUndefined(Type.nativeRecordGet(nativeRecordFixture(), "z"));
    });
  });

  describe("nativeRecordIsExported()", () => {
    it("exported", () => {
      assert.isTrue(Type.nativeRecordIsExported(nativeRecordFixture()));
    });

    it("not exported", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assert.isFalse(Type.nativeRecordIsExported(record));
    });
  });

  it("nativeRecordModule()", () => {
    assert.deepStrictEqual(
      Type.nativeRecordModule(nativeRecordFixture()),
      Type.atom("nr"),
    );
  });

  it("nativeRecordName()", () => {
    assert.deepStrictEqual(
      Type.nativeRecordName(nativeRecordFixture()),
      Type.atom("point"),
    );
  });

  it("nativeRecordValues()", () => {
    assert.deepStrictEqual(Type.nativeRecordValues(nativeRecordFixture()), [
      Type.integer(1),
      Type.integer(2),
    ]);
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
    assert.strictEqual(Type.nil(), Type.atom("nil"));
  });

  describe("numberValue()", () => {
    it("orders an integer against a float", () => {
      const integer = Type.numberValue(Type.integer(1));
      const float = Type.numberValue(Type.float(1.5));

      assert.isTrue(integer < float);
      assert.isTrue(float > integer);
      assert.isFalse(integer >= float);
    });

    it("orders an integer against an equal float", () => {
      const integer = Type.numberValue(Type.integer(2));
      const float = Type.numberValue(Type.float(2.0));

      assert.isTrue(integer <= float);
      assert.isTrue(integer >= float);
    });

    it("orders an integer beyond 2^53 against a float", () => {
      const integer = Type.numberValue(Type.integer(2n ** 60n + 1n));
      const float = Type.numberValue(Type.float(2 ** 60));

      assert.isTrue(integer > float);
      assert.isFalse(integer <= float);
    });

    it("returns a number-backed integer itself", () => {
      assert.strictEqual(Type.numberValue(Type.integer(5)), 5);
    });

    it("returns a BigInt-backed integer itself", () => {
      assert.strictEqual(Type.numberValue(Type.integer(2n ** 60n)), 2n ** 60n);
    });

    it("returns a float's value", () => {
      assert.strictEqual(Type.numberValue(Type.float(1.5)), 1.5);
    });
  });

  describe("pid()", () => {
    beforeEach(() => {
      NodeTable.reset();
    });

    it("returns a boxed pid", () => {
      const result = Type.pid("my_node@my_host", [11, 222, 3]);

      const expected = {
        type: "pid",
        node: "my_node@my_host",
        segments: [11, 222, 3],
      };

      assert.deepStrictEqual(result, expected);
    });

    it("registers another node", () => {
      Type.pid("my_node@my_host", [11, 222, 3]);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), ["my_node@my_host"]);
    });

    it("doesn't register the client node", () => {
      Type.pid(NodeTable.CLIENT_NODE, [11, 222, 3]);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), []);
    });
  });

  describe("port()", () => {
    beforeEach(() => {
      NodeTable.reset();
    });

    it("returns a boxed port", () => {
      const result = Type.port("nonode@nohost", [11, 3]);

      const expected = {
        type: "port",
        node: "nonode@nohost",
        segments: [11, 3],
      };

      assert.deepStrictEqual(result, expected);
    });

    it("registers another node", () => {
      Type.port("my_node@my_host", [11, 3]);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), ["my_node@my_host"]);
    });

    it("doesn't register the client node", () => {
      Type.port(NodeTable.CLIENT_NODE, [11, 3]);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), []);
    });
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

  describe("reference()", () => {
    beforeEach(() => {
      NodeTable.reset();
    });

    it("returns a boxed reference", () => {
      const result = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [1, 2, 3],
      );

      const expected = {
        type: "reference",
        node: ERTS.nodeTable.CLIENT_NODE,
        creation: ERTS.nodeTable.clientCreation,
        idWords: [1, 2, 3],
      };

      assert.deepStrictEqual(result, expected);
    });

    it("registers another node", () => {
      Type.reference("my_node@my_host", 0, [1, 2, 3]);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), ["my_node@my_host"]);
    });

    it("doesn't register the client node", () => {
      Type.reference(
        NodeTable.CLIENT_NODE,
        NodeTable.clientCreation,
        [1, 2, 3],
      );

      assert.deepStrictEqual(NodeTable.getKnownNodes(), []);
    });
  });

  it("registerAtoms()", () => {
    const atom = sinon.spy(Type, "atom");

    try {
      Type.registerAtoms(["my_atom_1", "Elixir.MyModule"]);

      assert.deepStrictEqual(atom.args, [["my_atom_1"], ["Elixir.MyModule"]]);
    } finally {
      atom.restore();
    }
  });

  describe("sharedNativeRecordDefinition()", () => {
    const atoms = (...names) => names.map((name) => Type.atom(name));

    const build = (module, name, isExported, fieldNames) =>
      Type.sharedNativeRecordDefinition(
        Type.atom(module),
        Type.atom(name),
        isExported,
        atoms(...fieldNames),
      );

    it("returns a definition with the given parts", () => {
      assert.deepStrictEqual(
        build("my_mod", "my_rec", false, ["y", "x"]),
        Type.nativeRecordDefinition(
          Type.atom("my_mod"),
          Type.atom("my_rec"),
          false,
          atoms("y", "x"),
        ),
      );
    });

    it("returns the same definition for the same parts", () => {
      assert.strictEqual(
        build("my_mod", "my_rec", true, ["x", "y"]),
        build("my_mod", "my_rec", true, ["x", "y"]),
      );
    });

    it("returns another definition when any part differs", () => {
      const definitions = [
        build("my_mod", "my_rec", true, ["x", "y"]),
        build("other_mod", "my_rec", true, ["x", "y"]),
        build("my_mod", "other_rec", true, ["x", "y"]),
        build("my_mod", "my_rec", false, ["x", "y"]),
        build("my_mod", "my_rec", true, ["y", "x"]),
        build("my_mod", "my_rec", true, ["x"]),
        build("my_mod", "my_rec", true, []),
      ];

      assert.equal(new Set(definitions).size, definitions.length);
    });

    it("returns a definition, not a field name's node, after a failed build", () => {
      const module = Type.atom("my_mod");
      const name = Type.atom("my_failed_rec");

      assert.throws(() =>
        Type.sharedNativeRecordDefinition(module, name, true, [null]),
      );

      assert.deepStrictEqual(
        Type.sharedNativeRecordDefinition(module, name, true, []),
        Type.nativeRecordDefinition(module, name, true, []),
      );
    });
  });

  describe("significantIdWords()", () => {
    const refWithWords = (idWords) =>
      Type.reference("my_node@my_host", 1, idWords);

    it("returns the reference's own array when the last word isn't zero", () => {
      for (const idWords of [[5], [0, 5], [5, 0, 1]]) {
        const ref = refWithWords(idWords);

        assert.strictEqual(Type.significantIdWords(ref), ref.idWords);
      }
    });

    it("cuts the zeros at the end", () => {
      assert.deepStrictEqual(
        Type.significantIdWords(refWithWords([5, 0])),
        [5],
      );

      assert.deepStrictEqual(
        Type.significantIdWords(refWithWords([0, 5, 0, 0])),
        [0, 5],
      );
    });

    it("returns no words when all of them are zero", () => {
      assert.deepStrictEqual(Type.significantIdWords(refWithWords([0])), []);
      assert.deepStrictEqual(Type.significantIdWords(refWithWords([0, 0])), []);
    });

    it("doesn't change the reference", () => {
      const ref = refWithWords([5, 0, 0]);
      Type.significantIdWords(ref);

      assert.deepStrictEqual(ref.idWords, [5, 0, 0]);
    });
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

    const expected = Type.map([
      [Type.atom("b"), Type.integer(2)],
      [Type.atom("__struct__"), Type.atom("Elixir.Aaa.Bbb")],
      [Type.atom("a"), Type.integer(1)],
    ]);

    assert.deepStrictEqual(result, expected);
  });

  describe("taskStruct()", () => {
    const mfa = Type.tuple([
      Type.alias("MyModule"),
      Type.atom("my_fun"),
      Type.integer(1),
    ]);

    const owner = Type.pid(NodeTable.CLIENT_NODE, [
      1,
      0,
      NodeTable.clientCreation,
    ]);
    const ref = Type.reference(
      NodeTable.CLIENT_NODE,
      NodeTable.clientCreation,
      [3, 2, 1],
    );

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

      assert.strictEqual(result, data);
    });

    it("empty", () => {
      const result = Type.tuple();

      assert.deepStrictEqual(result, []);
    });
  });

  describe("tupleGet()", () => {
    it("first element", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("a")]);
      assert.deepStrictEqual(Type.tupleGet(tuple, 0), Type.integer(1));
    });

    it("last element", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("a")]);
      assert.deepStrictEqual(Type.tupleGet(tuple, 1), Type.atom("a"));
    });
  });

  describe("tupleSetInPlace()", () => {
    it("sets the element in the given tuple", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("a")]);
      const result = Type.tupleSetInPlace(tuple, 1, Type.atom("b"));

      assert.isUndefined(result);

      assert.deepStrictEqual(
        tuple,
        Type.tuple([Type.integer(1), Type.atom("b")]),
      );
    });
  });

  describe("tupleSize()", () => {
    it("empty tuple", () => {
      assert.equal(Type.tupleSize(Type.tuple()), 0);
    });

    it("non-empty tuple", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("a")]);
      assert.equal(Type.tupleSize(tuple), 2);
    });
  });

  describe("tupleToArray()", () => {
    it("empty tuple", () => {
      assert.deepStrictEqual(Type.tupleToArray(Type.tuple()), []);
    });

    it("non-empty tuple", () => {
      const tuple = Type.tuple([Type.integer(1), Type.atom("a")]);

      assert.deepStrictEqual(Type.tupleToArray(tuple), [
        Type.integer(1),
        Type.atom("a"),
      ]);
    });
  });

  describe("typeOf()", () => {
    it("anonymous function", () => {
      const term = clauseFunFixture(1, [], contextFixture());

      assert.equal(Type.typeOf(term), "anonymous_function");
    });

    it("atom", () => {
      assert.equal(Type.typeOf(Type.atom("abc")), "atom");
    });

    it("bitstring", () => {
      assert.equal(Type.typeOf(Type.bitstring("abc")), "bitstring");
    });

    it("float", () => {
      assert.equal(Type.typeOf(Type.float(1.5)), "float");
    });

    it("integer", () => {
      assert.equal(Type.typeOf(Type.integer(1)), "integer");
    });

    it("integer past 2^53", () => {
      assert.equal(Type.typeOf(Type.integer(2n ** 60n)), "integer");
    });

    it("list", () => {
      assert.equal(Type.typeOf(Type.list([Type.integer(1)])), "list");
    });

    it("map", () => {
      assert.equal(Type.typeOf(Type.map()), "map");
    });

    it("native record", () => {
      assert.equal(Type.typeOf(nativeRecordFixture()), "native_record");
    });

    it("pid", () => {
      const term = Type.pid("my_node@my_host", [0, 11, 222]);
      assert.equal(Type.typeOf(term), "pid");
    });

    it("port", () => {
      const term = Type.port("nonode@nohost", [0, 11]);
      assert.equal(Type.typeOf(term), "port");
    });

    it("reference", () => {
      const term = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [1, 2, 3],
      );
      assert.equal(Type.typeOf(term), "reference");
    });

    it("empty tuple", () => {
      assert.equal(Type.typeOf(Type.tuple()), "tuple");
    });

    it("tuple", () => {
      assert.equal(Type.typeOf(Type.tuple([Type.integer(1)])), "tuple");
    });

    it("null", () => {
      assert.isUndefined(Type.typeOf(null));
    });

    it("undefined", () => {
      assert.isUndefined(Type.typeOf(undefined));
    });

    it("JS string", () => {
      assert.isUndefined(Type.typeOf("atom"));
    });

    it("non-integer JS number", () => {
      assert.isUndefined(Type.typeOf(1.5));
    });

    it("JS number past 2^53", () => {
      assert.isUndefined(Type.typeOf(2 ** 60));
    });

    it("BigInt inside the safe range", () => {
      assert.isUndefined(Type.typeOf(5n));
    });

    it("NaN", () => {
      assert.isUndefined(Type.typeOf(NaN));
    });

    it("Infinity", () => {
      assert.isUndefined(Type.typeOf(Infinity));
    });

    it("plain JS array is a tuple", () => {
      assert.equal(Type.typeOf([Type.atom("abc")]), "tuple");
    });

    it("plain object", () => {
      assert.isUndefined(Type.typeOf({a: 1}));
    });

    it("pattern node", () => {
      assert.isUndefined(Type.typeOf(Type.variablePattern("x")));
    });
  });

  it("variablePattern()", () => {
    const result = Type.variablePattern("test");
    const expected = {type: "variable_pattern", name: "test"};

    assert.deepStrictEqual(result, expected);
  });

  it("visitMapNodes()", () => {
    const map = Type.map(
      Array.from({length: 33}, (_item, i) => [
        Type.integer(i),
        Type.integer(i * 10),
      ]),
    );

    const nodes = [];
    const entries = [];

    Type.visitMapNodes(
      map,
      (node) => nodes.push(node) > 0,
      (_leaf, key, value) => entries.push([key, value]),
    );

    assert.strictEqual(nodes[0], map.data.root);
    assert.deepStrictEqual(entries, Type.mapEntries(map));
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
