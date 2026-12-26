"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  collectGarbage,
  contextFixture,
  DEEP_NESTING,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  resetNodeTable,
  sinon,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import Erlang_Maps from "../../assets/js/erlang/maps.mjs";
import Erlang_Re from "../../assets/js/erlang/re.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

const deserialize = Deserializer.deserialize;
const serialize = Serializer.serialize;

function testNestedBitstringDeserialization(
  nestedTerm,
  destination = "server",
) {
  const term = {x: nestedTerm};
  const serialized = serialize(term, destination);
  const deserialized = deserialize(serialized);

  assert.equal(typeof deserialized, "object");
  assert.deepStrictEqual(Object.keys(deserialized), ["x"]);
  assert.isTrue(Type.isBitstring(deserialized.x));
  assert.isTrue(Interpreter.isStrictlyEqual(deserialized.x, term.x));
}

function testNestedDeserialization(
  nestedTerm,
  destination = "server",
  expectedNestedTerm = null,
) {
  const term = {x: nestedTerm};
  const serialized = serialize(term, destination);
  const deserialized = deserialize(serialized);

  let expected;

  if (expectedNestedTerm === null) {
    expected = term;
  } else {
    expected = {x: expectedNestedTerm};
  }

  assert.deepStrictEqual(deserialized, expected);
}

function testTopLevelBitstringDeserialization(term, destination = "server") {
  const serialized = serialize(term, destination);
  const deserialized = deserialize(serialized);

  assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));
}

function testTopLevelDeserialization(
  term,
  destination = "server",
  expected = null,
) {
  const serialized = serialize(term, destination);
  const deserialized = deserialize(serialized);

  if (expected === null) {
    expected = term;
  }

  assert.deepStrictEqual(deserialized, expected);
}

