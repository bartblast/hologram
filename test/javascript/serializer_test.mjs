"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
} from "./support/helpers.mjs";

import Deserializer from "../../assets/js/deserializer.mjs";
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
                '[4,{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":"jdate_to_string","capturedModule":"jCalendar.ISO","clauses":{"t":"t","d":["u(param) => Type.integer(param)","u(param) => Type.bitstring(param)"]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{}},"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}]';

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
                '[4,{"a":{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":"jdate_to_string","capturedModule":"jCalendar.ISO","clauses":{"t":"t","d":["u(param) => Type.integer(param)","u(param) => Type.bitstring(param)"]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{}},"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}}]';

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

          it("server destination", () => {
            assert.throw(
              () => serialize(compiledFunFixture(), "server"),
              HologramRuntimeError,
              "cannot serialize function: not a named function capture",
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
                '[4,{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":null,"capturedModule":null,"clauses":{"t":"t","d":[{"params":"u(_context) => [Type.variablePattern(\\"x\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_a\\"); }"},{"params":"u(_context) => [Type.variablePattern(\\"y\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_b\\"); }"}]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{"x":"i10","y":"i20"}},"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}]';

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
                '[4,{"a":{"type":"janonymous_function","arity":"i4","asyncClauses":null,"capturedFunction":null,"capturedModule":null,"clauses":{"t":"t","d":[{"params":"u(_context) => [Type.variablePattern(\\"x\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_a\\"); }"},{"params":"u(_context) => [Type.variablePattern(\\"y\\")]","guards":{"t":"t","d":[]},"body":"u(_context) => { return Type.atom(\\"expr_b\\"); }"}]},"context":{"module":"aElixir.MyModule","stacktrace":null,"vars":{"x":"i10","y":"i20"}},"name":null,"uniq":"i1","env":null,"index":null,"lambda":null,"newUniq":null,"oldIndex":null,"oldUniq":null}}]';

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
            const term = Type.pid(NodeTable.CLIENT_NODE, [11, 222, 0]);

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize PID: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,"phologram_client${DELIMITER}11,222,0"]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.pid(NodeTable.CLIENT_NODE, [11, 222, 0]),
            };

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize PID: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,{"a":"phologram_client${DELIMITER}11,222,0"}]`;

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
            const term = Type.port(NodeTable.CLIENT_NODE, [11, 0]);

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize port: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,"ohologram_client${DELIMITER}11,0"]`;

              assert.equal(serialize(term, "client"), expected);
            });
          });

          describe("nested", () => {
            const term = {
              a: Type.port(NodeTable.CLIENT_NODE, [11, 0]),
            };

            it("server destination", () => {
              assert.throw(
                () => serialize(term, "server"),
                HologramRuntimeError,
                "cannot serialize port: origin is client but destination is server",
              );
            });

            it("client destination", () => {
              const expected = `[4,{"a":"ohologram_client${DELIMITER}11,0"}]`;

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
        });
      });
    });
  });
});
