"use strict";

import {
  assert,
  contextFixture,
  DEEP_NESTING,
  deepTermFixture,
  defineRuntimeGlobals,
  JSDOM,
  nativeRecordFixture,
} from "./support/helpers.mjs";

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

describe("Serializer", () => {
  describe("serialize()", () => {
    const DELIMITER = Serializer.DELIMITER;

    const serialize = Serializer.serialize;

    describe("boxed terms", () => {
      describe("atom", () => {
        it("top-level", () => {
          const term = Type.atom('x"yz');
          const expected = '[4,"ax\\"yz"]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {k: Type.atom('x"yz')};
          const expected = '[4,{"k":"ax\\"yz"}]';

          assert.equal(serialize(term), expected);
        });
      });

      describe("bitstring", () => {
        it("top-level", () => {
          const term = Type.bitstring('a"bc');
          const expected = '[4,"sa\\"bc"]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {a: Type.bitstring('a"bc')};
          const expected = '[4,{"a":"sa\\"bc"}]';

          assert.equal(serialize(term), expected);
        });
      });

      describe("float", () => {
        describe("encoded as float", () => {
          it("top-level", () => {
            const term = Type.float(1.23);
            const expected = '[4,"f1.23"]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: Type.float(1.23)};
            const expected = '[4,{"a":"f1.23"}]';

            assert.equal(serialize(term), expected);
          });
        });

        describe("encoded as integer", () => {
          it("top-level", () => {
            const term = Type.float(123);
            const expected = '[4,"f123"]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: Type.float(123)};
            const expected = '[4,{"a":"f123"}]';

            assert.equal(serialize(term), expected);
          });
        });

        describe("negative zero", () => {
          it("top-level", () => {
            const term = Type.float(-0);
            const expected = '[4,"f-0"]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: Type.float(-0)};
            const expected = '[4,{"a":"f-0"}]';

            assert.equal(serialize(term), expected);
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

        describe("capture", () => {
          describe("top-level", () => {
            it("server destination", () => {
              const term = Type.functionCapture(
                "Calendar.ISO",
                "date_to_string",
                4,
                [],
                context,
              );

              const expected = `[4,"cCalendar.ISO${DELIMITER}date_to_string${DELIMITER}4"]`;

              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              const term = Type.functionCapture(
                "Calendar.ISO",
                "date_to_string",
                4,
                [
                  (param) => Type.integer(param),
                  (param) => Type.bitstring(param),
                ],
                context,
              );

              const expected =
                '[4,{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":"jdate_to_string","capturedModule":"jCalendar.ISO","clauses":{"t":"t","d":["u(param) => Type.integer(param)","u(param) => Type.bitstring(param)"]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{}},"frameArity":null,"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}]';

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            it("server destination", () => {
              const term = {
                a: Type.functionCapture(
                  "Calendar.ISO",
                  "date_to_string",
                  4,
                  [],
                  context,
                ),
              };

              const expected = `[4,{"a":"cCalendar.ISO${DELIMITER}date_to_string${DELIMITER}4"}]`;

              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              const term = {
                a: Type.functionCapture(
                  "Calendar.ISO",
                  "date_to_string",
                  4,
                  [
                    (param) => Type.integer(param),
                    (param) => Type.bitstring(param),
                  ],
                  context,
                ),
              };

              const expected =
                '[4,{"a":{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":"jdate_to_string","capturedModule":"jCalendar.ISO","clauses":{"t":"t","d":["u(param) => Type.integer(param)","u(param) => Type.bitstring(param)"]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{}},"frameArity":null,"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}}]';

              assert.equal(serialize(term, "client"), expected);
            });
          });
        });

        describe("compiled", () => {
          // A compiled fun of arity 1 whose env holds a tuple, an integer and another compiled fun.
          function compiledFunFixture() {
            const innerFun = Type.compiledFunction(
              Type.atom("my_module"),
              "-my_fun/0-fun-1-",
              2,
              1,
              12345,
              [],
              (...args) => Type.tuple(args),
            );

            return Type.compiledFunction(
              Type.atom("my_module"),
              "-my_fun/0-fun-0-",
              1,
              0,
              12345,
              [
                Type.tuple([Type.atom("a"), Type.integer(2)]),
                Type.integer(3),
                innerFun,
              ],
              (...args) => Type.tuple(args),
            );
          }

          function compiledFun(
            module,
            name,
            env = [],
            lambda = (...args) => Type.tuple(args),
          ) {
            return Type.compiledFunction(
              module,
              name,
              2,
              0,
              12345,
              env,
              lambda,
            );
          }

          function assertRefused(fun) {
            assert.throw(
              () => serialize(fun, "server"),
              HologramRuntimeError,
              "cannot serialize function: not a named function capture",
            );
          }

          it("client destination", () => {
            const expected = [
              '[4,{"t":"cf","m":"amy_module","n":"j-my_fun/0-fun-0-","a":4,"i":0,"x":null,"o":12345,"q":null,"u":2,',
              '"e":[{"t":"t","d":["aa","i2"]},"i3",{"t":"cf","m":"amy_module","n":"j-my_fun/0-fun-1-","a":2,"i":1,"x":null,"o":12345,"q":null,"u":1,"e":[]}]}]',
            ].join("");

            assert.equal(serialize(compiledFunFixture(), "client"), expected);
          });

          it("client destination, with new uniq", () => {
            ERTS.funSequence.reset();

            const fun = Type.compiledFunction(
              Type.atom("my_module"),
              "-my_fun/0-fun-0-",
              1,
              0,
              12345,
              [],
              (...args) => Type.tuple(args),
              Type.bitstring("0123456789abcdef"),
            );

            const expected =
              '[4,{"t":"cf","m":"amy_module","n":"j-my_fun/0-fun-0-","a":1,"i":0,"x":null,"o":12345,"q":"s0123456789abcdef","u":1,"e":[]}]';

            assert.equal(serialize(fun, "client"), expected);
          });

          it("client destination, with old index", () => {
            ERTS.funSequence.reset();

            const fun = Type.compiledFunction(
              Type.atom("my_module"),
              null,
              1,
              3,
              12345,
              [],
              Interpreter.PENDING_LAMBDA,
              null,
              9,
            );

            const expected =
              '[4,{"t":"cf","m":"amy_module","n":null,"a":1,"i":3,"x":9,"o":12345,"q":null,"u":1,"e":[]}]';

            assert.equal(serialize(fun, "client"), expected);
          });

          it("client destination, whose code the page doesn't hold", () => {
            ERTS.funSequence.reset();

            const fun = Type.compiledFunction(
              Type.atom("my_module"),
              null,
              1,
              0,
              12345,
              [],
              Interpreter.PENDING_LAMBDA,
            );

            const expected =
              '[4,{"t":"cf","m":"amy_module","n":null,"a":1,"i":0,"x":null,"o":12345,"q":null,"u":1,"e":[]}]';

            assert.equal(serialize(fun, "client"), expected);
          });

          it("client destination, capture of a local function", () => {
            const fun = compiledFun(Type.alias("MyModule"), "my_fun");

            const expected =
              '[4,{"t":"cf","m":"aElixir.MyModule","n":"jmy_fun","a":2,"i":0,"x":null,"o":12345,"q":null,"u":1,"e":[]}]';

            assert.equal(serialize(fun, "client"), expected);
          });

          it("server destination, capture of a local function of an Elixir module", () => {
            const fun = compiledFun(Type.alias("My.Module"), "my_fun");
            const expected = `[4,"cMy.Module${DELIMITER}my_fun${DELIMITER}2"]`;

            assert.equal(serialize(fun, "server"), expected);
          });

          it("server destination, capture of a local function of an Erlang module", () => {
            const fun = compiledFun(Type.atom("my_module"), "my_fun");
            const expected = `[4,"c:my_module${DELIMITER}my_fun${DELIMITER}2"]`;

            assert.equal(serialize(fun, "server"), expected);
          });

          it("server destination, capture of a local function whose name starts with -", () => {
            const fun = compiledFun(Type.alias("MyModule"), "--");
            const expected = `[4,"cMyModule${DELIMITER}--${DELIMITER}2"]`;

            assert.equal(serialize(fun, "server"), expected);
          });

          it("server destination, nested capture of a local function", () => {
            const fun = compiledFun(Type.alias("MyModule"), "my_fun");
            const expected = `[4,{"t":"l","d":["cMyModule${DELIMITER}my_fun${DELIMITER}2"]}]`;

            assert.equal(serialize(Type.list([fun]), "server"), expected);
          });

          it("server destination, anonymous function", () => {
            assertRefused(
              compiledFun(Type.atom("my_module"), "-my_fun/1-fun-0-"),
            );
          });

          it("server destination, anonymous function of a function whose name starts with -", () => {
            assertRefused(compiledFun(Type.atom("my_module"), "---/2-fun-0-"));
          });

          it("server destination, with captured values", () => {
            assertRefused(
              compiledFun(Type.atom("my_module"), "my_fun", [Type.integer(1)]),
            );
          });

          it("server destination, whose code the page doesn't hold", () => {
            assertRefused(
              compiledFun(
                Type.atom("my_module"),
                null,
                [],
                Interpreter.PENDING_LAMBDA,
              ),
            );
          });
        });

        describe("non-capture", () => {
          describe("top-level", () => {
            it("server destination", () => {
              const term = Type.anonymousFunction(4, [], context);

              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize function: not a named function capture",
              );
            });

            it("client destination", () => {
              const term = Type.anonymousFunction(
                4,
                [
                  {
                    params: (_context) => [Type.variablePattern("x")],
                    guards: [],
                    // prettier-ignore
                    body: (_context) => { return Type.atom("expr_a"); },
                  },
                  {
                    params: (_context) => [Type.variablePattern("y")],
                    guards: [],
                    // prettier-ignore
                    body: (_context) => { return Type.atom("expr_b"); },
                  },
                ],
                context,
              );

              const expected =
                '[4,{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":null,"capturedModule":null,"clauses":{"t":"t","d":[{"params":"u(_context) => [Type.variablePattern(\\"x\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_a\\"); }"},{"params":"u(_context) => [Type.variablePattern(\\"y\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_b\\"); }"}]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{"x":"i10","y":"i20"}},"frameArity":"i4","name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}]';

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            it("server destination", () => {
              const term = {
                a: Type.anonymousFunction(4, [], context),
              };

              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize function: not a named function capture",
              );
            });

            it("client destination", () => {
              const term = {
                a: Type.anonymousFunction(
                  4,
                  [
                    {
                      params: (_context) => [Type.variablePattern("x")],
                      guards: [],
                      // prettier-ignore
                      body: (_context) => { return Type.atom("expr_a"); },
                    },
                    {
                      params: (_context) => [Type.variablePattern("y")],
                      guards: [],
                      // prettier-ignore
                      body: (_context) => { return Type.atom("expr_b"); },
                    },
                  ],
                  context,
                ),
              };

              const expected =
                '[4,{"a":{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":null,"capturedModule":null,"clauses":{"t":"t","d":[{"params":"u(_context) => [Type.variablePattern(\\"x\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_a\\"); }"},{"params":"u(_context) => [Type.variablePattern(\\"y\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_b\\"); }"}]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{"x":"i10","y":"i20"}},"frameArity":"i4","name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}}]';

              assert.equal(serialize(term, "client"), expected);
            });
          });
        });
      });

      describe("integer", () => {
        it("top-level", () => {
          const term = Type.integer(123);
          const expected = '[4,"i123"]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {a: Type.integer(123)};
          const expected = '[4,{"a":"i123"}]';

          assert.equal(serialize(term), expected);
        });
      });

      describe("list", () => {
        it("top-level", () => {
          const term = Type.list([Type.atom("x"), Type.float(1.23)]);
          const expected = '[4,{"t":"l","d":["ax","f1.23"]}]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {b: Type.list([Type.atom("x"), Type.float(1.23)])};

          const expected = '[4,{"b":{"t":"l","d":["ax","f1.23"]}}]';

          assert.equal(serialize(term), expected);
        });

        describe("improper", () => {
          const term = Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ]);

          it("top-level, to the server", () => {
            const expected = '[4,{"t":"il","d":["i1","i2","i3"]}]';

            assert.equal(serialize(term, "server"), expected);
          });

          it("top-level, to the client", () => {
            const expected = '[4,{"t":"il","d":["i1","i2","i3"]}]';

            assert.equal(serialize(term, "client"), expected);
          });

          it("in a proper list", () => {
            const expected =
              '[4,{"t":"l","d":[{"t":"il","d":["i1","i2","i3"]}]}]';

            assert.equal(serialize(Type.list([term])), expected);
          });
        });
      });

      describe("map", () => {
        it("top-level", () => {
          const term = Type.map([
            [Type.atom("x"), Type.integer(1)],
            [Type.bitstring("y"), Type.float(1.23)],
          ]);

          const expected = '[4,{"t":"m","d":[["ax","i1"],["sy","f1.23"]]}]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {
            a: Type.map([
              [Type.atom("x"), Type.integer(1)],
              [Type.bitstring("y"), Type.float(1.23)],
            ]),
          };

          const expected =
            '[4,{"a":{"t":"m","d":[["ax","i1"],["sy","f1.23"]]}}]';

          assert.equal(serialize(term), expected);
        });
      });

      describe("Regex struct", () => {
        const buildRegex = (rePattern) =>
          Type.struct("Regex", [
            [Type.atom("opts"), Type.list()],
            [Type.atom("re_pattern"), rePattern],
            [Type.atom("source"), Type.bitstring("a.")],
          ]);

        const compile = (opts = []) =>
          Type.tupleGet(
            Erlang_Re["compile/2"](Type.bitstring("a."), Type.list(opts)),
            1,
          );

        const buildRePattern = (ref) =>
          Type.tuple([
            Type.atom("re_pattern"),
            Type.integer(0),
            Type.integer(0),
            Type.integer(0),
            ref,
          ]);

        const parsedPart = (term, destination) =>
          JSON.parse(serialize(term, destination))[1].p;

        it("compiled from a string, to the client", () => {
          assert.deepStrictEqual(parsedPart(buildRegex(compile()), "client"), [
            0,
            ["a", [9]],
          ]);
        });

        it("to the server", () => {
          assert.isUndefined(parsedPart(buildRegex(compile()), "server"));
        });

        it("not built yet, with no regex engine or compiler loaded", () => {
          const ref = Type.reference(
            NodeTable.CLIENT_NODE,
            NodeTable.clientCreation,
            [201, 2, 3],
          );
          const originalEngine = ERTS.regex;
          const originalCompiler = ERTS.regexCompiler;

          ERTS.regexPatternRegistry.putUnbuilt(ref, () => {
            throw new Error("built");
          }, [0, ["a", [9]]]);

          ERTS.regex = null;
          ERTS.regexCompiler = null;

          try {
            const term = buildRegex(buildRePattern(ref));

            assert.deepStrictEqual(parsedPart(term, "client"), [0, ["a", [9]]]);
          } finally {
            ERTS.regex = originalEngine;
            ERTS.regexCompiler = originalCompiler;
          }
        });

        it("not built yet, that came without its parsed pattern", () => {
          const ref = Type.reference(
            NodeTable.CLIENT_NODE,
            NodeTable.clientCreation,
            [203, 2, 3],
          );

          ERTS.regexPatternRegistry.putUnbuilt(ref, () => {
            throw new Error("built");
          });

          assert.isUndefined(
            parsedPart(buildRegex(buildRePattern(ref)), "client"),
          );
        });

        for (const field of ["opts", "re_pattern", "source"]) {
          it(`without the ${field} field`, () => {
            const term = Erlang_Maps["remove/2"](
              Type.atom(field),
              buildRegex(compile()),
            );

            assert.isUndefined(parsedPart(term, "client"));
          });
        }

        it("whose pattern the page doesn't know", () => {
          const ref = Type.reference(
            NodeTable.CLIENT_NODE,
            NodeTable.clientCreation,
            [202, 2, 3],
          );

          assert.isUndefined(
            parsedPart(buildRegex(buildRePattern(ref)), "client"),
          );
        });

        it("with an exported pattern", () => {
          const term = buildRegex(compile([Type.atom("export")]));

          assert.isUndefined(parsedPart(term, "client"));
        });
      });

      describe("native record", () => {
        const pointJson =
          '{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax","i1"],["ay","i2"]]}';

        for (const destination of ["server", "client"]) {
          describe(`to the ${destination}`, () => {
            it("exported, fields in declaration order", () => {
              const term = nativeRecordFixture(
                [Type.bitstring("b"), Type.integer(1)],
                {fieldNames: ["y", "x"]},
              );

              const expected =
                '[4,{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ay","sb"],["ax","i1"]]}]';

              assert.equal(serialize(term, destination), expected);
            });

            it("unexported", () => {
              const term = nativeRecordFixture(undefined, {isExported: false});

              const expected =
                '[4,{"t":"nr","m":"anr","n":"apoint","e":"afalse","d":[["ax","i1"],["ay","i2"]]}]';

              assert.equal(serialize(term, destination), expected);
            });

            it("empty", () => {
              const term = nativeRecordFixture([], {
                name: "empty",
                fieldNames: [],
              });

              const expected =
                '[4,{"t":"nr","m":"anr","n":"aempty","e":"atrue","d":[]}]';

              assert.equal(serialize(term, destination), expected);
            });

            it("collections as values", () => {
              const term = nativeRecordFixture([
                Type.list([Type.integer(1)]),
                Type.map([[Type.atom("a"), Type.tuple([Type.integer(2)])]]),
              ]);

              const expected =
                '[4,{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax",{"t":"l","d":["i1"]}],["ay",{"t":"m","d":[["aa",{"t":"t","d":["i2"]}]]}]]}]';

              assert.equal(serialize(term, destination), expected);
            });

            it("nested", () => {
              const term = {b: nativeRecordFixture()};
              const expected = `[4,{"b":${pointJson}}]`;

              assert.equal(serialize(term, destination), expected);
            });

            it("as a map key", () => {
              const term = Type.map([
                [nativeRecordFixture(), Type.bitstring("held")],
              ]);

              const expected = `[4,{"t":"m","d":[[${pointJson},"sheld"]]}]`;

              assert.equal(serialize(term, destination), expected);
            });

            it("in a record", () => {
              const term = nativeRecordFixture([nativeRecordFixture()], {
                name: "line",
                fieldNames: ["from"],
              });

              const expected = `[4,{"t":"nr","m":"anr","n":"aline","e":"atrue","d":[["afrom",${pointJson}]]}]`;

              assert.equal(serialize(term, destination), expected);
            });
          });
        }

        it("leaves the record's arrays untouched", () => {
          const term = nativeRecordFixture();
          const fieldNames = [...Type.nativeRecordFieldNames(term)];
          const values = [...Type.nativeRecordValues(term)];

          serialize(term);

          assert.deepStrictEqual(Type.nativeRecordFieldNames(term), fieldNames);
          assert.deepStrictEqual(Type.nativeRecordValues(term), values);
        });
      });

      describe("pid", () => {
        describe("of a server node", () => {
          describe("top-level", () => {
            const term = Type.pid('my_node@my_"host', [11, 222, 3]);
            const expected = `[4,"pmy_node@my_\\"host${DELIMITER}11,222,3"]`;

            it("server destination", () => {
              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.pid('my_node@my_"host', [11, 222, 3]),
            };

            const expected = `[4,{"a":"pmy_node@my_\\"host${DELIMITER}11,222,3"}]`;

            it("server destination", () => {
              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              assert.equal(serialize(term, "client"), expected);
            });
          });
        });

        describe("of the client node", () => {
          describe("top-level", () => {
            const term = Type.pid(NodeTable.CLIENT_NODE, [
              11,
              222,
              NodeTable.clientCreation,
            ]);

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize PID: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,"phologram_client${DELIMITER}11,222,${NodeTable.clientCreation}"]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.pid(NodeTable.CLIENT_NODE, [
                11,
                222,
                NodeTable.clientCreation,
              ]),
            };

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize PID: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,{"a":"phologram_client${DELIMITER}11,222,${NodeTable.clientCreation}"}]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });
        });
      });

      describe("port", () => {
        describe("of a server node", () => {
          describe("top-level", () => {
            const term = Type.port('my_node@my_"host', [11, 3]);
            const expected = `[4,"omy_node@my_\\"host${DELIMITER}11,3"]`;

            it("server destination", () => {
              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.port('my_node@my_"host', [11, 3]),
            };

            const expected = `[4,{"a":"omy_node@my_\\"host${DELIMITER}11,3"}]`;

            it("server destination", () => {
              assert.equal(serialize(term, "server"), expected);
            });

            it("client destination", () => {
              assert.equal(serialize(term, "client"), expected);
            });
          });
        });

        describe("of the client node", () => {
          describe("top-level", () => {
            const term = Type.port(NodeTable.CLIENT_NODE, [
              11,
              NodeTable.clientCreation,
            ]);

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize port: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,"ohologram_client${DELIMITER}11,${NodeTable.clientCreation}"]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.port(NodeTable.CLIENT_NODE, [
                11,
                NodeTable.clientCreation,
              ]),
            };

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize port: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,{"a":"ohologram_client${DELIMITER}11,${NodeTable.clientCreation}"}]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });
        });
      });

      describe("reference", () => {
        describe("top-level", () => {
          const term = Type.reference('my_node@my_"host', 4, [1, 2, 3]);

          const expected =
            '[4,{"t":"r","n":"jmy_node@my_\\"host","c":4,"i":[1,2,3]}]';

          it("server destination", () => {
            assert.equal(serialize(term, "server"), expected);
          });

          it("client destination", () => {
            assert.equal(serialize(term, "client"), expected);
          });
        });

        describe("nested", () => {
          const term = {
            a: Type.reference('my_node@my_"host', 4, [1, 2, 3]),
          };

          const expected =
            '[4,{"a":{"t":"r","n":"jmy_node@my_\\"host","c":4,"i":[1,2,3]}}]';

          it("server destination", () => {
            assert.equal(serialize(term, "server"), expected);
          });

          it("client destination", () => {
            assert.equal(serialize(term, "client"), expected);
          });
        });
      });

      describe("tuple", () => {
        it("top-level", () => {
          const term = Type.tuple([Type.atom("x"), Type.float(1.23)]);
          const expected = '[4,{"t":"t","d":["ax","f1.23"]}]';

          assert.equal(serialize(term), expected);
        });

        it("nested", () => {
          const term = {b: Type.tuple([Type.atom("x"), Type.float(1.23)])};

          const expected = '[4,{"b":{"t":"t","d":["ax","f1.23"]}}]';

          assert.equal(serialize(term), expected);
        });

        it("inside a list", () => {
          const term = Type.list([Type.tuple([Type.atom("x")])]);
          const expected = '[4,{"t":"l","d":[{"t":"t","d":["ax"]}]}]';

          assert.equal(serialize(term), expected);
        });

        it("inside a map value", () => {
          const term = Type.map([
            [Type.atom("a"), Type.tuple([Type.atom("x")])],
          ]);
          const expected = '[4,{"t":"m","d":[["aa",{"t":"t","d":["ax"]}]]}]';

          assert.equal(serialize(term), expected);
        });

        it("as a map key", () => {
          const term = Type.map([
            [Type.tuple([Type.atom("x")]), Type.atom("a")],
          ]);
          const expected = '[4,{"t":"m","d":[[{"t":"t","d":["ax"]},"aa"]]}]';

          assert.equal(serialize(term), expected);
        });

        it("inside a tuple", () => {
          const term = Type.tuple([Type.tuple([Type.atom("x")]), Type.tuple()]);

          const expected =
            '[4,{"t":"t","d":[{"t":"t","d":["ax"]},{"t":"t","d":[]}]}]';

          assert.equal(serialize(term), expected);
        });

        it("the same tuple twice", () => {
          const tuple = Type.tuple([Type.atom("x")]);
          const term = Type.list([tuple, tuple]);

          const expected =
            '[4,{"t":"l","d":[{"t":"t","d":["ax"]},{"t":"t","d":["ax"]}]}]';

          assert.equal(serialize(term), expected);
        });

        it("inside a native record", () => {
          const term = nativeRecordFixture([
            Type.tuple([Type.atom("x")]),
            Type.integer(2),
          ]);

          const expected =
            '[4,{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax",{"t":"t","d":["ax"]}],["ay","i2"]]}]';

          assert.equal(serialize(term), expected);
        });
      });
    });

    describe("JS terms", () => {
      describe("supported", () => {
        describe("array, written as a tuple", () => {
          it("top-level", () => {
            const term = [9, 8.76];
            const expected = '[4,{"t":"t","d":["i9",8.76]}]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: 9, b: [8, 7.65]};
            const expected = '[4,{"a":"i9","b":{"t":"t","d":["i8",7.65]}}]';

            assert.equal(serialize(term), expected);
          });

          it("round trip to the client gives an equal array back", () => {
            const term = {a: [Type.integer(1), Type.atom("x")]};
            const result = Deserializer.deserialize(serialize(term, "client"));

            assert.deepStrictEqual(result, term);
          });
        });

        // A BigInt past 2^53 is an integer term.
        describe("BigInt past 2^53", () => {
          it("top-level, to the client", () => {
            assert.equal(
              serialize(9007199254740993n, "client"),
              '[4,"i9007199254740993"]',
            );
          });

          it("nested, to the client", () => {
            assert.equal(
              serialize({a: -9007199254740993n}, "client"),
              '[4,{"a":"i-9007199254740993"}]',
            );
          });

          it("top-level, to the server", () => {
            assert.equal(
              serialize(9007199254740993n, "server"),
              '[4,"i9007199254740993"]',
            );
          });

          it("nested, to the server", () => {
            assert.equal(
              serialize({a: -9007199254740993n}, "server"),
              '[4,{"a":"i-9007199254740993"}]',
            );
          });
        });

        describe("BigInt inside the safe range, to the client", () => {
          it("top-level", () => {
            assert.equal(serialize(5n, "client"), '[4,"n5"]');
          });

          it("nested", () => {
            assert.equal(serialize({a: -5n}, "client"), '[4,{"a":"n-5"}]');
          });
        });

        describe("boolean, to the client", () => {
          it("top-level", () => {
            assert.equal(serialize(true, "client"), "[4,true]");
          });

          it("nested", () => {
            assert.equal(
              serialize({a: [false]}, "client"),
              '[4,{"a":{"t":"t","d":[false]}}]',
            );
          });
        });

        describe("float", () => {
          it("top-level", () => {
            const term = 9.87;
            const expected = "[4,9.87]";

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: 9.87};
            const expected = '[4,{"a":9.87}]';

            assert.equal(serialize(term), expected);
          });
        });

        describe("function", () => {
          describe("longhand syntax", () => {
            // prettier-ignore
            const fun = function (param1, param2) { const integer = Type.integer(param1); const binary = Type.bitstring('a"bc'); return Type.list([integer, binary, param2]); };

            it("top-level", () => {
              const expected = `[4,"ufunction (param1, param2) { const integer = Type.integer(param1); const binary = Type.bitstring('a\\"bc'); return Type.list([integer, binary, param2]); }"]`;

              assert.equal(serialize(fun), expected);
            });

            it("nested", () => {
              const term = {a: fun};
              const expected = `[4,{"a":"ufunction (param1, param2) { const integer = Type.integer(param1); const binary = Type.bitstring('a\\"bc'); return Type.list([integer, binary, param2]); }"}]`;

              assert.equal(serialize(term), expected);
            });
          });

          describe("shorthand syntax", () => {
            // prettier-ignore
            const fun = (param1, param2) => { const integer = Type.integer(param1); const binary = Type.bitstring('a"bc'); return Type.list([integer, binary, param2]); };

            it("top-level", () => {
              const expected = `[4,"u(param1, param2) => { const integer = Type.integer(param1); const binary = Type.bitstring('a\\"bc'); return Type.list([integer, binary, param2]); }"]`;

              assert.equal(serialize(fun), expected);
            });

            it("nested", () => {
              const term = {a: fun};
              const expected = `[4,{"a":"u(param1, param2) => { const integer = Type.integer(param1); const binary = Type.bitstring('a\\"bc'); return Type.list([integer, binary, param2]); }"}]`;

              assert.equal(serialize(term), expected);
            });
          });
        });

        // A safe integer number is an integer term.
        describe("integer", () => {
          it("top-level", () => {
            const term = 987;
            const expected = '[4,"i987"]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: 987};
            const expected = '[4,{"a":"i987"}]';

            assert.equal(serialize(term), expected);
          });

          it("round-trips through the deserializer to the same number", () => {
            const term = {a: [987, -5, 0]};

            assert.deepStrictEqual(
              Deserializer.deserialize(serialize(term, "client")),
              term,
            );
          });
        });

        // The JSON numbers have no such values, and JSON.stringify writes null for them.
        it("NaN and infinities", () => {
          assert.equal(
            serialize([NaN, Infinity, -Infinity]),
            '[4,{"t":"t","d":[null,null,null]}]',
          );
        });

        describe("null", () => {
          it("top-level", () => {
            const term = null;
            const expected = "[4,null]";

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: null};
            const expected = '[4,{"a":null}]';

            assert.equal(serialize(term), expected);
          });
        });

        describe("object", () => {
          it("top-level", () => {
            const term = {a: 9, 'b"cd': 8.76};
            const expected = '[4,{"a":"i9","b\\"cd":8.76}]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: 9, b: {c: 8.76, 'd"ef': 7}};
            const expected = '[4,{"a":"i9","b":{"c":8.76,"d\\"ef":"i7"}}]';

            assert.equal(serialize(term), expected);
          });

          it("writes only its own enumerable properties with string keys", () => {
            const term = Object.create({inherited: 1});
            term.own = 2;
            term[Symbol("symbol")] = 3;
            Object.defineProperty(term, "hidden", {value: 4});

            assert.equal(serialize(term), '[4,{"own":"i2"}]');
          });

          it("own __proto__ property", () => {
            const term = JSON.parse('{"__proto__":1.5}');

            assert.equal(serialize(term), '[4,{"__proto__":1.5}]');
          });
        });

        describe("object with toJSON()", () => {
          const date = new Date(0);

          it("top-level", () => {
            assert.equal(serialize(date), '[4,"j1970-01-01T00:00:00.000Z"]');
          });

          it("nested", () => {
            assert.equal(
              serialize({a: date}),
              '[4,{"a":"j1970-01-01T00:00:00.000Z"}]',
            );
          });

          it("gets the key it's under as a string", () => {
            const term = {toJSON: (key) => [key, typeof key]};
            const written = (key) => `{"t":"t","d":["j${key}","jstring"]}`;

            assert.equal(serialize(term), `[4,${written("")}]`);
            assert.equal(serialize({a: term}), `[4,{"a":${written("a")}}]`);

            assert.equal(
              serialize([1, term]),
              `[4,{"t":"t","d":["i1",${written(1)}]}]`,
            );

            assert.equal(
              serialize(Type.list([term])),
              `[4,{"t":"l","d":[${written(0)}]}]`,
            );

            assert.equal(
              serialize(Type.map([[Type.integer(5), term]])),
              `[4,{"t":"m","d":[["i5",${written(1)}]]}]`,
            );
          });

          it("a result that has toJSON() too isn't asked again", () => {
            const result = {a: 1.5};
            Object.defineProperty(result, "toJSON", {value: () => 2.5});

            assert.equal(serialize({toJSON: () => result}), '[4,{"a":1.5}]');
          });

          it("function", () => {
            const term = Object.assign(() => 1, {toJSON: () => 1.5});

            assert.equal(serialize({a: term}), '[4,{"a":1.5}]');
          });
        });

        // JSON.stringify writes what they wrap, without the marks of this format.
        describe("primitive value wrapped in an object", () => {
          it("number, string and boolean", () => {
            assert.equal(
              serialize({
                a: new Number(1),
                b: new String('x"y'),
                c: new Boolean(false),
              }),
              '[4,{"a":1,"b":"x\\"y","c":false}]',
            );
          });

          it("made in another frame", () => {
            const {window} = new JSDOM("", {runScripts: "outside-only"});

            assert.equal(serialize(window.eval("new Number(1)")), "[4,1]");
          });

          it("object that only has the prototype of one", () => {
            const term = Object.assign(Object.create(Number.prototype), {a: 1});

            assert.equal(serialize(term), '[4,{"a":"i1"}]');
          });
        });

        // Not every supported browser has it.
        if (JSON.rawJSON) {
          it("object made by JSON.rawJSON()", () => {
            assert.equal(
              serialize({a: JSON.rawJSON("1.50")}),
              '[4,{"a":1.50}]',
            );
          });
        }

        // They aren't terms, but they have the type field of one.
        describe("object that looks like a term", () => {
          it("float", () => {
            assert.equal(
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              serialize({type: "float", value: 'a"b'}),
              '[4,"fa\\"b"]',
            );
          });

          describe("reference", () => {
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            const build = (fields) => ({
              type: "reference",
              node: "n",
              creation: 1,
              idWords: [2],
              ...fields,
            });

            it("fields of other types", () => {
              const objects = [
                [{node: 5}, '{"t":"r","n":5,"c":1,"i":[2]}'],
                [{node: null}, '{"t":"r","n":null,"c":1,"i":[2]}'],
                [{creation: "x"}, '{"t":"r","n":"jn","c":"jx","i":[2]}'],
                [{creation: null}, '{"t":"r","n":"jn","c":null,"i":[2]}'],
                [
                  {idWords: ["x", null]},
                  '{"t":"r","n":"jn","c":1,"i":["jx",null]}',
                ],
              ];

              for (const [fields, expected] of objects) {
                assert.equal(serialize(build(fields)), `[4,${expected}]`);
              }
            });

            it("missing fields", () => {
              const objects = [
                {node: undefined},
                {creation: undefined},
                {idWords: [undefined]},
              ];

              for (const fields of objects) {
                assert.throw(
                  () => serialize(build(fields)),
                  HologramRuntimeError,
                  'type "undefined" is not supported by the serializer',
                );
              }
            });

            it("object in a field", () => {
              assert.throw(
                () => serialize(build({node: {}})),
                HologramRuntimeError,
                'type "object" is not supported by the serializer',
              );
            });
          });
        });

        describe("string", () => {
          it("top-level", () => {
            const term = 'x"yz';
            const expected = '[4,"jx\\"yz"]';

            assert.equal(serialize(term), expected);
          });

          it("nested", () => {
            const term = {a: 'x"yz', b: 2};
            const expected = '[4,{"a":"jx\\"yz","b":"i2"}]';

            assert.equal(serialize(term), expected);
          });
        });
      });

      describe("not supported", () => {
        describe("BigInt, to the server", () => {
          it("top-level", () => {
            assert.throw(
              () => serialize(123n),
              HologramRuntimeError,
              'type "bigint" is not supported by the serializer',
            );
          });

          it("nested", () => {
            assert.throw(
              () => serialize({a: 123n}),
              HologramRuntimeError,
              'type "bigint" is not supported by the serializer',
            );
          });
        });

        describe("boolean, to the server", () => {
          it("top-level", () => {
            assert.throw(
              () => serialize(true),
              HologramRuntimeError,
              'type "boolean" is not supported by the serializer',
            );
          });

          it("nested", () => {
            assert.throw(
              () => serialize({a: true}),
              HologramRuntimeError,
              'type "boolean" is not supported by the serializer',
            );
          });
        });

        describe("undefined", () => {
          it("top-level", () => {
            assert.throw(
              () => serialize(undefined),
              HologramRuntimeError,
              'type "undefined" is not supported by the serializer',
            );
          });

          it("nested", () => {
            assert.throw(
              () => serialize({a: undefined}),
              HologramRuntimeError,
              'type "undefined" is not supported by the serializer',
            );
          });

          it("in an array", () => {
            assert.throw(
              () => serialize([undefined]),
              HologramRuntimeError,
              'type "undefined" is not supported by the serializer',
            );
          });
        });
      });
    });

    describe("deeply nested terms", () => {
      // The text each shape of deepTermFixture() puts before and after the nested term's own.
      const affixes = {
        improperList: ['{"t":"il","d":[', ',"i1"]}'],
        list: ['{"t":"l","d":[', "]}"],
        mapKey: ['{"t":"m","d":[[', ',"i1"]]}'],
        mapValue: ['{"t":"m","d":[["aa",', "]]}"],
        nativeRecord: [
          '{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ax",',
          '],["ay","i1"]]}',
        ],
        tuple: ['{"t":"t","d":[', "]}"],
      };

      const expectedText = (shape, depth) =>
        `[4,${affixes[shape][0].repeat(depth)}"i1"${affixes[shape][1].repeat(depth)}]`;

      for (const shape of Object.keys(affixes)) {
        for (const destination of ["server", "client"]) {
          it(`${shape}, to the ${destination}`, () => {
            const result = serialize(deepTermFixture(shape), destination);

            // Not assert.equal(), as a failure would print both texts
            assert.isTrue(result === expectedText(shape, DEEP_NESTING));
          });
        }

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [99, 100, 101, 102, 200, 201]) {
            assert.equal(
              serialize(deepTermFixture(shape, {depth})),
              expectedText(shape, depth),
            );
          }
        });
      }

      it("every kind of term around the 100th level", () => {
        const leaves = [
          [Type.list(), '{"t":"l","d":[]}'],
          [Type.tuple([]), '{"t":"t","d":[]}'],
          [Type.map(), '{"t":"m","d":[]}'],
          [Type.atom("a"), '"aa"'],
          [Type.bitstring("a"), '"sa"'],
          [Type.float(1.5), '"f1.5"'],
          [
            Type.reference("my_node@my_host", 4, [3, 2, 1]),
            '{"t":"r","n":"jmy_node@my_host","c":4,"i":[3,2,1]}',
          ],
          [
            Type.functionCapture("MyModule", "my_fun", 2, [], contextFixture()),
            `"cMyModule${DELIMITER}my_fun${DELIMITER}2"`,
          ],
          [{}, "{}"],
          [{t: "t", b: "t"}, '{"t":"t","b":"jt"}'],
          [null, "null"],
          [new Number(1), "1"],
          [new Date(0), '"j1970-01-01T00:00:00.000Z"'],
        ];

        for (const [leaf, leafText] of leaves) {
          for (const depth of [99, 100, 101, 200]) {
            assert.equal(
              serialize(deepTermFixture("tuple", {depth, leaf})),
              expectedText("tuple", depth).replace('"i1"', () => leafText),
            );
          }
        }
      });

      // It's written as the value it wraps, so what it holds is never read.
      it("wrapped primitive value that holds itself", () => {
        const leaf = new Number(1);
        leaf.self = leaf;

        assert.equal(
          serialize(deepTermFixture("tuple", {depth: 150, leaf})),
          expectedText("tuple", 150).replace('"i1"', "1"),
        );
      });

      it("plain object", () => {
        let term = 1.5;

        for (let i = 0; i < DEEP_NESTING; ++i) {
          term = {a: term};
        }

        const expected = `[4,${'{"a":'.repeat(DEEP_NESTING)}1.5${"}".repeat(DEEP_NESTING)}]`;

        assert.isTrue(serialize(term) === expected);
      });

      // A fun goes to the client by name, with the terms in its env.
      it("compiled fun, to the client", () => {
        // Each fun has its own uniq
        const serializeFuns = (depth) =>
          serialize(deepTermFixture("compiledFun", {depth}), "client")
            .slice(3, -1)
            .replace(/"u":\d+/g, '"u":0');

        const [before, after] = serializeFuns(1).split(/"i1"(?=]})/);

        const expected = `${before.repeat(DEEP_NESTING)}"i1"${after.repeat(DEEP_NESTING)}`;

        assert.isTrue(serializeFuns(DEEP_NESTING) === expected);
      });

      it("the same nested term in several places", () => {
        const term = deepTermFixture("list", {depth: 250});
        const text = serialize(term).slice(3, -1);

        assert.equal(
          serialize([term, {a: term}, term]),
          `[4,{"t":"t","d":[${text},{"a":${text}},${text}]}]`,
        );
      });

      it("new objects given by toJSON() and getters", () => {
        let term = 1.5;

        for (let i = 0; i < 250; ++i) {
          const nested = term;

          term =
            i % 2 === 0
              ? {toJSON: () => ({a: nested})}
              : {
                  get a() {
                    return {a: nested};
                  },
                };
        }

        // A getter adds two levels, its own object and the one it gives
        const depth = 125 + 2 * 125;
        const expected = `[4,${'{"a":'.repeat(depth)}1.5${"}".repeat(depth)}]`;

        assert.equal(serialize(term), expected);
      });

      it("JS array with its own iterator, shallow and past the 100th level", () => {
        const array = [1];

        array[Symbol.iterator] = function* () {
          yield 2;
        };

        let deep = array;
        for (let i = 0; i < 150; ++i) deep = {a: deep};

        // The same value without the iterator
        const plain = (term) => JSON.parse(JSON.stringify(term));

        assert.equal(serialize({toJSON: () => array}), serialize([1]));
        assert.equal(serialize(deep), serialize(plain(deep)));
      });

      // The object is at the 100th level, so the first run cuts it before its getter runs.
      it("getter that changes its object's keys, at the 100th level", () => {
        const wrap = (leaf) => {
          let term = leaf;
          for (let i = 0; i < 100; ++i) term = [term];
          return term;
        };

        const leaf = {
          get a() {
            delete this.a;
            this.c = 3;
            return 1;
          },
          b: 2,
        };

        assert.equal(serialize(wrap(leaf)), serialize(wrap({a: 1, b: 2})));
      });

      // The walk must ask toJSON() for the same key each time, or it doesn't know the result.
      it("new containers given by toJSON() in every kind of container", () => {
        const wrappers = {
          ...affixes,
          plainObject: ['{"a":', "}"],
        };

        const wrap = {
          improperList: (term) => Type.improperList([term, Type.integer(1)]),
          list: (term) => Type.list([term]),
          mapKey: (term) => Type.map([[term, Type.integer(1)]]),
          mapValue: (term) => Type.map([[Type.atom("a"), term]]),
          nativeRecord: (term) => nativeRecordFixture([term, Type.integer(1)]),
          plainObject: (term) => ({a: term}),
          tuple: (term) => Type.tuple([term]),
        };

        for (const shape of Object.keys(wrap)) {
          let term = Type.integer(1);

          for (let i = 0; i < 250; ++i) {
            const nested = term;
            const container = {toJSON: () => wrap[shape](nested)};

            // Only a term can be a map key
            term = shape === "mapKey" ? wrap[shape](nested) : container;
          }

          const [before, after] = wrappers[shape];
          const expected = `[4,${before.repeat(250)}"i1"${after.repeat(250)}]`;

          assert.equal(serialize(term), expected, shape);
        }
      });

      it("a value that can't be serialized", () => {
        assert.throw(
          () => serialize(deepTermFixture("mapValue", {leaf: true})),
          HologramRuntimeError,
          'type "boolean" is not supported by the serializer',
        );
      });
    });

    describe("value that contains itself", () => {
      it("object", () => {
        const term = {};
        term.a = [term, term];

        assert.throw(() => serialize(term), TypeError, "cyclic value");
      });

      it("through toJSON()", () => {
        const term = {toJSON: () => ({a: term})};

        assert.throw(() => serialize(term), TypeError, "cyclic value");
      });

      // Every object a value like this gives is new, so no cycle is ever found.
      it("without end, in new objects", function () {
        // It goes through a million objects before it raises
        this.timeout(20_000);

        const build = () => ({
          get a() {
            return build();
          },
        });

        assert.throw(
          () => serialize(build()),
          RangeError,
          "value is nested too deeply",
        );
      });
    });
  });
});