describe("Deserializer", () => {
  describe("deserialize()", () => {
    describe("boxed terms", () => {
      describe("atom", () => {
        const term = Type.atom("abc");

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("bitstring", () => {
        describe("empty", () => {
          const term = Type.bitstring("");

          it("top-level", () => {
            testTopLevelBitstringDeserialization(term);
          });

          it("nested", () => {
            testNestedBitstringDeserialization(term);
          });
        });

        describe("single-byte", () => {
          describe("without leftover bits", () => {
            const term = Type.bitstring("a");

            it("top-level", () => {
              testTopLevelBitstringDeserialization(term);
            });

            it("nested", () => {
              testNestedBitstringDeserialization(term);
            });
          });

          describe("with leftover bits", () => {
            const term = Type.bitstring([1, 0, 1, 0]);

            it("top-level", () => {
              testTopLevelBitstringDeserialization(term);
            });

            it("nested", () => {
              testNestedBitstringDeserialization(term);
            });
          });
        });

        describe("multiple-byte", () => {
          describe("without leftover bits", () => {
            const term = Type.bitstring("Hologram");

            it("top-level", () => {
              testTopLevelBitstringDeserialization(term);
            });

            it("nested", () => {
              testNestedBitstringDeserialization(term);
            });
          });

          describe("with leftover bits", () => {
            const term = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0]);

            it("top-level", () => {
              testTopLevelBitstringDeserialization(term);
            });

            it("nested", () => {
              testNestedBitstringDeserialization(term);
            });
          });
        });
      });

      describe("float", () => {
        describe("encoded as float", () => {
          const term = Type.float(1.23);

          it("top-level", () => {
            testTopLevelDeserialization(term);
          });

          it("nested", () => {
            testNestedDeserialization(term);
          });
        });

        describe("encoded as integer", () => {
          const term = Type.float(123);

          it("top-level", () => {
            testTopLevelDeserialization(term);
          });

          it("nested", () => {
            testNestedDeserialization(term);
          });
        });

        describe("negative zero", () => {
          const term = Type.float(-0);

          it("top-level", () => {
            testTopLevelDeserialization(term);
          });

          it("nested", () => {
            testNestedDeserialization(term);
          });
        });
      });

      describe("function", () => {
        beforeEach(() => {
          ERTS.funSequence.reset();
        });

        const context = contextFixture({
          module: Type.alias("MyModule"),
          vars: {x: Type.integer(10), y: Type.integer(20)},
        });

        // The context the capture had when it was serialized is not what comes back: the
        // deserialized capture gets the one :erlang.make_fun/3 gives.
        describe("capture", () => {
          const assertCapture = (
            deserialized,
            capturedModule,
            capturedFunction,
          ) => {
            assert.equal(deserialized.capturedModule, capturedModule);
            assert.equal(deserialized.capturedFunction, capturedFunction);
            assert.equal(deserialized.arity, 1);

            assert.deepStrictEqual(
              deserialized.context,
              Interpreter.buildContext(),
            );

            const callResult = Interpreter.callAnonymousFunction(deserialized, [
              Type.list([Type.integer(2), Type.integer(1)]),
            ]);

            assert.deepStrictEqual(
              callResult,
              Type.list([Type.integer(1), Type.integer(2)]),
            );
          };

          const elixirTerm = Type.functionCapture(
            "Enum",
            "reverse",
            1,
            context,
          );

          const erlangTerm = Type.functionCapture(":lists", "sort", 1, context);

          it("Elixir module, top-level", () => {
            const deserialized = deserialize(serialize(elixirTerm, "server"));
            assertCapture(deserialized, "Enum", "reverse");
          });

          it("Elixir module, nested", () => {
            const deserialized = deserialize(
              serialize({x: elixirTerm}, "server"),
            );

            assertCapture(deserialized.x, "Enum", "reverse");
          });

          it("Erlang module, top-level", () => {
            const deserialized = deserialize(serialize(erlangTerm, "server"));
            assertCapture(deserialized, ":lists", "sort");
          });

          it("Erlang module, nested", () => {
            const deserialized = deserialize(
              serialize({x: erlangTerm}, "server"),
            );

            assertCapture(deserialized.x, ":lists", "sort");
          });

          describe("client destination", () => {
            const buildCapture = () =>
              Interpreter.buildFunctionCapture(
                Type.atom("erlang"),
                Type.atom("abs"),
                1,
              );

            const assertRestored = (restored) => {
              assert.isTrue(
                Interpreter.isStrictlyEqual(restored, buildCapture()),
              );

              assert.deepStrictEqual(
                Interpreter.callAnonymousFunction(restored, [Type.integer(-5)]),
                Type.integer(5),
              );
            };

            const restore = (term) => deserialize(serialize(term, "client"));

            it("top-level", () => {
              assertRestored(restore(buildCapture()));
            });

            it("in a list", () => {
              const restored = restore(Type.list([buildCapture()]));

              assertRestored(Type.listToArray(restored)[0]);
            });

            it("in a map, as a key and as a value", () => {
              const restored = restore(
                Type.map([
                  [Type.atom("a"), buildCapture()],
                  [buildCapture(), Type.integer(1)],
                ]),
              );

              assertRestored(Type.mapGet(restored, Type.atom("a")));

              assert.deepStrictEqual(
                Type.mapGet(restored, buildCapture()),
                Type.integer(1),
              );
            });
          });
        });

        describe("non-capture", () => {
          const term = Type.anonymousFunction(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("a")],
                guards: [
                  (context) => Erlang["/=/2"](context.vars.a, Type.integer(1)),
                ],
                // prettier-ignore
                body: (context) => { return Type.list([Type.atom("m"), context.vars.a, context.vars.x]) },
              },
              {
                params: (_context) => [Type.variablePattern("a")],
                guards: [
                  (context) => Erlang["/=/2"](context.vars.a, Type.integer(2)),
                ],
                // prettier-ignore
                body: (context) => { return Type.list([Type.atom("n"), context.vars.a, context.vars.y]) },
              },
            ],
            context,
          );

          it("top-level", () => {
            const serialized = serialize(term, "client");
            const base = ERTS.funSequence.current();
            const deserialized = deserialize(serialized);

            assert.deepStrictEqual(deserialized, {
              ...term,
              clauses: deserialized.clauses,
              uniq: base + term.uniq,
            });

            assert.equal(deserialized.clauses.length, 2);

            assert.isFunction(deserialized.clauses[0].params);
            assert.isFunction(deserialized.clauses[0].guards[0]);
            assert.isFunction(deserialized.clauses[0].body);

            assert.isFunction(deserialized.clauses[1].params);
            assert.isFunction(deserialized.clauses[1].guards[0]);
            assert.isFunction(deserialized.clauses[1].body);

            const callResult = Interpreter.callAnonymousFunction(deserialized, [
              Type.integer(1),
            ]);

            const expectedCallResult = Type.list([
              Type.atom("n"),
              Type.integer(1),
              Type.integer(20),
            ]);

            assert.deepStrictEqual(callResult, expectedCallResult);
          });

          it("nested", () => {
            const nestedTerm = {t: term};
            const serialized = serialize(nestedTerm, "client");
            const base = ERTS.funSequence.current();
            const deserialized = deserialize(serialized);

            assert.deepStrictEqual(deserialized, {
              t: {
                ...term,
                clauses: deserialized.t.clauses,
                uniq: base + term.uniq,
              },
            });

            assert.equal(deserialized.t.clauses.length, 2);

            assert.isFunction(deserialized.t.clauses[0].params);
            assert.isFunction(deserialized.t.clauses[0].guards[0]);
            assert.isFunction(deserialized.t.clauses[0].body);

            assert.isFunction(deserialized.t.clauses[1].params);
            assert.isFunction(deserialized.t.clauses[1].guards[0]);
            assert.isFunction(deserialized.t.clauses[1].body);

            const callResult = Interpreter.callAnonymousFunction(
              deserialized.t,
              [Type.integer(1)],
            );

            const expectedCallResult = Type.list([
              Type.atom("n"),
              Type.integer(1),
              Type.integer(20),
            ]);

            assert.deepStrictEqual(callResult, expectedCallResult);
          });

          // A page load starts the fun sequence over, so a fun restored from a snapshot saved by
          // an earlier page load must not share its uniq with a fun made after the restore.
          describe("restored after a page load", () => {
            const buildClosure = () =>
              Type.anonymousFunction(
                0,
                [
                  {
                    params: (_context) => [],
                    guards: [],
                    body: (_context) => Type.atom("ok"),
                  },
                ],
                context,
              );

            // Starts the fun sequence over, as a page load does, and reads the serialized value.
            const restore = (serialized) => {
              ERTS.funSequence.reset();
              return deserialize(serialized);
            };

            const assertDistinct = (restored, made) => {
              assert.notEqual(restored.uniq, made.uniq);
              assert.notEqual(Interpreter.compareTerms(restored, made), 0);

              const map = Type.map([
                [restored, Type.integer(1)],
                [made, Type.integer(2)],
              ]);

              assert.equal(Type.mapSize(map), 2);
            };

            it("top-level", () => {
              const restored = restore(serialize(buildClosure(), "client"));
              const made = buildClosure();

              assertDistinct(restored, made);
            });

            it("map key", () => {
              const fun = buildClosure();
              const term = Type.map([[fun, Type.atom("restored")]]);

              const restoredMap = restore(serialize(term, "client"));
              const [restored] = Type.mapKeys(restoredMap);
              const made = buildClosure();

              assertDistinct(restored, made);

              const map = Type.mapPut(restoredMap, made, Type.atom("made"));

              assert.equal(Type.mapSize(map), 2);

              assert.deepStrictEqual(
                Type.mapGet(map, restored),
                Type.atom("restored"),
              );
            });

            it("keeps the order of the restored funs", () => {
              const f = buildClosure();
              const g = buildClosure();

              const [restoredG, restoredF] = restore(
                serialize([g, f], "client"),
              );

              assert.equal(Interpreter.compareTerms(restoredF, restoredG), -1);
            });

            it("orders a fun made after the restore after every restored one", () => {
              const f = buildClosure();
              const g = buildClosure();

              const restoredFuns = restore(serialize([g, f], "client"));
              const made = buildClosure();

              for (const restored of restoredFuns) {
                assert.equal(Interpreter.compareTerms(restored, made), -1);
              }
            });

            it("restores copies of one fun as one fun", () => {
              const fun = buildClosure();
              const term = [fun, Type.map([[fun, Type.atom("value")]])];

              const [restored, restoredMap] = restore(
                serialize(term, "client"),
              );

              const [restoredKey] = Type.mapKeys(restoredMap);

              assert.strictEqual(restoredKey, restored);

              assert.deepStrictEqual(
                Type.mapGet(restoredMap, restored),
                Type.atom("value"),
              );
            });
          });
        });
      });

      describe("compiled function", () => {
        beforeEach(() => {
          ERTS.funSequence.reset();
        });

        // The lambda registry can't be emptied, so each test uses a module of its own.
        let moduleCounter = 0;

        const uniqueModule = () =>
          `deserializer_test_module_${++moduleCounter}`;

        // Registers a lambda of the module that returns its arg and env values in a tuple.
        const defineLambda = (module, index = 0) =>
          Interpreter.defineCompiledLambda(
            module,
            `-my_fun/0-fun-${index}-`,
            3,
            index,
            12345,
            (...args) => Type.tuple(args),
          );

        // A compiled fun of arity 1 of a registered lambda, made the way make_fun3 makes one.
        const buildFun = (
          module,
          env = [
            Type.tuple([Type.atom("a"), Type.integer(1)]),
            Type.integer(2),
          ],
          index = 0,
        ) =>
          Type.compiledFunction(
            Type.atom(module),
            `-my_fun/0-fun-${index}-`,
            1,
            index,
            12345,
            env,
            Interpreter.compiledLambda(module, index, 12345).lambda,
          );

        const expectedCallResult = Type.tuple([
          Type.atom("x"),
          Type.tuple([Type.atom("a"), Type.integer(1)]),
          Type.integer(2),
        ]);

        // Starts the fun sequence over, as a page load does, and reads the saved term.
        const restore = (term) => {
          const serialized = serialize(term, "client");
          ERTS.funSequence.reset();

          return deserialize(serialized);
        };

        it("is called with its env after a restore", () => {
          const module = uniqueModule();
          defineLambda(module);

          const restored = restore(buildFun(module));

          assert.deepStrictEqual(
            Interpreter.callAnonymousFunction(restored, [Type.atom("x")]),
            expectedCallResult,
          );
        });

        it("keeps its module, name, arity, index, old uniq, env and lambda", () => {
          const module = uniqueModule();
          defineLambda(module);

          const fun = buildFun(module);
          const restored = restore(fun);

          assert.deepStrictEqual(restored, {...fun, uniq: restored.uniq});
          assert.strictEqual(restored.context.module, fun.context.module);
          assert.strictEqual(restored.lambda, fun.lambda);
        });

        it("keeps its new uniq", () => {
          const module = uniqueModule();
          defineLambda(module);

          const fun = Type.compiledFunction(
            Type.atom(module),
            "-my_fun/0-fun-0-",
            1,
            0,
            12345,
            [Type.integer(2), Type.integer(3)],
            Interpreter.compiledLambda(module, 0, 12345).lambda,
            // An MD5 isn't valid UTF-8 text.
            Bitstring.fromHex("6f782c8f0bc1a9fed353938ef31ddc31", 0),
          );

          const restored = restore(fun);

          assert.deepStrictEqual(
            Bitstring.toBytes(restored.newUniq),
            Bitstring.toBytes(fun.newUniq),
          );
        });

        it("keeps the old index of a fun whose code the page doesn't hold", () => {
          const fun = Type.compiledFunction(
            Type.atom(uniqueModule()),
            null,
            1,
            3,
            12345,
            [],
            Interpreter.PENDING_LAMBDA,
            null,
            9,
          );

          assert.strictEqual(restore(fun).oldIndex, 9);
        });

        it("gets a null old index from a payload written without one", () => {
          const restored = deserialize(
            `[4,{"t":"cf","m":"a${uniqueModule()}","n":null,"a":1,"i":3,"o":12345,"u":1,"e":[]}]`,
          );

          assert.isNull(restored.oldIndex);
        });

        it("gets a null new uniq from a payload written without one", () => {
          const module = uniqueModule();
          defineLambda(module);

          const restored = deserialize(
            `[4,{"t":"cf","m":"a${module}","n":"j-my_fun/0-fun-0-","a":3,"i":0,"o":12345,"u":1,"e":["i2","i3"]}]`,
          );

          assert.isNull(restored.newUniq);

          assert.deepStrictEqual(
            Interpreter.callAnonymousFunction(restored, [Type.atom("x")]),
            Type.tuple([Type.atom("x"), Type.integer(2), Type.integer(3)]),
          );
        });

        it("is equal to the fun before the save and found as its map key", () => {
          const module = uniqueModule();
          defineLambda(module);

          const fun = buildFun(module);
          const restored = restore(fun);

          assert.isTrue(Interpreter.isStrictlyEqual(restored, fun));
          assert.equal(Interpreter.compareTerms(restored, fun), 0);

          const map = Type.map([[fun, Type.atom("value")]]);

          assert.deepStrictEqual(
            Type.mapGet(map, restored),
            Type.atom("value"),
          );
        });

        it("gets the saved uniq added to the sequence's current value", () => {
          const module = uniqueModule();
          defineLambda(module);

          const fun = buildFun(module);
          const serialized = serialize(fun, "client");

          ERTS.funSequence.advanceTo(100);

          const restored = deserialize(serialized);

          assert.equal(restored.uniq, 100 + fun.uniq);
          assert.equal(ERTS.funSequence.current(), 100 + fun.uniq);
        });

        it("orders a fun made after the restore after the restored one", () => {
          const module = uniqueModule();
          defineLambda(module);

          const restored = restore(buildFun(module));
          const made = buildFun(module);

          assert.isTrue(made.uniq > restored.uniq);
        });

        it("restores copies of one fun as one fun", () => {
          const module = uniqueModule();
          defineLambda(module);

          const fun = buildFun(module);
          const [restored1, restored2] = restore([fun, fun]);

          assert.strictEqual(restored1, restored2);
        });

        it("restores a copy inside another fun's env as that fun", () => {
          const module = uniqueModule();
          defineLambda(module, 0);
          defineLambda(module, 1);

          const inner = buildFun(module, [], 1);
          const outer = buildFun(module, [inner, Type.integer(2)], 0);
          const [restoredInner, restoredOuter] = restore([inner, outer]);

          assert.strictEqual(restoredOuter.env[0], restoredInner);
        });

        it("gets a pending lambda when its lambda isn't registered, and runs once it is", () => {
          const module = uniqueModule();

          const pending = Type.compiledFunction(
            Type.atom(module),
            "-my_fun/0-fun-0-",
            1,
            0,
            12345,
            [Type.tuple([Type.atom("a"), Type.integer(1)]), Type.integer(2)],
            Interpreter.PENDING_LAMBDA,
          );

          const restored = restore(pending);

          assert.strictEqual(restored.lambda, Interpreter.PENDING_LAMBDA);
          assert.isFalse(Object.isFrozen(restored));

          defineLambda(module);

          assert.deepStrictEqual(
            Interpreter.callAnonymousFunction(restored, [Type.atom("x")]),
            expectedCallResult,
          );
        });

        it("keeps a null name while its lambda is pending, and gets the name once it is registered", () => {
          const module = uniqueModule();

          const pending = Type.compiledFunction(
            Type.atom(module),
            null,
            1,
            0,
            12345,
            [Type.integer(2), Type.integer(3)],
            Interpreter.PENDING_LAMBDA,
          );

          const restored = restore(pending);

          assert.isNull(restored.name);
          assert.strictEqual(restored.lambda, Interpreter.PENDING_LAMBDA);

          defineLambda(module);

          assert.deepStrictEqual(
            Interpreter.callAnonymousFunction(restored, [Type.atom("x")]),
            Type.tuple([Type.atom("x"), Type.integer(2), Type.integer(3)]),
          );

          assert.equal(restored.name, "-my_fun/0-fun-0-");
        });

        it("finds its lambda by its new uniq", () => {
          const module = uniqueModule();
          const newUniq = Bitstring.fromHex(
            "6f782c8f0bc1a9fed353938ef31ddc31",
            0,
          );
          const lambda = (...args) => Type.tuple(args);

          Interpreter.defineCompiledLambda(
            module,
            "-my_fun/0-fun-0-",
            3,
            0,
            12345,
            lambda,
            newUniq,
          );

          const pending = Type.compiledFunction(
            Type.atom(module),
            null,
            1,
            0,
            12345,
            [Type.integer(2), Type.integer(3)],
            Interpreter.PENDING_LAMBDA,
            newUniq,
          );

          const restored = restore(pending);

          assert.strictEqual(restored.lambda, lambda);
          assert.equal(restored.name, "-my_fun/0-fun-0-");
        });

        it("can be saved again while its lambda is pending", () => {
          const module = uniqueModule();

          const pending = Type.compiledFunction(
            Type.atom(module),
            "-my_fun/0-fun-0-",
            1,
            0,
            12345,
            [Type.integer(2)],
            Interpreter.PENDING_LAMBDA,
          );

          const restored = restore(restore(pending));

          assert.strictEqual(restored.lambda, Interpreter.PENDING_LAMBDA);
          assert.isTrue(Interpreter.isStrictlyEqual(restored, pending));
          assert.equal(restored.arity, 1);
          assert.deepStrictEqual(restored.env, [Type.integer(2)]);
        });
      });

      describe("integer", () => {
        const term = Type.integer(90071992547409919007199254740991n);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("list", () => {
        const term = Type.list([Type.integer(1), Type.float(2.34)]);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("list, improper", () => {
        const term = Type.improperList([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
        ]);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("map", () => {
        const term = Type.map([
          [Type.atom("x"), Type.integer(1)],
          [Type.atom("y"), Type.float(2.34)],
        ]);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("native record", () => {
        const term = nativeRecordFixture(
          [Type.bitstring("b"), Type.integer(1)],
          {isExported: false, fieldNames: ["y", "x"]},
        );

        for (const destination of ["server", "client"]) {
          it(`top-level, to the ${destination}`, () => {
            const deserialized = deserialize(serialize(term, destination));

            assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));
          });

          it(`in a record, to the ${destination}`, () => {
            const outer = nativeRecordFixture([term], {
              name: "line",
              fieldNames: ["from"],
            });

            const deserialized = deserialize(serialize(outer, destination));

            assert.isTrue(Interpreter.isStrictlyEqual(deserialized, outer));
          });
        }
      });

      describe("pid", () => {
        describe("of a server node", () => {
          const term = Type.pid('my_node@my_"host', [11, 222, 3]);

          it("top-level", () => {
            testTopLevelDeserialization(term);
          });

          it("nested", () => {
            testNestedDeserialization(term);
          });

          it("client destination", () => {
            testTopLevelDeserialization(term, "client");
          });
        });

        it("of the client node, client destination", () => {
          const term = Type.pid(NodeTable.CLIENT_NODE, [
            11,
            222,
            NodeTable.clientCreation,
          ]);

          testTopLevelDeserialization(term, "client");
        });

        it("refuses text with an origin part", () => {
          const serialized = `[4,"pmy_node@my_host${Serializer.DELIMITER}0,11,222${Serializer.DELIMITER}server"]`;

          assert.throw(
            () => deserialize(serialized),
            HologramRuntimeError,
            `can't deserialize pid: expected node and segments, got: my_node@my_host${Serializer.DELIMITER}0,11,222${Serializer.DELIMITER}server`,
          );
        });
      });

      describe("port", () => {
        describe("of a server node", () => {
          const term = Type.port('my_node@my_"host', [11, 3]);

          it("top-level", () => {
            testTopLevelDeserialization(term);
          });

          it("nested", () => {
            testNestedDeserialization(term);
          });

          it("client destination", () => {
            testTopLevelDeserialization(term, "client");
          });
        });

        it("with an id over 2^53", () => {
          const term = Type.port("my_node@my_host", [9007199254740993n, 3]);

          testTopLevelDeserialization(term, "client");
        });

        it("of the client node, client destination", () => {
          const term = Type.port(NodeTable.CLIENT_NODE, [
            11,
            NodeTable.clientCreation,
          ]);

          testTopLevelDeserialization(term, "client");
        });

        it("refuses text with an origin part", () => {
          const serialized = `[4,"omy_node@my_host${Serializer.DELIMITER}0,11${Serializer.DELIMITER}server"]`;

          assert.throw(
            () => deserialize(serialized),
            HologramRuntimeError,
            `can't deserialize port: expected node and segments, got: my_node@my_host${Serializer.DELIMITER}0,11${Serializer.DELIMITER}server`,
          );
        });
      });

      describe("reference", () => {
        const term = Type.reference('my_node@my_"host', 0, [3, 2, 1]);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });

        it("gives the original object for the reference of an ETS table", () => {
          const ref = ERTS.etsTables.create({
            heir: null,
            isNamed: false,
            keypos: 1,
            name: Type.atom("my_table"),
            protection: "protected",
            type: "set",
          }).id;

          const otherRef = ERTS.uniqueReference();

          try {
            assert.strictEqual(deserialize(serialize(ref, "client")), ref);

            ERTS.etsTables.delete(ERTS.etsTables.find(ref, "write"));
            assert.strictEqual(deserialize(serialize(ref, "client")), ref);

            const result = deserialize(serialize(otherRef, "client"));
            assert.deepStrictEqual(result, otherRef);
            assert.notStrictEqual(result, otherRef);
          } finally {
            ERTS.etsTables.reset();
          }
        });

        it("keeps the native object after the first reference is gone", async () => {
          const object = {a: 1};

          const copy = (() =>
            deserialize(serialize(ERTS.registerNativeObject(object))))();

          await collectGarbage();

          assert.strictEqual(ERTS.nativeObjectRegistry.get(copy), object);
        });

        it("doesn't keep the references it read", async () => {
          ERTS.nativeObjectRegistry.clear();

          (() => {
            deserialize(serialize(ERTS.registerNativeObject({a: 1})));
          })();

          await collectGarbage();

          assert.equal(ERTS.nativeObjectRegistry.size, 0);
        });
      });

      describe("Regex struct", () => {
        const buildRef = (seed) =>
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [seed, 2, 3],
          );

        const buildRegexStruct = (rePattern, source, opts) =>
          Type.map([
            [Type.atom("__struct__"), Type.atom("Elixir.Regex")],
            [Type.atom("opts"), opts],
            [Type.atom("re_pattern"), rePattern],
            [Type.atom("source"), Type.bitstring(source)],
          ]);

        const buildRePattern = (ref) =>
          Type.tuple([
            Type.atom("re_pattern"),
            Type.integer(1),
            Type.integer(0),
            Type.integer(0),
            ref,
          ]);

        // The parsed form of a(b+)
        const AB_PLUS = [0, ["a", [26, 1, null, [2, 1, null, 0, "b"]]]];

        // The struct with its parsed pattern, the way the server sends one
        const serializeParsed = (term, parsed) => {
          const [version, data] = JSON.parse(serialize(term));

          return JSON.stringify([version, {...data, p: parsed}]);
        };

        it("deserializes to the sent struct", () => {
          const ref = buildRef(101);

          const term = buildRegexStruct(
            buildRePattern(ref),
            "a(b+)",
            Type.list(),
          );

          const deserialized = deserialize(serializeParsed(term, AB_PLUS));

          assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));
        });

        it("registers the pattern under the incoming ref", () => {
          const ref = buildRef(102);

          const term = buildRegexStruct(
            buildRePattern(ref),
            "a(b+)",
            Type.list(),
          );

          deserialize(serializeParsed(term, AB_PLUS));

          const registryEntry = ERTS.regexPatternRegistry.get(ref);

          assert.isNotNull(registryEntry);
          assert.equal(registryEntry.captureCount, 1);
        });

        describe("sent without its parsed pattern", () => {
          const sendRegex = (ref, source, opts) =>
            deserialize(
              serialize(buildRegexStruct(buildRePattern(ref), source, opts)),
            );

          const run = (subject, ref) =>
            Erlang_Re["run/3"](
              Type.bitstring(subject),
              buildRePattern(ref),
              Type.list(),
            );

          const withoutCompiler = (fun) => {
            const originalCompiler = ERTS.regexCompiler;
            ERTS.regexCompiler = null;

            try {
              fun();
            } finally {
              ERTS.regexCompiler = originalCompiler;
            }
          };

          const assertMissingCompiler = (fun) =>
            assert.throws(
              fun,
              HologramRuntimeError,
              "The regex compiler is not loaded",
            );

          const expectedMatch = Type.tuple([
            Type.atom("match"),
            Type.list([
              Type.tuple([Type.integer(0), Type.integer(3)]),
              Type.tuple([Type.integer(1), Type.integer(2)]),
            ]),
          ]);

          it("compiles its source and options when it first runs", () => {
            const ref = buildRef(108);
            const buildSpy = sinon.spy(ERTS.regex, "entryFromSource");

            try {
              sendRegex(ref, "a(b+)", Type.list([Type.atom("caseless")]));
              sinon.assert.notCalled(buildSpy);

              assert.deepEqual(run("ABBC", ref), expectedMatch);
              assert.deepEqual(run("ABBC", ref), expectedMatch);
              sinon.assert.calledOnce(buildSpy);
            } finally {
              buildSpy.restore();
            }
          });

          it("raises when it runs with no regex compiler loaded", () => {
            const ref = buildRef(110);

            withoutCompiler(() => {
              sendRegex(ref, "a(b+)", Type.list());
              assertMissingCompiler(() => run("abbc", ref));
            });
          });

          it("raises like an unknown pattern when its source doesn't compile", () => {
            const ref = buildRef(115);
            const regex = sendRegex(ref, "a(", Type.list());

            assertBoxedError(
              () => run("abbc", ref),
              "ArgumentError",
              buildArgumentErrorMsg(
                2,
                "neither an iodata term nor a compiled regular expression",
              ),
            );

            assert.isUndefined(JSON.parse(serialize(regex, "client"))[1].p);
          });

          it("runs with no regex compiler loaded once its parsed pattern arrives", () => {
            const ref = buildRef(116);
            const regex = sendRegex(ref, "a(b+)", Type.list());

            deserialize(serializeParsed(regex, AB_PLUS));

            withoutCompiler(() =>
              assert.deepEqual(run("abbc", ref), expectedMatch),
            );
          });

          it("runs when its parsed pattern arrives after its source didn't compile", () => {
            const ref = buildRef(117);

            sendRegex(ref, "a(", Type.list());
            assert.isNull(ERTS.regexPatternRegistry.get(ref));

            deserialize(
              serializeParsed(
                buildRegexStruct(buildRePattern(ref), "a(b+)", Type.list()),
                AB_PLUS,
              ),
            );

            assert.deepEqual(run("abbc", ref), expectedMatch);
          });

          it("runs once the regex compiler is loaded", () => {
            const ref = buildRef(111);

            withoutCompiler(() => {
              sendRegex(ref, "a(b+)", Type.list());
              assertMissingCompiler(() => run("abbc", ref));
            });

            assert.deepEqual(run("abbc", ref), expectedMatch);
          });

          it("keeps that form in a page snapshot taken before it runs", () => {
            const ref = buildRef(112);

            withoutCompiler(() => {
              const regex = sendRegex(ref, "a(b+)", Type.list());
              const serialized = serialize(regex, "client");

              ERTS.regexPatternRegistry.clear();

              const restored = deserialize(serialized);
              assert.isTrue(Interpreter.isStrictlyEqual(restored, regex));
            });

            assert.deepEqual(run("abbc", ref), expectedMatch);
          });

          it("has its parsed pattern in a page snapshot taken after it runs", () => {
            const ref = buildRef(113);
            const regex = sendRegex(ref, "a(b+)", Type.list());

            run("abbc", ref);

            assert.deepEqual(
              JSON.parse(serialize(regex, "client"))[1].p,
              AB_PLUS,
            );
          });
        });

        for (const field of ["opts", "source"]) {
          it(`registers nothing for a struct without the ${field} field`, () => {
            const ref = buildRef(114);

            const term = Erlang_Maps["remove/2"](
              Type.atom(field),
              buildRegexStruct(buildRePattern(ref), "a(b+)", Type.list()),
            );

            const deserialized = deserialize(serialize(term));

            assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));
            assert.isFalse(ERTS.regexPatternRegistry.has(ref));
          });
        }

        it("registers nothing for a struct with an exported pattern", () => {
          const exported = Type.tupleGet(
            Erlang_Re["compile/2"](
              Type.bitstring("ab"),
              Type.list([Type.atom("export")]),
            ),
            1,
          );

          const term = buildRegexStruct(exported, "ab", Type.list());
          const putSpy = sinon.spy(ERTS.regexPatternRegistry, "put");

          try {
            const deserialized = deserialize(serialize(term, "client"));

            assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));
            sinon.assert.notCalled(putSpy);
          } finally {
            putSpy.restore();
          }
        });

        it("builds the pattern once, when it first runs", () => {
          const buildSpy = sinon.spy(ERTS.regex, "entryFromParsed");

          try {
            const ref = buildRef(106);

            const term = buildRegexStruct(
              buildRePattern(ref),
              "a(b+)",
              Type.list(),
            );

            deserialize(serializeParsed(term, AB_PLUS));

            sinon.assert.notCalled(buildSpy);

            for (let i = 0; i < 2; i++) {
              Erlang_Re["run/3"](
                Type.bitstring("abbc"),
                buildRePattern(ref),
                Type.list(),
              );
            }

            sinon.assert.calledOnce(buildSpy);
          } finally {
            buildSpy.restore();
          }
        });

        it("the registered pattern runs with no regex compiler loaded", () => {
          const originalCompiler = ERTS.regexCompiler;
          ERTS.regexCompiler = null;

          try {
            const ref = buildRef(103);

            const term = buildRegexStruct(
              buildRePattern(ref),
              "a(b+)",
              Type.list(),
            );

            deserialize(serializeParsed(term, AB_PLUS));

            const result = Erlang_Re["run/3"](
              Type.bitstring("abbc"),
              buildRePattern(ref),
              Type.list(),
            );

            assert.deepEqual(
              result,
              Type.tuple([
                Type.atom("match"),
                Type.list([
                  Type.tuple([Type.integer(0), Type.integer(3)]),
                  Type.tuple([Type.integer(1), Type.integer(2)]),
                ]),
              ]),
            );
          } finally {
            ERTS.regexCompiler = originalCompiler;
          }
        });

        it("applies the compile options", () => {
          const ref = buildRef(104);

          const term = buildRegexStruct(
            buildRePattern(ref),
            "ab",
            Type.list([Type.atom("caseless")]),
          );

          deserialize(serializeParsed(term, "ab"));

          const result = Erlang_Re["run/3"](
            Type.bitstring("AB"),
            buildRePattern(ref),
            Type.list(),
          );

          assert.deepEqual(
            result,
            Type.tuple([
              Type.atom("match"),
              Type.list([Type.tuple([Type.integer(0), Type.integer(2)])]),
            ]),
          );
        });

        it("keeps a pattern read before the struct runnable after the struct is gone", async () => {
          const pattern = (() => {
            const rePattern = buildRePattern(buildRef(106));
            const struct = buildRegexStruct(rePattern, "a(b+)", Type.list());

            return Type.tupleGet(
              deserialize(serialize(Type.tuple([rePattern, struct]))),
              0,
            );
          })();

          await collectGarbage();

          const result = Erlang_Re["run/2"](Type.bitstring("abbc"), pattern);

          assert.deepEqual(
            result,
            Type.tuple([
              Type.atom("match"),
              Type.list([
                Type.tuple([Type.integer(0), Type.integer(3)]),
                Type.tuple([Type.integer(1), Type.integer(2)]),
              ]),
            ]),
          );
        });

        it("skips registration for an already known ref", () => {
          const ref = buildRef(105);

          const existingEntry = {marker: "existing entry"};

          ERTS.regexPatternRegistry.put(ref, existingEntry);

          const term = buildRegexStruct(
            buildRePattern(ref),
            "a(b+)",
            Type.list(),
          );

          deserialize(serializeParsed(term, AB_PLUS));

          assert.strictEqual(ERTS.regexPatternRegistry.get(ref), existingEntry);
        });

        it("skips registration for a known ref whose pattern isn't built yet", () => {
          const ref = buildRef(107);

          const term = buildRegexStruct(
            buildRePattern(ref),
            "a(b+)",
            Type.list(),
          );

          const putSpy = sinon.spy(ERTS.regexPatternRegistry, "put");

          try {
            deserialize(serializeParsed(term, AB_PLUS));
            deserialize(serializeParsed(term, AB_PLUS));

            sinon.assert.calledOnce(putSpy);
          } finally {
            putSpy.restore();
          }
        });

        describe("page snapshot round trip", () => {
          // Reads the regex back in a page that knows none of its patterns and
          // has only the regex engine, not the compiler.
          const testRoundTrip = (term) => {
            const serialized = serialize(term, "client");

            const originalCompiler = ERTS.regexCompiler;
            ERTS.regexCompiler = null;
            ERTS.regexPatternRegistry.clear();

            try {
              const deserialized = deserialize(serialized);

              assert.isTrue(Interpreter.isStrictlyEqual(deserialized, term));

              assert.deepEqual(
                Erlang_Re["run/2"](
                  Type.bitstring("xabb"),
                  Type.mapGet(deserialized, Type.atom("re_pattern")),
                ),
                Type.tuple([
                  Type.atom("match"),
                  Type.list([
                    Type.tuple([Type.integer(1), Type.integer(3)]),
                    Type.tuple([Type.integer(2), Type.integer(2)]),
                  ]),
                ]),
              );

              // The next snapshot holds the same
              assert.equal(serialize(deserialized, "client"), serialized);
            } finally {
              ERTS.regexCompiler = originalCompiler;
            }
          };

          const compile = (opts) =>
            Type.tupleGet(
              Erlang_Re["compile/2"](Type.bitstring("a(b+)"), Type.list(opts)),
              1,
            );

          it("regex sent by the server", () => {
            const term = buildRegexStruct(
              buildRePattern(buildRef(109)),
              "a(b+)",
              Type.list(),
            );

            testRoundTrip(deserialize(serializeParsed(term, AB_PLUS)));
          });

          it("imported regex", () => {
            const rePattern = Erlang_Re["import/1"](
              compile([Type.atom("export")]),
            );

            testRoundTrip(buildRegexStruct(rePattern, "a(b+)", Type.list()));
          });

          it("regex compiled from a string", () => {
            testRoundTrip(buildRegexStruct(compile([]), "a(b+)", Type.list()));
          });
        });
      });

      describe("tuple", () => {
        const term = Type.tuple([Type.integer(1), Type.float(2.34)]);

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });
    });

    describe("JS terms", () => {
      describe("array", () => {
        const term = [9, 8.76];

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("BigInt", () => {
        const term = -9007199254740993n;

        it("top-level", () => {
          testTopLevelDeserialization(term, "client");
        });

        it("nested", () => {
          testNestedDeserialization(term, "client");
        });

        it("leaves a string that isn't one as it is", () => {
          assert.equal(deserialize('[4,"not-a-number"]'), "not-a-number");
        });
      });

      describe("boolean", () => {
        it("top-level", () => {
          testTopLevelDeserialization(false, "client");
        });

        it("nested", () => {
          testNestedDeserialization(true, "client");
        });
      });

      describe("float", () => {
        const term = 1.23;

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("function", () => {
        describe("longhand syntax", () => {
          it("top-level", () => {
            const serialized = `[2,"ufunction (a, b) { const result = Type.integer(a + b); return result; }"]`;
            const deserialized = deserialize(serialized);

            assert.isFunction(deserialized);
            assert.deepStrictEqual(deserialized(1, 2), Type.integer(3));
          });

          it("nested", () => {
            const serialized = `[2,{"x":"ufunction (a, b) { const result = Type.integer(a + b); return result; }"}]`;
            const deserialized = deserialize(serialized);

            assert.deepStrictEqual(Object.keys(deserialized), ["x"]);
            assert.isFunction(deserialized.x);
            assert.deepStrictEqual(deserialized.x(1, 2), Type.integer(3));
          });
        });

        describe("shorthand syntax", () => {
          it("top-level", () => {
            const serialized = `[2,"u(a, b) => Type.integer(a + b)"]`;
            const deserialized = deserialize(serialized);

            assert.isFunction(deserialized);
            assert.deepStrictEqual(deserialized(1, 2), Type.integer(3));
          });

          it("nested", () => {
            const serialized = `[2,{"x":"u(a, b) => Type.integer(a + b)"}]`;
            const deserialized = deserialize(serialized);

            assert.deepStrictEqual(Object.keys(deserialized), ["x"]);
            assert.isFunction(deserialized.x);
            assert.deepStrictEqual(deserialized.x(1, 2), Type.integer(3));
          });
        });
      });

      describe("integer", () => {
        const term = 123;

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("null", () => {
        const term = null;

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      describe("object", () => {
        const term = {v: 9, 'x"yz': 8.76};

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });

      it("object with an own __proto__ property", () => {
        const result = deserialize('[4,{"__proto__":{"a":"i1"},"b":"i2"}]');

        assert.deepStrictEqual(Object.keys(result), ["__proto__", "b"]);
        assert.strictEqual(Object.getPrototypeOf(result), Object.prototype);

        assert.deepStrictEqual(
          Object.getOwnPropertyDescriptor(result, "__proto__"),
          {configurable: true, enumerable: true, value: {a: 1}, writable: true},
        );
      });

      describe("string", () => {
        const term = 'a"bc';

        it("top-level", () => {
          testTopLevelDeserialization(term);
        });

        it("nested", () => {
          testNestedDeserialization(term);
        });
      });
    });

    // Data stored by an earlier release starts with its own version, and reads by that version's
    // rules: an "s" value was a JavaScript string in version 3 and is a string in version 4.
    describe("format version", () => {
      it("version 4, s marks a string", () => {
        assert.deepStrictEqual(
          deserialize('[4,"sabc"]'),
          Type.bitstring("abc"),
        );
      });

      it("version 4, s marks a string, beyond ASCII", () => {
        assert.deepStrictEqual(
          deserialize('[4,"szażółć 🎉"]'),
          Type.bitstring("zażółć 🎉"),
        );
      });

      it("version 4, s marks a string, empty", () => {
        assert.deepStrictEqual(deserialize('[4,"s"]'), Type.bitstring(""));
      });

      it("version 4, j marks a JavaScript string", () => {
        assert.equal(deserialize('[4,"jabc"]'), "abc");
      });

      it("version 4, nested", () => {
        assert.deepStrictEqual(deserialize('[4,{"a":"sabc","b":"jxyz"}]'), {
          a: Type.bitstring("abc"),
          b: "xyz",
        });
      });

      it("version 3, s marks a JavaScript string", () => {
        assert.equal(deserialize('[3,"sabc"]'), "abc");
      });

      it("version 3, reference", () => {
        const serialized =
          '[3,{"t":"r","n":"snonode@nohost","c":0,"i":[3,2,1]}]';

        assert.deepStrictEqual(
          deserialize(serialized),
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
        );
      });

      it("already-parsed array, top-level", () => {
        assert.deepStrictEqual(deserialize([4, "sabc"]), Type.bitstring("abc"));
      });

      it("already-parsed array, nested in a collection", () => {
        assert.deepStrictEqual(
          deserialize([4, {t: "t", d: ["i1", {t: "l", d: ["sabc"]}]}]),
          Type.tuple([Type.integer(1), Type.list([Type.bitstring("abc")])]),
        );
      });

      it("already-parsed array, nested in an object", () => {
        assert.deepStrictEqual(deserialize([4, {a: "sabc", b: "jxyz"}]), {
          a: Type.bitstring("abc"),
          b: "xyz",
        });
      });

      it("already-parsed array, left unchanged", () => {
        const serialized = [4, {a: "sabc", b: {t: "t", d: ["i1"]}}];
        const copy = structuredClone(serialized);

        deserialize(serialized);

        assert.deepStrictEqual(serialized, copy);
      });

      it("already-parsed array, version 3", () => {
        assert.equal(deserialize([3, "sabc"]), "abc");
      });
    });

    describe("deeply nested terms", () => {
      // Funs written whole are covered below, as they get a new uniq.
      const shapes = DEEP_TERM_SHAPES.filter(
        (shape) => shape !== "compiledFun" && shape !== "mix",
      );

      for (const shape of shapes) {
        it(shape, () => {
          const result = deserialize(serialize(deepTermFixture(shape)));

          assert.isTrue(
            Interpreter.isStrictlyEqual(result, deepTermFixture(shape)),
          );
        });

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [49, 50, 51, 99, 100, 101, 200]) {
            const term = deepTermFixture(shape, {depth});

            assert.deepStrictEqual(deserialize(serialize(term)), term);
          }
        });
      }

      it("mix", () => {
        const build = (leaf) => {
          let term = leaf;

          for (let i = 0; i < DEEP_NESTING; ++i) {
            term = deepTermFixture(shapes[i % shapes.length], {
              depth: 1,
              leaf: term,
            });
          }

          return term;
        };

        const result = deserialize(serialize(build(Type.integer(1))));

        assert.isTrue(
          Interpreter.isStrictlyEqual(result, build(Type.integer(1))),
        );

        assert.isFalse(
          Interpreter.isStrictlyEqual(result, build(Type.integer(2))),
        );
      });

      it("already-parsed array", () => {
        const term = deepTermFixture("tuple");
        const result = deserialize(JSON.parse(serialize(term)));

        assert.isTrue(Interpreter.isStrictlyEqual(result, term));
      });

      it("plain object", () => {
        let term = {b: 1.5};

        for (let i = 0; i < DEEP_NESTING; ++i) {
          term = {a: term};
        }

        let result = deserialize(serialize(term));

        for (let i = 0; i < DEEP_NESTING; ++i) {
          result = result.a;
        }

        assert.deepStrictEqual(result, {b: 1.5});
      });

      it("reference", () => {
        for (const depth of [99, 100, 101, 102]) {
          const leaf = Type.reference("nonode@nohost", 0, [3, 2, 1]);
          const term = deepTermFixture("tuple", {depth, leaf});

          assert.deepStrictEqual(deserialize(serialize(term)), term);
        }
      });

      // Each fun adds two levels: itself and its env. So the 100th level is in the 51st fun.
      it("compiled fun", () => {
        for (const depth of [1, 50, 51, 52, 250]) {
          const fun = deepTermFixture("compiledFun", {depth});
          const serialized = serialize(fun, "client");
          const base = ERTS.funSequence.current();

          let original = fun;
          let result = deserialize(serialized);

          for (let i = 0; i < depth; ++i) {
            assert.equal(result.uniq, base + original.uniq);
            assert.equal(result.name, "-f/1-fun-0-");
            assert.equal(result.env.length, 1);

            original = original.env[0];
            result = result.env[0];
          }

          assert.equal(result, Type.integer(1));
        }
      });

      // The walk of a deep value can read the same fun twice.
      it("copies of one fun come back as one fun with one new uniq", () => {
        const fun = Type.anonymousFunction(0, [], contextFixture());

        const term = [
          fun,
          deepTermFixture("tuple", {depth: 250, leaf: fun}),
          fun,
        ];

        const serialized = serialize(term, "client");
        const base = ERTS.funSequence.current();
        const [first, deep, last] = deserialize(serialized);

        let nested = deep;

        for (let i = 0; i < 250; ++i) {
          nested = nested[0];
        }

        assert.equal(first.uniq, base + fun.uniq);
        assert.strictEqual(nested, first);
        assert.strictEqual(last, first);
        assert.equal(ERTS.funSequence.current(), base + fun.uniq);
      });

      // An object like this isn't a collection the serializer wrote, and only its "d" is read.
      it("a collection's other properties aren't read", () => {
        const expression = "uglobalThis.isDeserializerTestRun = true";

        const build = (depth) =>
          `${'{"t":"t","d":['.repeat(depth)}{"t":"t","d":[],"x":${'{"a":'.repeat(250)}"${expression}"${"}".repeat(250)}}${"]}".repeat(depth)}`;

        deserialize(`[4,${build(150)}]`);

        assert.isUndefined(globalThis.isDeserializerTestRun);
      });
    });

    // The strings here are what Hologram.Runtime.Serializer writes for the same terms.
    describe("terms the server serializes", () => {
      // Looking a reference up registers its node in the node table, which other tests read.
      afterEach(() => {
        resetNodeTable();
      });

      it("pid", () => {
        const serialized = `[4,"pnonode@nohost${Serializer.DELIMITER}11,222,0"]`;

        assert.deepStrictEqual(
          deserialize(serialized),
          Type.pid("nonode@nohost", [11, 222, 0]),
        );
      });

      it("port", () => {
        const serialized = `[4,"ononode@nohost${Serializer.DELIMITER}11,0"]`;

        assert.deepStrictEqual(
          deserialize(serialized),
          Type.port("nonode@nohost", [11, 0]),
        );
      });

      it("float, negative zero", () => {
        const serialized = '[4,"f-0.0"]';

        assert.deepStrictEqual(deserialize(serialized), Type.float(-0));
      });

      it("improper list", () => {
        const serialized = '[4,{"t":"il","d":["i1","i2","i3"]}]';

        assert.deepStrictEqual(
          deserialize(serialized),
          Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ]),
        );
      });

      describe("native record", () => {
        it("exported, fields in declaration order", () => {
          const serialized =
            '[4,{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ay","sb"],["ax","i1"]]}]';

          const expected = nativeRecordFixture(
            [Type.bitstring("b"), Type.integer(1)],
            {fieldNames: ["y", "x"]},
          );

          const deserialized = deserialize(serialized);

          assert.isTrue(Type.isNativeRecord(deserialized));
          assert.isTrue(Interpreter.isStrictlyEqual(deserialized, expected));
        });

        it("unexported", () => {
          const serialized =
            '[4,{"t":"nr","m":"anr","n":"apoint","e":"afalse","d":[["ax","i1"],["ay","i2"]]}]';

          const deserialized = deserialize(serialized);

          assert.isFalse(Type.nativeRecordIsExported(deserialized));

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              deserialized,
              nativeRecordFixture(undefined, {isExported: false}),
            ),
          );
        });

        it("empty", () => {
          const serialized =
            '[4,{"t":"nr","m":"anr","n":"aempty","e":"atrue","d":[]}]';

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              deserialize(serialized),
              nativeRecordFixture([], {name: "empty", fieldNames: []}),
            ),
          );
        });

        it("module that is an Elixir alias", () => {
          const serialized =
            '[4,{"t":"nr","m":"aElixir.MyModule","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]}]';

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              deserialize(serialized),
              nativeRecordFixture(undefined, {module: "Elixir.MyModule"}),
            ),
          );
        });

        it("collections as values", () => {
          const serialized =
            '[4,{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax",{"t":"l","d":["i1"]}],["ay",{"t":"m","d":[["aa",{"t":"t","d":["i2"]}]]}]]}]';

          const expected = nativeRecordFixture([
            Type.list([Type.integer(1)]),
            Type.map([[Type.atom("a"), Type.tuple([Type.integer(2)])]]),
          ]);

          assert.isTrue(
            Interpreter.isStrictlyEqual(deserialize(serialized), expected),
          );
        });

        it("in a list", () => {
          const serialized =
            '[4,{"t":"l","d":[{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]}]}]';

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              deserialize(serialized),
              Type.list([nativeRecordFixture()]),
            ),
          );
        });

        it("as a map key", () => {
          const serialized =
            '[4,{"t":"m","d":[[{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]},"sheld"]]}]';

          const expected = Type.map([
            [nativeRecordFixture(), Type.bitstring("held")],
          ]);

          assert.isTrue(
            Interpreter.isStrictlyEqual(deserialize(serialized), expected),
          );
        });

        it("in a record", () => {
          const serialized =
            '[4,{"t":"nr","m":"anr","n":"aline","e":"atrue","d":[["afrom",{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]}]]}]';

          const expected = nativeRecordFixture([nativeRecordFixture()], {
            name: "line",
            fieldNames: ["from"],
          });

          assert.isTrue(
            Interpreter.isStrictlyEqual(deserialize(serialized), expected),
          );
        });

        // The deserializer's definitions outlive each test, so a test that depends on which record
        // arrives first uses a record name found nowhere else in this file.
        describe("definition", () => {
          const definitionOf = Type.nativeRecordDefinitionOf;

          const serializeRecord = ({
            module = "nr",
            name = "point",
            isExported = true,
            fieldNames = ["x", "y"],
          } = {}) => {
            const fields = fieldNames.map((fieldName, index) => [
              `a${fieldName}`,
              `i${index + 1}`,
            ]);

            return JSON.stringify([
              4,
              {
                t: "nr",
                m: `a${module}`,
                n: `a${name}`,
                e: `a${isExported}`,
                d: fields,
              },
            ]);
          };

          const testSeparateDefinitions = (opts1, opts2) => {
            const record1 = deserialize(serializeRecord(opts1));
            const record2 = deserialize(serializeRecord(opts2));

            assert.notStrictEqual(definitionOf(record1), definitionOf(record2));

            for (const [record, opts] of [
              [record1, opts1],
              [record2, opts2],
            ]) {
              const fieldNames = opts.fieldNames ?? ["x", "y"];

              const values = fieldNames.map((_fieldName, index) =>
                Type.integer(index + 1),
              );

              assert.deepStrictEqual(
                Type.nativeRecordFieldNames(record),
                fieldNames.map((fieldName) => Type.atom(fieldName)),
              );

              assert.isTrue(
                Interpreter.isStrictlyEqual(
                  record,
                  nativeRecordFixture(values, opts),
                ),
              );
            }
          };

          it("shared by records of one type in one message", () => {
            const serialized =
              '[4,{"t":"l","d":[{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]},{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i3"],["ay","i4"]]}]}]';

            const [record1, record2] = Type.listToArray(
              deserialize(serialized),
            );

            assert.strictEqual(definitionOf(record1), definitionOf(record2));

            assert.deepStrictEqual(Type.nativeRecordValues(record1), [
              Type.integer(1),
              Type.integer(2),
            ]);

            assert.deepStrictEqual(Type.nativeRecordValues(record2), [
              Type.integer(3),
              Type.integer(4),
            ]);
          });

          it("shared by records of one type in separate messages", () => {
            const record1 = deserialize(serializeRecord());
            const record2 = deserialize(serializeRecord());

            assert.strictEqual(definitionOf(record1), definitionOf(record2));
          });

          it("separate for a different module", () => {
            testSeparateDefinitions({}, {module: "other_nr"});
          });

          it("separate for a different name", () => {
            testSeparateDefinitions({}, {name: "other_point"});
          });

          it("separate for a different export flag", () => {
            testSeparateDefinitions({}, {isExported: false});
          });

          it("separate for a different field name", () => {
            testSeparateDefinitions({}, {fieldNames: ["x", "z"]});
          });

          it("separate for a different field order", () => {
            testSeparateDefinitions({}, {fieldNames: ["y", "x"]});
          });

          it("separate for an extra field, shorter record first", () => {
            testSeparateDefinitions(
              {name: "short_first", fieldNames: ["x"]},
              {name: "short_first", fieldNames: ["x", "y"]},
            );
          });

          it("separate for an extra field, longer record first", () => {
            testSeparateDefinitions(
              {name: "long_first", fieldNames: ["x", "y"]},
              {name: "long_first", fieldNames: ["x"]},
            );
          });
        });
      });

      it("reference", () => {
        const serialized =
          '[4,{"t":"r","n":"jnonode@nohost","c":0,"i":[3,2,1]}]';

        assert.deepStrictEqual(
          deserialize(serialized),
          Type.reference("nonode@nohost", 0, [3, 2, 1]),
        );
      });

      it("Regex struct, registered under the reference it carries", () => {
        const serialized =
          '[4,{"t":"m","d":[["are_pattern",{"t":"t","d":["are_pattern","i1","i1","i0",{"t":"r","n":"jnonode@nohost","c":0,"i":[80213,907673603,1311398366]}]}],["aopts",{"t":"l","d":["aunicode","aucp","acaseless"]}],["asource","s(a)b"],["a__struct__","aElixir.Regex"]],"p":[0,[[26,1,null,"a"],"b"]]}]';

        const regex = deserialize(serialized);

        assert.isTrue(Type.isStruct(regex, "Regex"));

        const rePattern = Type.mapGet(regex, Type.atom("re_pattern"));

        assert.isNotNull(ERTS.regexPatternRegistry.lookupByTerm(rePattern));

        const runResult = Erlang_Re["run/2"](Type.bitstring("xAB"), rePattern);

        assert.deepStrictEqual(
          runResult,
          Type.tuple([
            Type.atom("match"),
            Type.list([
              Type.tuple([Type.integer(1), Type.integer(2)]),
              Type.tuple([Type.integer(1), Type.integer(1)]),
            ]),
          ]),
        );
      });
    });
  });
});
