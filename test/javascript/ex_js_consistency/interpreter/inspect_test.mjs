"use strict";

import {
  assert,
  assertBoxedError,
  assertRaisedReason,
  buildCaseClauseErrorMsg,
  buildFunctionClauseErrorMsg,
  contextFixture,
  DEEP_NESTING,
  defineInspectFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  raiseWithFrames,
  resetNodeTable,
  sinon,
} from "../../support/helpers.mjs";

import {UNICODE_LITERALS} from "../../support/unicode_runs.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import CallStack from "../../../../assets/js/erts/call_stack.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import * as Elixir_Exception from "../../../../assets/js/elixir/exception.mjs";
import * as Elixir_Inspect_Hologram_Query from "../../../../assets/js/elixir/inspect/hologram/query.mjs";
import * as Elixir_IO from "../../../../assets/js/elixir/io.mjs";
import Erlang from "../../../../assets/js/erlang/erlang.mjs";
import Erlang_Re from "../../../../assets/js/erlang/re.mjs";
import HologramBoxedError from "../../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../../assets/js/errors/interpreter_error.mjs";
import Inspector from "../../../../assets/js/inspector.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Model from "../../../../assets/js/model.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Printing a name that the compiler generated asks the tokenizer about it.
ERTS.unicodeLiterals = UNICODE_LITERALS;

const ENTITY_MODULE_5 = "Hologram.Test.Fixtures.Entity.Module5";

const MODULE_3 = "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3";

const MODULE_4 = "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4";

const MODULE_5 = "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module5";

const MODULE_6 = "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6";

// The struct types of the inspect() tests, with JS versions of the implementations of the Elixir
// consistency tests' fixtures. The one of Date gives only the text of the default calendar, and the one
// of Hologram.Entity.Metadata only the text of an empty one.
const INSPECT_FIXTURE = {
  implementations: {
    Date: (term) => {
      const [year, month, day] = ["year", "month", "day"].map((name) =>
        Interpreter.inspect(Type.mapGet(term, Type.atom(name))),
      );

      const paddedMonth = month.padStart(2, "0");
      const paddedDay = day.padStart(2, "0");

      return Type.bitstring(`~D[${year}-${paddedMonth}-${paddedDay}]`);
    },
    "Hologram.Entity.Metadata": () =>
      Type.bitstring("#Hologram.Entity.Metadata<>"),
    [MODULE_4]: (term, opts) => {
      const value = Type.mapGet(term, Type.atom("value"));
      const result = Inspector.toDocWithOpts(value, opts);

      return Type.tuple([
        Type.cons(
          Type.bitstring("#Module4<"),
          Type.cons(result.doc, Type.bitstring(">")),
        ),
        result.opts,
      ]);
    },
    [MODULE_5]: (term, opts) => {
      const result = Type.mapGet(term, Type.atom("result"));

      if (!Interpreter.isStrictlyEqual(result, Type.atom("hex"))) return result;

      return Type.tuple([
        Type.bitstring("hex"),
        Type.mapPut(opts, Type.atom("base"), Type.atom("hex")),
      ]);
    },
    [MODULE_6]: (term) => {
      const [kind, reason] = ["kind", "reason"].map((name) =>
        Type.mapGet(term, Type.atom(name)),
      );

      return Erlang["raise/3"](kind, reason, Type.list());
    },
    "Hologram.Query": Elixir_Inspect_Hologram_Query["inspect/2"],
    "MyApp.NotLoaded": null,
  },
  structFields: {
    Date: ["calendar", "day", "month", "year"],
    [ENTITY_MODULE_5]: [
      "__meta__",
      "a",
      "a_id",
      "b",
      "b_id",
      "created_at",
      "id",
      "server_created_at",
      "server_created_seq",
      "server_updated_at",
      "server_updated_seq",
      "updated_at",
    ],
    "Hologram.Entity.Metadata": [
      "attribute_ops",
      "claim",
      "relationship_ops",
      "revisions",
      "stamp",
      "waiting",
    ],
    "Hologram.Entity.NotIncluded": ["__meta__"],
    RuntimeError: ["__exception__", "message"],
    [MODULE_3]: ["b", "a"],
    [MODULE_4]: ["value"],
    [MODULE_5]: ["result"],
    [MODULE_6]: ["kind", "nested", "reason"],
    "MyApp.NotLoaded": ["a"],
  },
};

function module3Fixture(b, a = Type.integer(2)) {
  return Type.struct(MODULE_3, [
    [Type.atom("a"), a],
    [Type.atom("b"), b],
  ]);
}

function module4Fixture(value = Type.nil()) {
  return Type.struct(MODULE_4, [[Type.atom("value"), value]]);
}

function module5Fixture(result) {
  return Type.struct(MODULE_5, [[Type.atom("result"), result]]);
}

function module6Fixture(kind, reason, nested = Type.nil()) {
  return Type.struct(MODULE_6, [
    [Type.atom("kind"), Type.atom(kind)],
    [Type.atom("nested"), nested],
    [Type.atom("reason"), reason],
  ]);
}

// A boxed query struct of the MyApp.Task entity type, with the given fields in place of the defaults.
function queryFixture(fields = {}) {
  const values = {
    cardinality: Type.atom("set"),
    entity: Type.alias("MyApp.Task"),
    filter: Type.list(),
    include: Type.map(),
    skip: Type.nil(),
    sort: Type.list(),
    source: Type.nil(),
    take: Type.nil(),
    trust: Type.boolean(false),
    ...fields,
  };

  return Type.struct(
    "Hologram.Query",
    Object.entries(values).map(([name, value]) => [Type.atom(name), value]),
  );
}

// A query with a filter on a list of integers and a take.
function filteredQueryFixture() {
  return queryFixture({
    filter: Type.list([
      Type.tuple([
        Type.atom("priority"),
        Type.atom("in"),
        Type.list([Type.integer(255)]),
      ]),
    ]),
    take: Type.integer(20),
  });
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/interpreter/inspect_test.exs
// Always update both together.

describe("inspect()", () => {
  let undefineInspectFixture;

  before(() => {
    undefineInspectFixture = defineInspectFixture(INSPECT_FIXTURE);
  });

  after(() => {
    undefineInspectFixture();
  });

  describe("anonymous function", () => {
    const context = contextFixture();

    describe("compiled fun", () => {
      const compiledFun = (module, name) =>
        Type.compiledFunction(module, name, 1, 3, 111932525, [], (x) => x);

      it("defined in a function definition of an Erlang module", () => {
        const fun = compiledFun(Type.atom("u"), "-a/1-fun-0-");

        assert.equal(
          Interpreter.inspect(fun),
          "#Function<3.111932525/1 in :u.a/1>",
        );
      });

      it("defined in a function definition of an Elixir module", () => {
        const fun = compiledFun(Type.alias("MyModule"), "-my_fun/2-fun-0-");

        assert.equal(
          Interpreter.inspect(fun),
          "#Function<3.111932525/1 in MyModule.my_fun/2>",
        );
      });

      it("defined in a function definition whose name needs quoting", () => {
        const fun = compiledFun(Type.atom("u"), "-my fun/1-fun-0-");

        assert.equal(
          Interpreter.inspect(fun),
          '#Function<3.111932525/1 in :u."my fun"/1>',
        );
      });

      it("defined in a function definition whose name holds a slash", () => {
        const fun = compiledFun(Type.atom("u"), "-a/b/1-fun-0-");

        assert.equal(
          Interpreter.inspect(fun),
          '#Function<3.111932525/1 in :u."a/b"/1>',
        );
      });

      it("in a module whose name needs quoting", () => {
        const fun = compiledFun(Type.atom("my mod"), "-a/1-fun-0-");

        assert.equal(
          Interpreter.inspect(fun),
          '#Function<3.111932525/1 in :"my mod".a/1>',
        );
      });

      // fun a/1 of a local function
      it("whose lambda is a function of the module", () => {
        const fun = compiledFun(Type.atom("u"), "a");

        assert.equal(
          Interpreter.inspect(fun),
          "#Function<3.111932525/1 in :u.a>",
        );
      });

      // fun Fact(0) -> 1; Fact(N) -> N * Fact(N - 1) end in named/1
      it("named fun", () => {
        const fun = compiledFun(Type.atom("u"), "-named/1-Fact/1-0-");

        assert.equal(
          Interpreter.inspect(fun),
          '#Function<3.111932525/1 in :u."-named/1-Fact/1-0-">',
        );
      });

      it("whose code the page doesn't hold", () => {
        const fun = Type.compiledFunction(
          Type.atom("inspect_test_no_code"),
          null,
          1,
          0,
          123,
          [],
          Interpreter.PENDING_LAMBDA,
        );

        assert.equal(
          Interpreter.inspect(fun),
          "#Function<0.123/1 in :inspect_test_no_code>",
        );
      });

      it("made before its code was known, once the code is there", () => {
        const fun = Type.compiledFunction(
          Type.atom("inspect_test_late_code"),
          null,
          1,
          0,
          123,
          [],
          Interpreter.PENDING_LAMBDA,
        );

        Interpreter.defineCompiledLambda(
          "inspect_test_late_code",
          "-a/1-fun-0-",
          1,
          0,
          123,
          (x) => x,
        );

        assert.equal(
          Interpreter.inspect(fun),
          "#Function<0.123/1 in :inspect_test_late_code.a/1>",
        );
      });
    });

    it("remote function capture", () => {
      const anonFun = Type.functionCapture("MyModule", "my_fun", 2, context);

      assert.equal(Interpreter.inspect(anonFun), "&MyModule.my_fun/2");
    });

    it("remote function capture, Erlang module", () => {
      const anonFun = Interpreter.buildFunctionCapture(
        Type.atom("lists"),
        Type.atom("map"),
        2,
      );

      assert.equal(Interpreter.inspect(anonFun), "&:lists.map/2");
    });

    it("remote function capture, Erlang module whose name needs quoting", () => {
      const anonFun = Interpreter.buildFunctionCapture(
        Type.atom("a-b"),
        Type.atom("c"),
        1,
      );

      assert.equal(Interpreter.inspect(anonFun), '&:"a-b".c/1');
    });

    it("remote function capture, Elixir module that isn't an alias", () => {
      const anonFun = Interpreter.buildFunctionCapture(
        Type.atom("Elixir.a-b"),
        Type.atom("c"),
        1,
      );

      assert.equal(Interpreter.inspect(anonFun), '&:"Elixir.a-b".c/1');
    });

    it("remote function capture, function whose name needs quoting", () => {
      const anonFun = Interpreter.buildFunctionCapture(
        Type.alias("MyModule"),
        Type.atom("foo bar"),
        1,
      );

      assert.equal(Interpreter.inspect(anonFun), '&MyModule."foo bar"/1');
    });

    it("remote function capture, operator", () => {
      const anonFun = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("+"),
        2,
      );

      assert.equal(Interpreter.inspect(anonFun), "&:erlang.+/2");
    });
  });

  describe("atom", () => {
    it("true", () => {
      const result = Interpreter.inspect(Type.boolean(true));
      assert.equal(result, "true");
    });

    it("false", () => {
      const result = Interpreter.inspect(Type.boolean(false));
      assert.equal(result, "false");
    });

    it("nil", () => {
      const result = Interpreter.inspect(Type.nil());
      assert.equal(result, "nil");
    });

    it("module alias", () => {
      const result = Interpreter.inspect(Type.alias("Aaa.Bbb"));
      assert.equal(result, "Aaa.Bbb");
    });

    it("module alias naming Elixir itself", () => {
      const result = Interpreter.inspect(Type.alias("Elixir.Aaa"));
      assert.equal(result, "Elixir.Elixir.Aaa");
    });

    it("non-boolean and non-nil", () => {
      const result = Interpreter.inspect(Type.atom("abc"));
      assert.equal(result, ":abc");
    });

    it("name that isn't a valid identifier", () => {
      const result = Interpreter.inspect(Type.atom("aaa bbb"));
      assert.equal(result, ':"aaa bbb"');
    });

    it("operator", () => {
      const result = Interpreter.inspect(Type.atom("<>"));
      assert.equal(result, ":<>");
    });
  });

  describe("bitstring", () => {
    describe("text", () => {
      it("empty", () => {
        const result = Interpreter.inspect(Type.bitstring(""));
        assert.equal(result, '""');
      });

      it("ASCII", () => {
        const result = Interpreter.inspect(Type.bitstring("abc"));
        assert.equal(result, '"abc"');
      });

      // Client-only: Elixir can't build a string holding a lone surrogate.
      it("lone surrogate", () => {
        const result = Interpreter.inspect(Type.bitstring("\uD83D"));
        assert.equal(result, '"\uFFFD"');
      });

      it("Unicode", () => {
        const result = Interpreter.inspect(Type.bitstring("全息图"));
        assert.equal(result, '"全息图"');
      });

      it("characters shown as escape sequences", () => {
        const result = Interpreter.inspect(
          Type.bitstring("\x07\x08\x09\x0A\x0B\x0C\x0D\x1B\x7F"),
        );

        assert.equal(result, '"\\a\\b\\t\\n\\v\\f\\r\\e\\d"');
      });

      it("quote and backslash", () => {
        const result = Interpreter.inspect(Type.bitstring('"\\'));
        assert.equal(result, '"\\"\\\\"');
      });

      it("invisible characters shown as unicode escapes", () => {
        const result = Interpreter.inspect(
          Type.bitstring("\u00A0\u200B\uFEFF"),
        );

        assert.equal(result, '"\\u00A0\\u200B\\uFEFF"');
      });

      it("an interpolation opener is escaped", () => {
        const result = Interpreter.inspect(Type.bitstring("#{"));
        assert.equal(result, '"\\#{"');
      });

      it("a hash that doesn't open an interpolation is not escaped", () => {
        const result = Interpreter.inspect(Type.bitstring("a#b"));
        assert.equal(result, '"a#b"');
      });

      it("non-printable", () => {
        const result = Interpreter.inspect(Type.bitstring("a\x01b"));
        assert.equal(result, "<<97, 1, 98>>");
      });
    });

    describe("bytes", () => {
      it("that can be encoded as text", () => {
        // "abc"
        const result = Interpreter.inspect(Bitstring.fromBytes([97, 98, 99]));
        assert.equal(result, '"abc"');
      });

      it("byte-aligned, single", () => {
        const result = Interpreter.inspect(Bitstring.fromBytes([255]));
        assert.equal(result, "<<255>>");
      });

      it("byte-aligned, multiple", () => {
        const result = Interpreter.inspect(Bitstring.fromBytes([255, 254]));
        assert.equal(result, "<<255, 254>>");
      });

      it("not byte-aligned, single", () => {
        const result = Interpreter.inspect(Type.bitstring([1, 1]));
        assert.equal(result, "<<3::size(2)>>");
      });

      it("not byte-aligned, multiple", () => {
        const result = Interpreter.inspect(
          // prettier-ignore
          Type.bitstring([
              1, 1, 0, 0, 1, 1, 0, 0,
              1, 0, 1, 0, 1, 0, 1, 0,
              1, 1,
            ]),
        );

        assert.equal(result, "<<204, 170, 3::size(2)>>");
      });
    });
  });

  describe("float", () => {
    it("integer-representable", () => {
      const result = Interpreter.inspect(Type.float(123.0));
      assert.equal(result, "123.0");
    });

    it("not integer-representable", () => {
      const result = Interpreter.inspect(Type.float(123.45));
      assert.equal(result, "123.45");
    });

    it("whole float below 1.0e16", () => {
      const result = Interpreter.inspect(Type.float(1.0e15));
      assert.equal(result, "1000000000000000.0");
    });

    it("large float", () => {
      const result = Interpreter.inspect(Type.float(1.0e16));
      assert.equal(result, "1.0e16");
    });

    it("very large float", () => {
      const result = Interpreter.inspect(Type.float(1.5e300));
      assert.equal(result, "1.5e300");
    });

    it("small float", () => {
      const result = Interpreter.inspect(Type.float(1.0e-7));
      assert.equal(result, "1.0e-7");
    });

    it("negative zero", () => {
      const result = Interpreter.inspect(Type.float(-0.0));
      assert.equal(result, "-0.0");
    });

    // Client-only: the server has no non-finite floats.
    it("non-finite floats", () => {
      assert.equal(Interpreter.inspect(Type.float(Infinity)), "Infinity");
      assert.equal(Interpreter.inspect(Type.float(-Infinity)), "-Infinity");
      assert.equal(Interpreter.inspect(Type.float(NaN)), "NaN");
    });
  });

  it("integer", () => {
    const result = Interpreter.inspect(Type.integer(123));
    assert.equal(result, "123");
  });

  describe("list", () => {
    it("empty", () => {
      const result = Interpreter.inspect(Type.list());
      assert.equal(result, "[]");
    });

    it("proper", () => {
      const result = Interpreter.inspect(
        Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.equal(result, "[1, 2, 3]");
    });

    it("improper", () => {
      const result = Interpreter.inspect(
        Type.improperList([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.equal(result, "[1, 2 | 3]");
    });

    describe("charlist", () => {
      it("printable characters", () => {
        const term = Type.list([
          Type.integer(97),
          Type.integer(98),
          Type.integer(99),
        ]);

        assert.equal(Interpreter.inspect(term), '~c"abc"');
      });

      it("characters shown as escape sequences", () => {
        const term = Type.list([7, 8, 9, 10, 11, 12, 13, 27].map(Type.integer));

        assert.equal(Interpreter.inspect(term), '~c"\\a\\b\\t\\n\\v\\f\\r\\e"');
      });

      it("quote and backslash", () => {
        const term = Type.list([34, 92].map(Type.integer));

        assert.equal(Interpreter.inspect(term), '~c"\\"\\\\"');
      });

      it("an interpolation opener is escaped", () => {
        const term = Type.list([35, 123].map(Type.integer));

        assert.equal(Interpreter.inspect(term), '~c"\\#{"');
      });

      it("a hash that doesn't open an interpolation is not escaped", () => {
        const term = Type.list([97, 35, 98].map(Type.integer));

        assert.equal(Interpreter.inspect(term), '~c"a#b"');
      });

      it("a non-printable character keeps the list form", () => {
        const term = Type.list([104, 105, 0].map(Type.integer));

        assert.equal(Interpreter.inspect(term), "[104, 105, 0]");
      });

      it("a codepoint above ASCII keeps the list form", () => {
        const term = Type.list([104, 105, 233].map(Type.integer));

        assert.equal(Interpreter.inspect(term), "[104, 105, 233]");
      });

      it("an improper list keeps the list form", () => {
        const term = Type.improperList([104, 105].map(Type.integer));

        assert.equal(Interpreter.inspect(term), "[104 | 105]");
      });
    });

    describe("keyword list", () => {
      it("single item", () => {
        const term = Type.keywordList([[Type.atom("a"), Type.integer(1)]]);

        const result = Interpreter.inspect(term);

        assert.equal(result, "[a: 1]");
      });

      it("multiple items", () => {
        const term = Type.keywordList([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]);

        const result = Interpreter.inspect(term);

        assert.equal(result, "[a: 1, b: 2]");
      });

      it("nil key", () => {
        const term = Type.keywordList([[Type.nil(), Type.integer(1)]]);

        assert.equal(Interpreter.inspect(term), "[nil: 1]");
      });

      it("true key", () => {
        const term = Type.keywordList([[Type.boolean(true), Type.integer(1)]]);

        assert.equal(Interpreter.inspect(term), "[true: 1]");
      });

      it("false key", () => {
        const term = Type.keywordList([[Type.boolean(false), Type.integer(1)]]);

        assert.equal(Interpreter.inspect(term), "[false: 1]");
      });

      it("alias key", () => {
        const term = Type.keywordList([
          [Type.atom("a"), Type.integer(1)],
          [Type.alias("Aaa.Bbb"), Type.integer(2)],
        ]);

        assert.equal(Interpreter.inspect(term), "[{:a, 1}, {Aaa.Bbb, 2}]");
      });

      it("capitalized key that isn't an alias", () => {
        const term = Type.keywordList([[Type.atom("Aaa"), Type.integer(1)]]);

        assert.equal(Interpreter.inspect(term), "[Aaa: 1]");
      });

      it("key that isn't a valid identifier", () => {
        const term = Type.keywordList([
          [Type.atom("aaa bbb"), Type.integer(1)],
        ]);

        assert.equal(Interpreter.inspect(term), '["aaa bbb": 1]');
      });
    });
  });

  describe("map", () => {
    // The seeded atoms number __struct__ before __exception__ (see root_hooks.mjs), so the map
    // lists them against their name order.
    const map = Type.map([
      [Type.atom("__exception__"), Type.integer(1)],
      [Type.atom("__struct__"), Type.integer(2)],
    ]);

    it("empty", () => {
      const result = Interpreter.inspect(Type.map());
      assert.equal(result, "%{}");
    });

    it("with atom keys", () => {
      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.bitstring("xyz")],
      ]);

      const result = Interpreter.inspect(map);

      assert.equal(result, '%{a: 1, b: "xyz"}');
    });

    it("with an alias key", () => {
      const map = Type.map([[Type.alias("Aaa.Bbb"), Type.integer(1)]]);

      const result = Interpreter.inspect(map);

      assert.equal(result, "%{Aaa.Bbb => 1}");
    });

    it("with a key that isn't a valid identifier", () => {
      const map = Type.map([[Type.atom("aaa bbb"), Type.integer(1)]]);

      const result = Interpreter.inspect(map);

      assert.equal(result, '%{"aaa bbb": 1}');
    });

    it("with non-atom keys", () => {
      const map = Type.map([
        [Type.integer(9), Type.bitstring("xyz")],
        [Type.bitstring("abc"), Type.float(2.3)],
      ]);

      const result = Interpreter.inspect(map);

      assert.equal(result, '%{9 => "xyz", "abc" => 2.3}');
    });

    it("sort_maps opt is not defined", () => {
      const result = Interpreter.inspect(map);

      assert.equal(result, "%{__struct__: 2, __exception__: 1}");
    });

    it("sort_maps opt is set to true", () => {
      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      const result = Interpreter.inspect(map, opts);

      assert.equal(result, "%{__exception__: 1, __struct__: 2}");
    });

    it("sort_maps opt is set to false", () => {
      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(false)]]),
        ],
      ]);

      const result = Interpreter.inspect(map, opts);

      assert.equal(result, "%{__struct__: 2, __exception__: 1}");
    });

    describe("structs", () => {
      // The keys are sorted, as their order on the server depends on the VM
      const sortedMaps = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
      ]);

      describe("range", () => {
        it("step == 1", () => {
          const result = Interpreter.inspect(Type.range(123, 234, 1));
          assert.equal(result, "123..234");
        });

        it("step == 1, first == last", () => {
          const result = Interpreter.inspect(Type.range(1, 1, 1));
          assert.equal(result, "1..1");
        });

        it("step == 1, first > last", () => {
          const result = Interpreter.inspect(Type.range(10, 1, 1));
          assert.equal(result, "10..1//1");
        });

        it("step > 1", () => {
          const result = Interpreter.inspect(Type.range(123, 234, 345));
          assert.equal(result, "123..234//345");
        });

        it("step == -1, first > last", () => {
          const result = Interpreter.inspect(Type.range(10, 1, -1));
          assert.equal(result, "10..1//-1");
        });

        it("step == -1, first < last", () => {
          const result = Interpreter.inspect(Type.range(1, 10, -1));
          assert.equal(result, "1..10//-1");
        });

        it("step < -1", () => {
          const result = Interpreter.inspect(Type.range(10, 1, -2));
          assert.equal(result, "10..1//-2");
        });

        it("missing key", () => {
          const term = Type.mapDelete(Type.range(1, 10, 1), Type.atom("step"));

          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: Range, first: 1, last: 10}",
          );
        });

        it("extra key", () => {
          const term = Type.mapPut(
            Type.range(1, 10, 1),
            Type.atom("extra"),
            Type.integer(2),
          );

          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: Range, extra: 2, first: 1, last: 10, step: 1}",
          );
        });
      });

      const atom = Type.atom;
      const integer = Type.integer;
      const list = Type.list;
      const map = Type.map;
      const tuple = Type.tuple;

      it("struct with an implementation", () => {
        const term = module4Fixture(tuple([integer(1), Type.bitstring("a")]));

        assert.equal(Interpreter.inspect(term), '#Module4<{1, "a"}>');
      });

      it("struct without an implementation, prints the fields in the order of defstruct", () => {
        assert.equal(
          Interpreter.inspect(module3Fixture(integer(1))),
          `%${MODULE_3}{b: 1, a: 2}`,
        );
      });

      it("exception", () => {
        const term = Type.struct("RuntimeError", [
          [atom("__exception__"), Type.boolean(true)],
          [atom("message"), Type.bitstring("abc")],
        ]);

        assert.equal(
          Interpreter.inspect(term),
          '%RuntimeError{message: "abc"}',
        );
      });

      it("struct, missing key", () => {
        const term = Type.mapDelete(module3Fixture(Type.nil()), atom("b"));

        assert.equal(
          Interpreter.inspect(term, sortedMaps),
          `%{__struct__: ${MODULE_3}, a: 2}`,
        );
      });

      it("struct, extra key", () => {
        const term = Type.mapPut(
          module3Fixture(integer(1)),
          atom("c"),
          integer(3),
        );

        assert.equal(
          Interpreter.inspect(term, sortedMaps),
          `%{__struct__: ${MODULE_3}, a: 2, b: 1, c: 3}`,
        );
      });

      it("struct of an unknown type", () => {
        const term = Type.struct("MyApp.Unknown", [[atom("a"), integer(1)]]);

        assert.equal(
          Interpreter.inspect(term, sortedMaps),
          "%{__struct__: MyApp.Unknown, a: 1}",
        );
      });

      // Client-only: on the server every implementation is loaded.
      it("struct whose implementation isn't loaded", () => {
        const term = Type.struct("MyApp.NotLoaded", [[atom("a"), integer(1)]]);

        assert.equal(
          Interpreter.inspect(term, sortedMaps),
          "%{__struct__: MyApp.NotLoaded, a: 1}",
        );
      });

      // Client-only: on the server every implementation is loaded.
      it("struct whose implementation is loaded without inspect/2", () => {
        const term = Type.struct("MyApp.NotLoaded", [[atom("a"), integer(1)]]);

        Interpreter.defineManuallyPortedFunction(
          "Inspect.MyApp.NotLoaded",
          "short/1",
          "public",
          () => Type.bitstring("short"),
        );

        try {
          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: MyApp.NotLoaded, a: 1}",
          );
        } finally {
          delete globalThis.Elixir_Inspect_MyApp_NotLoaded;
        }
      });

      it("structs in other terms", () => {
        const struct = module4Fixture(integer(1));

        const term = list([
          struct,
          tuple([struct]),
          map([[atom("a"), struct]]),
          map([[struct, struct]]),
          Type.keywordList([[atom("b"), struct]]),
          Type.improperList([integer(2), struct]),
        ]);

        assert.equal(
          Interpreter.inspect(term),
          "[#Module4<1>, {#Module4<1>}, %{a: #Module4<1>}, %{#Module4<1> => #Module4<1>}, [b: #Module4<1>], [2 | #Module4<1>]]",
        );
      });

      it("structs in structs", () => {
        const term = module3Fixture(
          module4Fixture(module3Fixture(Type.range(1, 2, 1))),
          list([module4Fixture()]),
        );

        assert.equal(
          Interpreter.inspect(term),
          `%${MODULE_3}{b: #Module4<%${MODULE_3}{b: 1..2, a: 2}>, a: [#Module4<nil>]}`,
        );
      });

      it("struct in a query", () => {
        const date = Type.struct("Date", [
          [atom("calendar"), Type.alias("Calendar.ISO")],
          [atom("day"), integer(2)],
          [atom("month"), integer(1)],
          [atom("year"), integer(2026)],
        ]);

        const term = queryFixture({
          filter: list([tuple([atom("due_on"), atom(">"), date])]),
        });

        assert.equal(
          Interpreter.inspect(term),
          "%Hologram.Query{entity: MyApp.Task, filter: [{:due_on, :>, ~D[2026-01-02]}]}",
        );
      });

      it("entity", () => {
        const originalSync = globalThis.Hologram.sync;

        globalThis.Hologram.sync = {
          model: {
            [ENTITY_MODULE_5]: {
              attributes: {
                created_at: "datetime",
                id: "id",
                server_created_at: "datetime",
                server_created_seq: "integer",
                server_updated_at: "datetime",
                server_updated_seq: "integer",
                updated_at: "datetime",
              },
              enumValues: {},
              relationships: {
                a: {
                  optional: false,
                  toMany: false,
                  type: "Hologram.Test.Fixtures.Entity.Module3",
                },
                b: {optional: true, toMany: false, type: ENTITY_MODULE_5},
              },
              serverOnly: [],
            },
          },
        };

        Model.reset();

        try {
          const term = Model.box(ENTITY_MODULE_5, {
            a_id: "a1",
            b_id: null,
            created_at: null,
            id: "e1",
            server_created_at: null,
            server_created_seq: 1,
            server_updated_at: null,
            server_updated_seq: 2,
            updated_at: null,
          });

          assert.equal(
            Interpreter.inspect(term),
            `%${ENTITY_MODULE_5}{__meta__: #Hologram.Entity.Metadata<>, a: %Hologram.Entity.NotIncluded{__meta__: %{field: :a}}, a_id: "a1", b: %Hologram.Entity.NotIncluded{__meta__: %{field: :b}}, b_id: nil, created_at: nil, id: "e1", server_created_at: nil, server_created_seq: 1, server_updated_at: nil, server_updated_seq: 2, updated_at: nil}`,
          );
        } finally {
          globalThis.Hologram.sync = originalSync;
          Model.reset();
        }
      });

      it("struct whose implementation gives changed options, which what comes next follows", () => {
        const changing = module5Fixture(atom("hex"));
        const ten = integer(10);

        for (const [term, expected] of [
          [list([ten, changing, ten]), "[10, hex, 0xA]"],
          [tuple([changing, list([integer(1000)])]), "{hex, [0x3E8]}"],
          [
            Type.keywordList([
              [atom("a"), changing],
              [atom("b"), ten],
            ]),
            "[a: hex, b: 0xA]",
          ],
          [map([[changing, ten]]), "%{hex => 0xA}"],
          [list([list([changing]), ten]), "[[hex], 0xA]"],
          [list([module4Fixture(changing), ten]), "[#Module4<hex>, 0xA]"],
          [
            list([queryFixture({entity: changing, take: ten}), ten]),
            "[%Hologram.Query{entity: hex, take: 10}, 10]",
          ],
        ]) {
          assert.equal(Interpreter.inspect(term), expected);
        }
      });

      it("struct whose implementation gives the empty document", () => {
        const empty = module5Fixture(list());
        const one = integer(1);

        for (const [term, expected] of [
          [empty, ""],
          [list([empty]), "[]"],
          [list([one, empty, integer(2)]), "[1, 2]"],
          [list([empty, one]), "[1]"],
          [list([one, empty]), "[1]"],
          [list([empty, empty]), "[]"],
          [Type.improperList([one, empty]), "[1]"],
          [Type.improperList([empty, one]), "[1]"],
          [tuple([empty, map(), one]), "{%{}, 1}"],
          [
            Type.keywordList([
              [atom("a"), empty],
              [atom("b"), one],
            ]),
            "[a: , b: 1]",
          ],
        ]) {
          assert.equal(Interpreter.inspect(term), expected);
        }

        const limitedTerm = list([empty, one, integer(2), integer(3)]);

        assert.equal(
          Interpreter.inspect(
            limitedTerm,
            Type.keywordList([[atom("limit"), integer(2)]]),
          ),
          "[1, ...]",
        );
      });

      it("struct whose implementation gives something else than a document", () => {
        const foo = atom("foo");
        const one = integer(1);
        const text = Type.bitstring;
        const wrong = module5Fixture(foo);

        const breakDoc = (breakText, mode) =>
          tuple([atom("doc_break"), text(breakText), atom(mode)]);

        const inlinedConcat = '"-inlined-concat/2-"/2';

        for (const [term, expectedMfa, expectedArgs] of [
          [wrong, "group/2", [foo, atom("normal")]],
          [list([wrong]), "concat/2", [breakDoc("", "strict"), foo]],
          [tuple([wrong]), "nest/3", [foo, one, atom("always")]],
          [list([one, wrong]), inlinedConcat, [breakDoc(" ", "strict"), foo]],
          [list([wrong, one]), inlinedConcat, [foo, text(",")]],
          [tuple([one, wrong]), inlinedConcat, [breakDoc(" ", "flex"), foo]],
          [
            Type.improperList([one, wrong]),
            inlinedConcat,
            [breakDoc(" ", "strict"), foo],
          ],
          [Type.improperList([wrong, one]), inlinedConcat, [foo, text(" |")]],
          [
            Type.keywordList([[atom("a"), wrong]]),
            "concat/2",
            [text(" "), foo],
          ],
          [
            map([[one, wrong]]),
            "concat/2",
            [Type.improperList([text("1"), text(" => ")]), foo],
          ],
          [map([[wrong, one]]), "concat/2", [foo, text(" => ")]],
          // Raised when the query is printed as a map for the text of an Inspect.Error
          [queryFixture({entity: wrong}), "concat/2", [text(" "), foo]],
        ]) {
          assertBoxedError(
            () => Interpreter.inspect(term),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(
              `Inspect.Algebra.${expectedMfa}`,
              expectedArgs,
            ),
          );
        }
      });

      describe("query", () => {
        it("only the entity", () => {
          assert.equal(
            Interpreter.inspect(queryFixture()),
            "%Hologram.Query{entity: MyApp.Task}",
          );
        });

        it("every field set", () => {
          const term = queryFixture({
            cardinality: Type.atom("count"),
            filter: Type.list([
              Type.tuple([
                Type.atom("priority"),
                Type.atom("in"),
                Type.list([Type.integer(255)]),
              ]),
            ]),
            include: Type.map([[Type.atom("comments"), Type.nil()]]),
            skip: Type.integer(10),
            sort: Type.keywordList([[Type.atom("title"), Type.atom("asc")]]),
            source: Type.atom("my_source"),
            take: Type.integer(20),
            trust: Type.boolean(true),
          });

          assert.equal(
            Interpreter.inspect(term),
            "%Hologram.Query{cardinality: :count, entity: MyApp.Task, filter: [{:priority, :in, [255]}], include: %{comments: nil}, skip: 10, sort: [title: :asc], source: :my_source, take: 20, trust: true}",
          );
        });

        it("skip 0", () => {
          assert.equal(
            Interpreter.inspect(queryFixture({skip: Type.integer(0)})),
            "%Hologram.Query{entity: MyApp.Task, skip: 0}",
          );
        });

        it("nested query in include", () => {
          const comments = queryFixture({
            entity: Type.alias("MyApp.Comment"),
            take: Type.integer(3),
          });

          const term = queryFixture({
            include: Type.map([[Type.atom("comments"), comments]]),
          });

          assert.equal(
            Interpreter.inspect(term),
            "%Hologram.Query{entity: MyApp.Task, include: %{comments: %Hologram.Query{entity: MyApp.Comment, take: 3}}}",
          );
        });

        it("nil in include", () => {
          const term = queryFixture({
            include: Type.map([[Type.atom("project"), Type.nil()]]),
          });

          assert.equal(
            Interpreter.inspect(term),
            "%Hologram.Query{entity: MyApp.Task, include: %{project: nil}}",
          );
        });

        it("missing key", () => {
          const term = Type.mapDelete(queryFixture(), Type.atom("trust"));

          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, filter: [], include: %{}, skip: nil, sort: [], source: nil, take: nil}",
          );
        });

        it("extra key", () => {
          const term = Type.mapPut(
            queryFixture(),
            Type.atom("extra"),
            Type.integer(1),
          );

          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, extra: 1, filter: [], include: %{}, skip: nil, sort: [], source: nil, take: nil, trust: false}",
          );
        });
      });
    });
  });

  describe("PID", () => {
    it("local node", () => {
      const term = Type.pid(NodeTable.CLIENT_NODE, [
        11,
        222,
        NodeTable.clientCreation,
      ]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "#PID<0.11.222>");
    });

    it("remote node", () => {
      resetNodeTable();

      const term = Type.pid("my_node@my_host", [11, 222, 3]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "#PID<1.11.222>");
    });
  });

  describe("port", () => {
    it("local node", () => {
      const term = Type.port(NodeTable.CLIENT_NODE, [
        11,
        NodeTable.clientCreation,
      ]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "#Port<0.11>");
    });

    it("remote node", () => {
      resetNodeTable();

      const term = Type.port("my_node@my_host", [11, 3]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "#Port<1.11>");
    });
  });

  // The expected strings are what Elixir 1.20 on OTP 29 prints for the same terms.
  describe("native record", () => {
    it("on its own", () => {
      const term = nativeRecordFixture([Type.integer(1), Type.bitstring("a")]);
      const result = Interpreter.inspect(term);

      assert.equal(result, '#nr:point{x = 1,y = <<"a">>}');
    });

    it("inside a list", () => {
      const term = Type.list([nativeRecordFixture(), Type.integer(3)]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "[#nr:point{x = 1,y = 2}, 3]");
    });

    it("inside a list, over 80 chars", () => {
      const record = nativeRecordFixture([
        Type.bitstring("a".repeat(40)),
        Type.bitstring("b".repeat(40)),
      ]);

      const result = Interpreter.inspect(Type.list([record, Type.integer(1)]));

      assert.equal(
        result,
        '[#nr:point{x = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
          '          y = <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb">>}, 1]',
      );
    });

    it("inside a map", () => {
      const term = Type.map([[Type.atom("a"), nativeRecordFixture()]]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "%{a: #nr:point{x = 1,y = 2}}");
    });
  });

  describe("reference", () => {
    it("local node", () => {
      const term = Type.reference(
        NodeTable.CLIENT_NODE,
        NodeTable.clientCreation,
        [3, 2, 1],
      );
      const result = Interpreter.inspect(term);

      assert.equal(result, "#Reference<0.1.2.3>");
    });

    it("remote node", () => {
      resetNodeTable();

      const term = Type.reference("my_node@my_host", 7, [6, 5, 4]);
      const result = Interpreter.inspect(term);

      assert.equal(result, "#Reference<1.4.5.6>");
    });
  });

  describe("tuple", () => {
    it("empty", () => {
      const result = Interpreter.inspect(Type.tuple([]));
      assert.equal(result, "{}");
    });

    it("non-empty", () => {
      const result = Interpreter.inspect(
        Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.equal(result, "{1, 2, 3}");
    });
  });

  describe("deeply nested terms", () => {
    const noLimit = Type.keywordList([
      [Type.atom("limit"), Type.atom("infinity")],
    ]);

    // Each shape wraps a term and puts the given text before and after the term's own text.
    const shapes = {
      "list with an alias key": {
        after: "}]",
        before: "[{Aaa, ",
        wrap: (term) => Type.keywordList([[Type.alias("Aaa"), term]]),
      },
      "improper list": {
        after: " | 1]",
        before: "[",
        wrap: (term) => Type.improperList([term, Type.integer(1)]),
      },
      // The tuple keeps the tail from being the rest of the list
      "improper list tail": {
        after: "}]",
        before: "[1 | {",
        wrap: (term) =>
          Type.improperList([Type.integer(1), Type.tuple([term])]),
      },
      "keyword list": {
        after: ", b: 1]",
        before: "[a: ",
        wrap: (term) =>
          Type.keywordList([
            [Type.atom("a"), term],
            [Type.atom("b"), Type.integer(1)],
          ]),
      },
      list: {
        after: ", 1]",
        before: "[",
        wrap: (term) => Type.list([term, Type.integer(1)]),
      },
      "map key": {
        after: " => 1}",
        before: "%{",
        wrap: (term) => Type.map([[term, Type.integer(1)]]),
      },
      "map value": {
        after: "}",
        before: "%{a: ",
        wrap: (term) => Type.map([[Type.atom("a"), term]]),
      },
      tuple: {
        after: ", 3}",
        before: "{2, ",
        wrap: (term) => Type.tuple([Type.integer(2), term, Type.integer(3)]),
      },
    };

    const mix = Object.values(shapes);

    const build = (wrappers, depth, leaf, leafText) => {
      const after = [];
      const before = [];
      let term = leaf;

      for (let i = 0; i < depth; ++i) {
        const wrapper = wrappers[i % wrappers.length];

        after.push(wrapper.after);
        before.push(wrapper.before);
        term = wrapper.wrap(term);
      }

      return {
        term,
        expected: before.reverse().join("") + leafText + after.join(""),
      };
    };

    const assertInspectedInTuples = (leaf, leafText) => {
      for (const depth of [99, 100, 101, 200]) {
        const {term, expected} = build([shapes.tuple], depth, leaf, leafText);

        assert.equal(Interpreter.inspect(term, noLimit), expected);
      }
    };

    for (const [name, wrappers] of [
      ...Object.entries(shapes).map(([name, shape]) => [name, [shape]]),
      ["mix", mix],
    ]) {
      it(name, () => {
        const {term, expected} = build(
          wrappers,
          DEEP_NESTING,
          Type.integer(5),
          "5",
        );

        // Not assert.equal(), as a failure would print both texts
        assert.isTrue(Interpreter.inspect(term, noLimit) === expected);
      });

      it(`${name}, around the 100th level`, () => {
        for (const depth of [99, 100, 101, 102, 200, 201]) {
          const {term, expected} = build(wrappers, depth, Type.integer(5), "5");

          assert.equal(Interpreter.inspect(term, noLimit), expected);
        }
      });
    }

    it("every kind of term around the 100th level", () => {
      const leaves = [
        [Type.list(), "[]"],
        [Type.tuple([]), "{}"],
        [Type.map(), "%{}"],
        [Type.list([Type.integer(97)]), '~c"a"'],
        [Type.range(1, 5, 2), "1..5//2"],
        [Type.bitstring("a"), '"a"'],
        [Type.float(1.5), "1.5"],
        [
          Type.functionCapture("MyModule", "my_fun", 2, contextFixture()),
          "&MyModule.my_fun/2",
        ],
      ];

      for (const [leaf, leafText] of leaves) {
        assertInspectedInTuples(leaf, leafText);
      }
    });

    it("native record around the 100th level", () => {
      assertInspectedInTuples(nativeRecordFixture(), "#nr:point{x = 1,y = 2}");
    });

    // Client-only: on the server every value is a term.
    it("value with no boxed type around the 100th level", () => {
      assertInspectedInTuples(
        {entity: "MyApp.Task"},
        '{"entity":"MyApp.Task"}',
      );
    });

    it("range with a deep step", () => {
      const {term, expected} = build(mix, 250, Type.integer(5), "5");
      const range = Type.mapPut(Type.range(1, 5, 1), Type.atom("step"), term);

      assert.equal(Interpreter.inspect(range, noLimit), `1..5//${expected}`);
    });

    it("the same nested term in several places", () => {
      const {term, expected} = build(mix, 250, Type.integer(5), "5");

      const result = Interpreter.inspect(
        Type.list([term, Type.tuple([term]), term]),
        noLimit,
      );

      assert.equal(result, `[${expected}, {${expected}}, ${expected}]`);
    });

    it("opts reach the nested terms", () => {
      const leaf = Type.map([
        [Type.atom("__exception__"), Type.integer(1)],
        [Type.atom("__struct__"), Type.integer(2)],
      ]);

      const opts = Type.keywordList([
        [
          Type.atom("custom_options"),
          Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
        ],
        [Type.atom("limit"), Type.atom("infinity")],
      ]);

      const {term, expected} = build(
        mix,
        250,
        leaf,
        "%{__exception__: 1, __struct__: 2}",
      );

      assert.equal(Interpreter.inspect(term, opts), expected);
    });
  });

  describe("limit option", () => {
    const inspectWithLimit = (term, limit) =>
      Interpreter.inspect(
        term,
        Type.keywordList([[Type.atom("limit"), limit]]),
      );

    const integers = (...values) => values.map((value) => Type.integer(value));

    it("counts the items of a list", () => {
      const term = Type.list(integers(1, 2, 3));

      assert.equal(inspectWithLimit(term, Type.integer(2)), "[1, 2, ...]");
      assert.equal(inspectWithLimit(term, Type.integer(3)), "[1, 2, 3]");
    });

    it("counts the items of a tuple", () => {
      const term = Type.tuple(integers(1, 2, 3));

      assert.equal(inspectWithLimit(term, Type.integer(2)), "{1, 2, ...}");
      assert.equal(inspectWithLimit(term, Type.integer(3)), "{1, 2, 3}");
    });

    it("counts the pairs of a keyword list and what their values hold", () => {
      const term = Type.keywordList([
        [Type.atom("a"), Type.list(integers(1, 2))],
        [Type.atom("b"), Type.integer(3)],
        [Type.atom("c"), Type.integer(4)],
      ]);

      assert.equal(
        inspectWithLimit(term, Type.integer(4)),
        "[a: [1, 2], b: 3, ...]",
      );
    });

    it("counts the pairs of a map with atom keys", () => {
      const term = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.equal(inspectWithLimit(term, Type.integer(0)), "%{...}");
      assert.equal(inspectWithLimit(term, Type.integer(1)), "%{a: 1}");
    });

    it("counts the pairs of a map with other keys and what the keys and values hold", () => {
      const term = Type.map([
        [Type.tuple(integers(1, 2)), Type.tuple(integers(3, 4))],
      ]);

      assert.equal(
        inspectWithLimit(term, Type.integer(1)),
        "%{{...} => {...}}",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(3)),
        "%{{1, 2} => {...}}",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(4)),
        "%{{1, 2} => {3, ...}}",
      );
    });

    it("is shared by nested containers", () => {
      const term = Type.list([
        Type.list(integers(1, 2)),
        Type.list(integers(3, 4)),
        Type.list(integers(5)),
      ]);

      assert.equal(inspectWithLimit(term, Type.integer(3)), "[[1, 2], ...]");

      assert.equal(
        inspectWithLimit(term, Type.integer(4)),
        "[[1, 2], [...], ...]",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(5)),
        "[[1, 2], [3, ...], ...]",
      );
    });

    it("counts the tail of an improper list only inside the tail", () => {
      assert.equal(
        inspectWithLimit(Type.improperList(integers(1, 2)), Type.integer(1)),
        "[1 | 2]",
      );

      assert.equal(
        inspectWithLimit(
          Type.improperList([Type.integer(1), Type.tuple(integers(2))]),
          Type.integer(1),
        ),
        "[1 | {...}]",
      );

      assert.equal(
        inspectWithLimit(Type.improperList(integers(1, 2, 3)), Type.integer(1)),
        "[1, ...]",
      );

      const term = Type.list([
        Type.improperList([
          Type.integer(1),
          Type.integer(2),
          Type.tuple(integers(3, 4)),
        ]),
        ...integers(5, 6, 7),
      ]);

      assert.equal(
        inspectWithLimit(term, Type.integer(5)),
        "[[1, 2 | {3, ...}], 5, 6, ...]",
      );
    });

    it("counts a range as one item", () => {
      const term = Type.tuple([
        Type.range(1, 2, 1),
        Type.range(3, 4, 1),
        Type.range(5, 6, 1),
      ]);

      assert.equal(
        inspectWithLimit(term, Type.integer(2)),
        "{1..2, 3..4, ...}",
      );
    });

    it("counts each field of a query as one item", () => {
      const term = filteredQueryFixture();

      for (const [limit, expected] of [
        [0, "%Hologram.Query{...}"],
        [1, "%Hologram.Query{entity: MyApp.Task, ...}"],
        [2, "%Hologram.Query{entity: MyApp.Task, filter: [...], ...}"],
        [3, "%Hologram.Query{entity: MyApp.Task, filter: [{...}], take: 20}"],
        [
          4,
          "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, ...}], take: 20}",
        ],
      ]) {
        assert.equal(inspectWithLimit(term, Type.integer(limit)), expected);
      }
    });

    it("counts a query as one item", () => {
      const term = Type.list([filteredQueryFixture(), ...integers(1, 2)]);

      assert.equal(
        inspectWithLimit(term, Type.integer(2)),
        "[%Hologram.Query{entity: MyApp.Task, ...}, 1, ...]",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(3)),
        "[%Hologram.Query{entity: MyApp.Task, filter: [...], ...}, 1, 2]",
      );
    });

    it("counts the bytes of a non-printable bitstring", () => {
      const term = Bitstring.fromBytes([200, 1, 2]);

      assert.equal(inspectWithLimit(term, Type.integer(0)), "<<...>>");
      assert.equal(inspectWithLimit(term, Type.integer(2)), "<<200, 1, ...>>");
      assert.equal(inspectWithLimit(term, Type.integer(3)), "<<200, 1, 2>>");
      assert.equal(inspectWithLimit(term, Type.integer(4)), "<<200, 1, 2>>");
    });

    it("counts the last bits of a bitstring that don't make a whole byte as a byte", () => {
      // <<200, 1, 3::size(2)>>
      const term = Type.bitstring([
        Type.bitstringSegment(Type.integer(200), {type: "integer"}),
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(3), {
          type: "integer",
          size: Type.integer(2),
        }),
      ]);

      assert.equal(inspectWithLimit(term, Type.integer(2)), "<<200, 1, ...>>");

      assert.equal(
        inspectWithLimit(term, Type.integer(3)),
        "<<200, 1, 3::size(2)>>",
      );

      assert.equal(
        inspectWithLimit(Type.list([term, ...integers(1, 2)]), Type.integer(5)),
        "[<<200, 1, 3::size(2)>>, 1, ...]",
      );
    });

    it("counts the bytes of a bitstring nested in a list", () => {
      const term = Type.list([
        Bitstring.fromBytes([200, 1, 2]),
        ...integers(5, 6, 7),
      ]);

      assert.equal(inspectWithLimit(term, Type.integer(1)), "[<<...>>, ...]");

      assert.equal(
        inspectWithLimit(term, Type.integer(3)),
        "[<<200, 1, ...>>, ...]",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(6)),
        "[<<200, 1, 2>>, 5, 6, ...]",
      );
    });

    it("doesn't cut a bitstring if negative or a float", () => {
      const term = Bitstring.fromBytes([200, 1, 2]);

      for (const limit of [
        Type.integer(-1),
        Type.float(0.0),
        Type.float(2.0),
        Type.float(2.5),
      ]) {
        assert.equal(inspectWithLimit(term, limit), "<<200, 1, 2>>");
      }

      assert.equal(
        inspectWithLimit(
          Type.list([term, ...integers(5, 6, 7)]),
          Type.float(6.0),
        ),
        "[<<200, 1, 2>>, 5, 6, ...]",
      );
    });

    it("doesn't count or cut a printable string", () => {
      const term = Type.list([Type.bitstring("abc"), ...integers(1, 2)]);

      assert.equal(
        inspectWithLimit(Type.bitstring("abc"), Type.integer(0)),
        '"abc"',
      );

      assert.equal(inspectWithLimit(term, Type.integer(2)), '["abc", 1, ...]');
    });

    it("prints empty containers whatever the limit", () => {
      for (const limit of integers(0, -1)) {
        assert.equal(inspectWithLimit(Type.list(), limit), "[]");
        assert.equal(inspectWithLimit(Type.tuple(), limit), "{}");
        assert.equal(inspectWithLimit(Type.map(), limit), "%{}");
      }
    });

    it("zero and negative", () => {
      const term = Type.list(integers(1, 2, 3));

      assert.equal(inspectWithLimit(term, Type.integer(0)), "[...]");
      assert.equal(inspectWithLimit(term, Type.integer(-1)), "[...]");
    });

    it("float", () => {
      assert.equal(
        inspectWithLimit(Type.list(integers(1, 2, 3, 4)), Type.float(1.5)),
        "[1, 2, ...]",
      );
    });

    it(":infinity", () => {
      const values = Array.from({length: 1_000}, (_item, index) => index);

      assert.equal(
        inspectWithLimit(Type.list(integers(...values)), Type.atom("infinity")),
        `[${values.join(", ")}]`,
      );
    });

    it(":infinity, bitstring", () => {
      const bytes = Array.from({length: 1_000}, () => 255);

      assert.equal(
        inspectWithLimit(Bitstring.fromBytes(bytes), Type.atom("infinity")),
        `<<${bytes.join(", ")}>>`,
      );
    });

    it("defaults to the limit in the client config", () => {
      const values = Array.from({length: 201}, (_item, index) => index);
      const term = Type.list(integers(...values));
      const originalConfig = globalThis.Hologram.config;

      try {
        globalThis.Hologram.config = {inspectLimit: 200};

        assert.equal(
          Interpreter.inspect(term),
          `[${values.slice(0, 200).join(", ")}, ...]`,
        );

        globalThis.Hologram.config = {inspectLimit: 3};
        assert.equal(Interpreter.inspect(term), "[0, 1, 2, ...]");
      } finally {
        globalThis.Hologram.config = originalConfig;
      }
    });

    it("defaults to the limit in the client config, bitstring", () => {
      const originalConfig = globalThis.Hologram.config;

      try {
        globalThis.Hologram.config = {inspectLimit: 3};

        assert.equal(
          Interpreter.inspect(Bitstring.fromBytes([255, 254, 253, 252])),
          "<<255, 254, 253, ...>>",
        );
      } finally {
        globalThis.Hologram.config = originalConfig;
      }
    });

    it("the last of repeated options counts", () => {
      const opts = Type.keywordList([
        [Type.atom("limit"), Type.integer(1)],
        [Type.atom("limit"), Type.integer(2)],
      ]);

      assert.equal(
        Interpreter.inspect(Type.list(integers(1, 2, 3)), opts),
        "[1, 2, ...]",
      );
    });

    it("counts the fields of a struct without an implementation", () => {
      const term = Type.list([
        module3Fixture(Type.integer(1)),
        Type.integer(3),
      ]);

      for (const [limit, expected] of [
        [0, "[...]"],
        [1, `[%${MODULE_3}{...}, ...]`],
        [2, `[%${MODULE_3}{b: 1, ...}, ...]`],
        [3, `[%${MODULE_3}{b: 1, a: 2}, ...]`],
        [4, `[%${MODULE_3}{b: 1, a: 2}, 3]`],
      ]) {
        assert.equal(inspectWithLimit(term, Type.integer(limit)), expected);
      }
    });

    it("counts what an implementation took of it", () => {
      const value = Type.list([Type.integer(1), Type.integer(2)]);
      const term = Type.list([module4Fixture(value), Type.integer(3)]);

      assert.equal(
        inspectWithLimit(term, Type.integer(3)),
        "[#Module4<[1, 2]>, ...]",
      );

      assert.equal(
        inspectWithLimit(term, Type.integer(4)),
        "[#Module4<[1, 2]>, 3]",
      );
    });
  });

  describe("pretty and width options", () => {
    const inspectPretty = (term, width) =>
      Interpreter.inspect(
        term,
        Type.keywordList([
          [Type.atom("pretty"), Type.boolean(true)],
          [
            Type.atom("width"),
            typeof width === "number" ? Type.integer(width) : width,
          ],
        ]),
      );

    const integers = (...values) => values.map((value) => Type.integer(value));

    it("list of texts, which fills the lines", () => {
      const term = Type.list(integers(1, 2, 3, 4, 5));

      assert.equal(inspectPretty(term, 15), "[1, 2, 3, 4, 5]");
      assert.equal(inspectPretty(term, 14), "[1, 2, 3, 4,\n 5]");
      assert.equal(inspectPretty(term, 9), "[1, 2, 3,\n 4, 5]");
      assert.equal(inspectPretty(term, 0), "[1,\n 2,\n 3,\n 4,\n 5]");
    });

    it("list of ranges, which count as texts", () => {
      const term = Type.list([
        Type.range(1, 2, 1),
        Type.range(3, 4, 1),
        Type.range(5, 6, 2),
      ]);

      assert.equal(inspectPretty(term, 12), "[1..2, 3..4,\n 5..6//2]");
    });

    it("query with a nested container, which prints a field per line", () => {
      const term = filteredQueryFixture();

      assert.equal(
        inspectPretty(term, 80),
        "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [255]}], take: 20}",
      );

      assert.equal(
        inspectPretty(term, 60),
        "%Hologram.Query{\n  entity: MyApp.Task,\n  filter: [{:priority, :in, [255]}],\n  take: 20\n}",
      );
    });

    it("query with texts only, which fills the lines", () => {
      const term = queryFixture({
        skip: Type.integer(0),
        take: Type.integer(20),
      });

      assert.equal(
        inspectPretty(term, 30),
        "%Hologram.Query{entity: MyApp.Task,\n skip: 0, take: 20}",
      );
    });

    it("list with a nested container, which prints an item per line", () => {
      const term = Type.list([
        Type.atom("a"),
        Type.tuple(integers(1, 2)),
        Type.atom("b"),
      ]);

      assert.equal(inspectPretty(term, 9), "[\n  :a,\n  {1, 2},\n  :b\n]");
    });

    it("improper list", () => {
      assert.equal(
        inspectPretty(Type.improperList(integers(1, 2, 3)), 6),
        "[1,\n 2 |\n 3]",
      );

      assert.equal(
        inspectPretty(
          Type.improperList([
            Type.atom("a"),
            Type.atom("b"),
            Type.tuple(integers(1, 2)),
          ]),
          6,
        ),
        "[\n  :a,\n  :b |\n  {1,\n   2}\n]",
      );

      assert.equal(
        inspectPretty(
          Type.improperList([
            Type.tuple(integers(1)),
            Type.integer(2),
            Type.integer(3),
          ]),
          6,
        ),
        "[\n  {1},\n  2 |\n  3\n]",
      );
    });

    it("keyword list", () => {
      const term = Type.keywordList([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.equal(inspectPretty(term, 12), "[a: 1, b: 2]");
      assert.equal(inspectPretty(term, 11), "[\n  a: 1,\n  b: 2\n]");
    });

    it("tuple", () => {
      assert.equal(
        inspectPretty(
          Type.tuple([
            ...integers(1, 2),
            Type.tuple(integers(3, 4)),
            Type.integer(5),
          ]),
          9,
        ),
        "{1, 2,\n {3, 4},\n 5}",
      );
    });

    it("map with atom keys", () => {
      const term = Type.map([
        [
          Type.atom("a"),
          Type.map([[Type.atom("b"), Type.list(integers(1, 2, 3))]]),
        ],
      ]);

      assert.equal(
        inspectPretty(term, 10),
        "%{\n  a: %{\n    b: [1,\n     2, 3]\n  }\n}",
      );
    });

    it("map with other keys", () => {
      const term = Type.map([[Type.bitstring("a"), Type.integer(1)]]);

      assert.equal(inspectPretty(term, 11), '%{"a" => 1}');
      assert.equal(inspectPretty(term, 10), '%{\n  "a" => 1\n}');
    });

    it("bitstring", () => {
      assert.equal(
        inspectPretty(
          Bitstring.fromBytes(new Uint8Array([1, 2, 3, 4, 200])),
          10,
        ),
        "<<1, 2, 3,\n  4, 200>>",
      );

      assert.equal(
        inspectPretty(
          Type.bitstring([
            0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 1,
          ]),
          10,
        ),
        "<<1, 2,\n  3::size(3)>>",
      );
    });

    it("empty containers, which never break", () => {
      assert.equal(inspectPretty(Type.list(), 0), "[]");
      assert.equal(inspectPretty(Type.tuple(), 0), "{}");
      assert.equal(inspectPretty(Type.map(), 0), "%{}");
    });

    it("text wider than the width, which never breaks", () => {
      assert.equal(inspectPretty(Type.bitstring("a b"), 0), '"a b"');
    });

    it("counts the width in bytes", () => {
      const term = Type.list([
        Type.bitstring("ééééé"),
        Type.bitstring("ééééé"),
      ]);

      assert.equal(inspectPretty(term, 28), '["ééééé", "ééééé"]');
      assert.equal(inspectPretty(term, 27), '["ééééé",\n "ééééé"]');
    });

    it("width of :infinity", () => {
      assert.equal(
        inspectPretty(
          Type.list(
            integers(...Array.from({length: 100}, (_item, index) => index)),
          ),
          Type.atom("infinity"),
        ),
        `[${Array.from({length: 100}, (_item, index) => index).join(", ")}]`,
      );
    });

    it("width defaults to 80", () => {
      const opts = Type.keywordList([
        [Type.atom("pretty"), Type.boolean(true)],
      ]);

      const listOf = (count) =>
        Type.list([
          Type.bitstring("a".repeat(count)),
          Type.bitstring("a".repeat(36)),
        ]);

      assert.equal(
        Interpreter.inspect(listOf(36), opts),
        `["${"a".repeat(36)}", "${"a".repeat(36)}"]`,
      );

      assert.equal(
        Interpreter.inspect(listOf(37), opts),
        `["${"a".repeat(37)}",\n "${"a".repeat(36)}"]`,
      );
    });

    it("width without pretty is ignored", () => {
      const term = Type.list(integers(1, 2, 3));

      for (const width of [Type.integer(0), Type.atom("abc")]) {
        assert.equal(
          Interpreter.inspect(
            term,
            Type.keywordList([[Type.atom("width"), width]]),
          ),
          "[1, 2, 3]",
        );
      }
    });

    it("with limit", () => {
      const opts = Type.keywordList([
        [Type.atom("limit"), Type.integer(2)],
        [Type.atom("pretty"), Type.boolean(true)],
        [Type.atom("width"), Type.integer(6)],
      ]);

      assert.equal(
        Interpreter.inspect(Type.list(integers(1, 2, 3)), opts),
        "[1, 2,\n ...]",
      );
    });

    it("structs in structs", () => {
      const term = module3Fixture(
        module4Fixture(module3Fixture(Type.integer(1))),
        Type.list([Type.integer(1), Type.integer(2)]),
      );

      const opts = Type.keywordList([
        [Type.atom("pretty"), Type.boolean(true)],
        [Type.atom("width"), Type.integer(20)],
      ]);

      assert.equal(
        Interpreter.inspect(term, opts),
        `%${MODULE_3}{\n  b: #Module4<%${MODULE_3}{\n    b: 1,\n    a: 2\n  }>,\n  a: [1, 2]\n}`,
      );
    });
  });

  describe("base option", () => {
    const inspectInBase = (term, base, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({base: Type.atom(base), ...opts}).map(
            ([name, value]) => [Type.atom(name), value],
          ),
        ),
      );

    const integers = (...values) => values.map((value) => Type.integer(value));

    it("prints integers in the base", () => {
      for (const [base, positive, zero, negative] of [
        ["binary", "0b11111111", "0b0", "-0b11111111"],
        ["decimal", "255", "0", "-255"],
        ["hex", "0xFF", "0x0", "-0xFF"],
        ["octal", "0o377", "0o0", "-0o377"],
      ]) {
        assert.equal(inspectInBase(Type.integer(255), base), positive);
        assert.equal(inspectInBase(Type.integer(0), base), zero);
        assert.equal(inspectInBase(Type.integer(-255), base), negative);
      }
    });

    it("prints an integer past 2^53", () => {
      assert.equal(
        inspectInBase(Type.integer(0x123456789abcdef01n), "hex"),
        "0x123456789ABCDEF01",
      );

      assert.equal(
        inspectInBase(Type.integer(-0x123456789abcdef01n), "hex"),
        "-0x123456789ABCDEF01",
      );
    });

    it("prints the bounds and the step of a range", () => {
      assert.equal(inspectInBase(Type.range(1, 255, 1), "hex"), "0x1..0xFF");

      assert.equal(
        inspectInBase(Type.range(255, -1, -16), "hex"),
        "0xFF..-0x1//-0x10",
      );
    });

    it("prints the integers of a query", () => {
      assert.equal(
        inspectInBase(filteredQueryFixture(), "hex"),
        "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [0xFF]}], take: 0x14}",
      );
    });

    it("prints nested integers", () => {
      const term = Type.list([
        Type.integer(10),
        Type.map([[Type.atom("a"), Type.integer(11)]]),
        Type.tuple([Type.integer(12), Bitstring.fromBytes([200])]),
      ]);

      assert.equal(
        inspectInBase(term, "hex"),
        "[0xA, %{a: 0xB}, {0xC, <<0xC8>>}]",
      );
    });

    it("prints the bytes of a binary", () => {
      const term = Bitstring.fromBytes([200, 1]);

      assert.equal(inspectInBase(term, "binary"), "<<0b11001000, 0b1>>");
      assert.equal(inspectInBase(term, "decimal"), "<<200, 1>>");
      assert.equal(inspectInBase(term, "hex"), "<<0xC8, 0x1>>");
      assert.equal(inspectInBase(term, "octal"), "<<0o310, 0o1>>");
    });

    it("prints the leftover bits of a bitstring, and their size in decimal", () => {
      // <<200, 85::size(7)>>
      const term = Type.bitstring([
        1, 1, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1,
      ]);

      assert.equal(inspectInBase(term, "hex"), "<<0xC8, 0x55::size(7)>>");

      assert.equal(
        inspectInBase(Type.bitstring([1, 1]), "binary"),
        "<<0b11::size(2)>>",
      );
    });

    it("prints a string as bytes, unless :decimal", () => {
      assert.equal(
        inspectInBase(Type.bitstring("aé"), "hex"),
        "<<0x61, 0xC3, 0xA9>>",
      );

      assert.equal(inspectInBase(Type.bitstring(""), "hex"), "<<>>");
      assert.equal(inspectInBase(Type.bitstring("aé"), "decimal"), '"aé"');
      assert.equal(inspectInBase(Type.bitstring(""), "decimal"), '""');
    });

    it("doesn't change floats and charlists", () => {
      assert.equal(inspectInBase(Type.float(10.0), "hex"), "10.0");
      assert.equal(inspectInBase(Type.charlist("abc"), "hex"), '~c"abc"');
    });

    it("with limit", () => {
      const binary = Type.bitstring("abc");
      const limit = Type.integer(2);

      assert.equal(
        inspectInBase(Type.list(integers(14, 15, 16)), "hex", {limit}),
        "[0xE, 0xF, ...]",
      );

      assert.equal(
        inspectInBase(binary, "hex", {limit}),
        "<<0x61, 0x62, ...>>",
      );

      // The bytes of a string count against the limit, but an empty one takes nothing of it
      assert.equal(
        inspectInBase(Type.list([binary, ...integers(1, 2)]), "hex", {
          limit: Type.integer(5),
        }),
        "[<<0x61, 0x62, 0x63>>, 0x1, ...]",
      );

      assert.equal(
        inspectInBase(
          Type.list([Type.bitstring(""), ...integers(1, 2)]),
          "hex",
          {limit},
        ),
        "[<<>>, 0x1, ...]",
      );
    });

    it("with pretty and width", () => {
      const term = Type.list([
        Type.bitstring("abc"),
        Bitstring.fromBytes([200]),
      ]);

      assert.equal(
        inspectInBase(term, "hex", {
          pretty: Type.boolean(true),
          width: Type.integer(16),
        }),
        "[\n  <<0x61, 0x62,\n    0x63>>,\n  <<0xC8>>\n]",
      );
    });

    it("prints the integers of a struct", () => {
      const opts = Type.keywordList([[Type.atom("base"), Type.atom("hex")]]);

      assert.equal(
        Interpreter.inspect(module4Fixture(Type.integer(10)), opts),
        "#Module4<0xA>",
      );
    });
  });

  describe("binaries option", () => {
    const inspectWithBinaries = (term, binaries, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({binaries: Type.atom(binaries), ...opts}).map(
            ([name, value]) => [Type.atom(name), value],
          ),
        ),
      );

    it(":as_binaries, prints a string as bytes", () => {
      assert.equal(
        inspectWithBinaries(Type.bitstring("aé"), "as_binaries"),
        "<<97, 195, 169>>",
      );

      assert.equal(
        inspectWithBinaries(Type.bitstring("aé"), "as_binaries", {
          base: Type.atom("hex"),
        }),
        "<<0x61, 0xC3, 0xA9>>",
      );
    });

    it(":as_binaries, with limit", () => {
      const limit = Type.integer(2);

      assert.equal(
        inspectWithBinaries(Type.bitstring("abc"), "as_binaries", {limit}),
        "<<97, 98, ...>>",
      );

      // The bytes of a string count against the limit
      assert.equal(
        inspectWithBinaries(
          Type.list([Type.bitstring("a"), Type.integer(1), Type.integer(2)]),
          "as_binaries",
          {limit: Type.integer(3)},
        ),
        "[<<97>>, 1, ...]",
      );
    });

    it(":as_strings, characters shown as themselves", () => {
      assert.equal(
        inspectWithBinaries(Type.bitstring("a#b 全\u{1F600}"), "as_strings"),
        '"a#b 全\u{1F600}"',
      );
    });

    it(":as_strings, characters with a short escape sequence", () => {
      assert.equal(
        inspectWithBinaries(
          Type.bitstring('\x00\x07\b\t\n\v\f\r\x1B\x7F"\\#{'),
          "as_strings",
        ),
        '"\\0\\a\\b\\t\\n\\v\\f\\r\\e\\d\\"\\\\\\#{"',
      );
    });

    it(":as_strings, non-printable characters", () => {
      assert.equal(
        inspectWithBinaries(
          Type.bitstring("\x01\x06\x0E\x1A\x1C\x1F\x80\x9F\uFFFE\uFFFF"),
          "as_strings",
        ),
        '"\\x01\\x06\\x0E\\x1A\\x1C\\x1F\\x80\\x9F\\x{FFFE}\\x{FFFF}"',
      );
    });

    it(":as_strings, invisible characters", () => {
      assert.equal(
        inspectWithBinaries(
          Type.bitstring("\u00A0\u034F\u200B\uFEFF\uFFFC"),
          "as_strings",
        ),
        '"\\u00A0\\u034F\\u200B\\uFEFF\\uFFFC"',
      );
    });

    it(":as_strings, invalid UTF-8", () => {
      // An invalid byte, "a", a truncated "全", "\n", "é", a surrogate
      const term = Bitstring.fromBytes([
        255, 97, 0xe5, 0x85, 10, 0xc3, 0xa9, 0xed, 0xa0, 0x80,
      ]);

      assert.equal(
        inspectWithBinaries(term, "as_strings"),
        '"\\xFFa\\xE5\\x85\\né\\xED\\xA0\\x80"',
      );
    });

    it(":as_strings, doesn't read the base and the limit", () => {
      assert.equal(
        inspectWithBinaries(Bitstring.fromBytes([97, 255]), "as_strings", {
          base: Type.atom("hex"),
          limit: Type.integer(0),
        }),
        '"a\\xFF"',
      );
    });

    it(":infer, prints only a printable binary as a string", () => {
      assert.equal(
        inspectWithBinaries(Type.bitstring("abc"), "infer"),
        '"abc"',
      );

      assert.equal(
        inspectWithBinaries(Type.bitstring("a\x01"), "infer"),
        "<<97, 1>>",
      );

      assert.equal(
        inspectWithBinaries(Bitstring.fromBytes([97, 255]), "infer"),
        "<<97, 255>>",
      );
    });

    it("an unknown value, prints a string as bytes", () => {
      assert.equal(
        inspectWithBinaries(Type.bitstring("abc"), "abc"),
        "<<97, 98, 99>>",
      );

      assert.equal(
        Interpreter.inspect(
          Type.bitstring("abc"),
          Type.keywordList([[Type.atom("binaries"), Type.integer(1)]]),
        ),
        "<<97, 98, 99>>",
      );
    });

    it("prints a bitstring with leftover bits as bytes", () => {
      // <<97, 3::size(2)>>
      const term = Type.bitstring([0, 1, 1, 0, 0, 0, 0, 1, 1, 1]);

      for (const binaries of ["as_binaries", "as_strings", "infer"]) {
        assert.equal(inspectWithBinaries(term, binaries), "<<97, 3::size(2)>>");
      }
    });

    it("empty binary", () => {
      const term = Type.bitstring("");

      assert.equal(inspectWithBinaries(term, "as_binaries"), "<<>>");
      assert.equal(inspectWithBinaries(term, "as_strings"), '""');
      assert.equal(inspectWithBinaries(term, "infer"), '""');
      assert.equal(inspectWithBinaries(term, "abc"), "<<>>");
    });

    it("prints nested binaries", () => {
      const term = Type.list([
        Type.bitstring("a"),
        Type.map([[Type.atom("b"), Bitstring.fromBytes([255])]]),
        Type.tuple([Type.bitstring("c")]),
      ]);

      assert.equal(
        inspectWithBinaries(term, "as_binaries"),
        "[<<97>>, %{b: <<255>>}, {<<99>>}]",
      );

      assert.equal(
        inspectWithBinaries(term, "as_strings"),
        '["a", %{b: "\\xFF"}, {"c"}]',
      );
    });
  });

  describe("char_lists option", () => {
    const asCharListsWarning =
      "the :char_lists inspect option and its :as_char_lists value are deprecated, use the :charlists option and its :as_charlists value instead";

    const otherValueWarning =
      "the :char_lists inspect option is deprecated, use :charlists instead";

    let consoleWarnStub;

    const inspectWithCharLists = (term, charLists, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({char_lists: charLists, ...opts}).map(
            ([name, value]) => [Type.atom(name), value],
          ),
        ),
      );

    const assertWarnings = (expected) =>
      assert.deepStrictEqual(
        consoleWarnStub.args,
        expected.map((text) => [text]),
      );

    beforeEach(() => {
      Interpreter.defineManuallyPortedFunction(
        "IO",
        "warn/1",
        "public",
        Elixir_IO["warn/1"],
      );

      consoleWarnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      console.warn.restore();
      delete globalThis.Elixir_IO["warn/1"];
    });

    it(":as_char_lists, acts as :as_charlists of the charlists option", () => {
      assert.equal(
        inspectWithCharLists(
          Type.list([Type.integer(1), Type.integer(233)]),
          Type.atom("as_char_lists"),
        ),
        '~c"\\x01é"',
      );

      assertWarnings([asCharListsWarning]);
    });

    it(":as_lists", () => {
      assert.equal(
        inspectWithCharLists(Type.charlist("abc"), Type.atom("as_lists")),
        "[97, 98, 99]",
      );

      assertWarnings([otherValueWarning]);
    });

    it(":as_charlists", () => {
      assert.equal(
        inspectWithCharLists(
          Type.list([Type.integer(1), Type.integer(233)]),
          Type.atom("as_charlists"),
        ),
        '~c"\\x01é"',
      );

      assertWarnings([otherValueWarning]);
    });

    it("an unknown value, prints a charlist as a list", () => {
      for (const charLists of [Type.atom("abc"), Type.integer(1)]) {
        assert.equal(
          inspectWithCharLists(Type.charlist("abc"), charLists),
          "[97, 98, 99]",
        );
      }

      assertWarnings([otherValueWarning, otherValueWarning]);
    });

    it(":infer, doesn't warn", () => {
      assert.equal(
        inspectWithCharLists(Type.charlist("abc"), Type.atom("infer")),
        '~c"abc"',
      );

      assertWarnings([]);
    });

    it("is ignored without a warning when the charlists option is given", () => {
      assert.equal(
        inspectWithCharLists(Type.charlist("abc"), Type.atom("as_char_lists"), {
          charlists: Type.atom("as_lists"),
        }),
        "[97, 98, 99]",
      );

      assertWarnings([]);
    });

    it("counts when the charlists option is :infer", () => {
      assert.equal(
        inspectWithCharLists(Type.charlist("abc"), Type.atom("as_lists"), {
          charlists: Type.atom("infer"),
        }),
        "[97, 98, 99]",
      );

      assertWarnings([otherValueWarning]);
    });

    it("doesn't warn when no nonempty list is printed", () => {
      const term = Type.tuple([Type.list(), Type.integer(1)]);

      assert.equal(
        inspectWithCharLists(term, Type.atom("as_char_lists")),
        "{[], 1}",
      );

      assertWarnings([]);
    });

    it("warns for each nonempty list of a nested term", () => {
      const term = Type.list([
        Type.charlist("a"),
        Type.map([[Type.atom("a"), Type.list([Type.integer(1)])]]),
        Type.tuple([Type.charlist("b"), Type.list()]),
      ]);

      assert.equal(
        inspectWithCharLists(term, Type.atom("as_lists")),
        "[[97], %{a: [1]}, {[98], []}]",
      );

      assertWarnings(Array(4).fill(otherValueWarning));
    });

    it("warns with a stacktrace that starts at the caller", () => {
      ERTS.callStack.reset();
      globalThis.Hologram.config.stacktraces = true;

      try {
        for (const [functionName, line] of [
          ["outer", 3],
          ["inner", 7],
        ]) {
          ERTS.callStack.push({
            module: "MyModule",
            moduleIsAtom: false,
            function: functionName,
            arityOrArgs: 1,
            file: "lib/my_module.ex",
            line,
            errorInfo: null,
            hidden: false,
            site: 0,
          });
        }

        inspectWithCharLists(Type.charlist("abc"), Type.atom("as_lists"));
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        ERTS.callStack.reset();
      }

      assertWarnings([
        [
          otherValueWarning,
          "lib/my_module.ex:7: MyModule.inner/1",
          "lib/my_module.ex:3: MyModule.outer/1",
        ].join("\n  "),
      ]);
    });
  });

  describe("charlists option", () => {
    const inspectWithCharlists = (term, charlists, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({charlists, ...opts}).map(([name, value]) => [
            Type.atom(name),
            value,
          ]),
        ),
      );

    const asCharlists = Type.atom("as_charlists");
    const asLists = Type.atom("as_lists");
    const integerList = (values) => Type.list(values.map(Type.integer));

    it(":as_lists, prints a charlist as a list", () => {
      const term = Type.charlist("abc");

      assert.equal(inspectWithCharlists(term, asLists), "[97, 98, 99]");

      assert.equal(
        inspectWithCharlists(term, asLists, {base: Type.atom("hex")}),
        "[0x61, 0x62, 0x63]",
      );

      assert.equal(
        inspectWithCharlists(term, asLists, {limit: Type.integer(2)}),
        "[97, 98, ...]",
      );
    });

    it(":as_charlists, characters shown as themselves", () => {
      assert.equal(
        inspectWithCharlists(Type.charlist("a#b é全\u{1F600}"), asCharlists),
        '~c"a#b é全\u{1F600}"',
      );
    });

    it(":as_charlists, characters shown as escape sequences", () => {
      assert.equal(
        inspectWithCharlists(
          integerList([0, 7, 8, 9, 10, 11, 12, 13, 27, 127, 34, 92, 35, 123]),
          asCharlists,
        ),
        '~c"\\0\\a\\b\\t\\n\\v\\f\\r\\e\\d\\"\\\\\\#{"',
      );

      assert.equal(
        inspectWithCharlists(
          integerList([
            1, 0x1f, 0x80, 0x9f, 0xfffe, 0xffff, 0xa0, 0x200b, 0xfeff,
          ]),
          asCharlists,
        ),
        '~c"\\x01\\x1F\\x80\\x9F\\x{FFFE}\\x{FFFF}\\u00A0\\u200B\\uFEFF"',
      );
    });

    it(":as_charlists, the first and last code points around the surrogates", () => {
      assert.equal(
        inspectWithCharlists(
          integerList([0xd7ff, 0xe000, 0x10ffff]),
          asCharlists,
        ),
        '~c"\uD7FF\uE000\u{10FFFF}"',
      );

      for (const value of [0xd800, 0xdfff, 0x110000, -1]) {
        assert.equal(
          inspectWithCharlists(integerList([97, value]), asCharlists),
          `[97, ${value}]`,
        );
      }
    });

    it(":as_charlists, a list with an item that isn't a code point keeps the list form", () => {
      const a = Type.integer(97);

      assert.equal(
        inspectWithCharlists(Type.list([a, Type.float(98.0)]), asCharlists),
        "[97, 98.0]",
      );

      assert.equal(
        inspectWithCharlists(
          Type.list([a, Type.integer(2n ** 64n)]),
          asCharlists,
        ),
        "[97, 18446744073709551616]",
      );

      assert.equal(
        inspectWithCharlists(
          Type.improperList([a, Type.integer(98)]),
          asCharlists,
        ),
        "[97 | 98]",
      );

      assert.equal(
        inspectWithCharlists(
          Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
          asCharlists,
        ),
        "[a: 1]",
      );
    });

    it(":as_charlists, doesn't read the base and the limit", () => {
      assert.equal(
        inspectWithCharlists(integerList([1, 97]), asCharlists, {
          base: Type.atom("hex"),
          limit: Type.integer(0),
        }),
        '~c"\\x01a"',
      );
    });

    it("prints nested lists", () => {
      const term = Type.list([
        integerList([97]),
        Type.map([[Type.atom("a"), integerList([1])]]),
        Type.tuple([integerList([98]), Type.list()]),
      ]);

      assert.equal(
        inspectWithCharlists(term, asLists),
        "[[97], %{a: [1]}, {[98], []}]",
      );

      assert.equal(
        inspectWithCharlists(term, asCharlists),
        '[~c"a", %{a: ~c"\\x01"}, {~c"b", []}]',
      );
    });

    it(":infer, prints only a list of printable ASCII characters as a charlist", () => {
      const infer = Type.atom("infer");

      assert.equal(
        inspectWithCharlists(integerList([32, 126]), infer),
        '~c" ~"',
      );

      for (const value of [6, 14, 26, 28, 31, 127, 233]) {
        assert.equal(
          inspectWithCharlists(integerList([97, value]), infer),
          `[97, ${value}]`,
        );
      }
    });

    it("an unknown value, prints a charlist as a list", () => {
      for (const charlists of [Type.atom("abc"), Type.integer(1)]) {
        assert.equal(
          inspectWithCharlists(Type.charlist("abc"), charlists),
          "[97, 98, 99]",
        );
      }
    });

    it("empty list", () => {
      for (const charlists of [asLists, asCharlists, Type.atom("abc")]) {
        assert.equal(inspectWithCharlists(Type.list(), charlists), "[]");
      }
    });
  });

  describe("custom_options option", () => {
    const inspectSorted = (sortMaps) =>
      Interpreter.inspect(
        Type.map([
          [Type.atom("__struct__"), Type.integer(2)],
          [Type.atom("__exception__"), Type.integer(1)],
        ]),
        Type.keywordList([
          [
            Type.atom("custom_options"),
            Type.keywordList([[Type.atom("sort_maps"), sortMaps]]),
          ],
        ]),
      );

    it("any truthy sort_maps sorts", () => {
      assert.equal(
        inspectSorted(Type.integer(1)),
        "%{__exception__: 1, __struct__: 2}",
      );
    });
  });

  describe("printable_limit option", () => {
    const inspectWithLimit = (term, limit, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({
            printable_limit:
              typeof limit === "number" ? Type.integer(limit) : limit,
            ...opts,
          }).map(([name, value]) => [Type.atom(name), value]),
        ),
      );

    it("cuts a string longer than the limit", () => {
      // "abc", from text and from bytes
      for (const buildTerm of [
        () => Type.bitstring("abc"),
        () => Bitstring.fromBytes([97, 98, 99]),
      ]) {
        assert.equal(inspectWithLimit(buildTerm(), 2), '"ab" <> ...');
        assert.equal(inspectWithLimit(buildTerm(), 3), '"abc"');
        assert.equal(inspectWithLimit(buildTerm(), 4), '"abc"');
      }
    });

    it("zero", () => {
      assert.equal(inspectWithLimit(Type.bitstring("abc"), 0), '"" <> ...');
      assert.equal(inspectWithLimit(Type.bitstring(""), 0), '""');

      // No character is checked for being printable
      assert.equal(
        inspectWithLimit(Bitstring.fromBytes([255]), 0),
        '"" <> ...',
      );
    });

    it(":infinity", () => {
      const text = "a".repeat(5000);
      const infinity = Type.atom("infinity");

      assert.equal(
        inspectWithLimit(Type.bitstring(text), infinity),
        `"${text}"`,
      );

      assert.equal(
        inspectWithLimit(Bitstring.fromBytes([97, 255]), infinity, {
          binaries: Type.atom("as_strings"),
        }),
        '"a\\xFF"',
      );
    });

    it("defaults to 4096", () => {
      const text = "a".repeat(4096);

      assert.equal(Interpreter.inspect(Type.bitstring(text)), `"${text}"`);

      assert.equal(
        Interpreter.inspect(Type.bitstring(text + "a")),
        `"${text}" <> ...`,
      );
    });

    it("counts code points", () => {
      const text = "é全😀b";

      for (const buildTerm of [
        () => Type.bitstring(text),
        () => Bitstring.fromBytes(new TextEncoder().encode(text)),
      ]) {
        assert.equal(inspectWithLimit(buildTerm(), 2), '"é全" <> ...');
        assert.equal(inspectWithLimit(buildTerm(), 3), '"é全😀" <> ...');
        assert.equal(inspectWithLimit(buildTerm(), 4), '"é全😀b"');
      }
    });

    it("counts an escaped character as one", () => {
      assert.equal(
        inspectWithLimit(Type.bitstring('\n"\u200Bab'), 3),
        '"\\n\\"\\u200B" <> ...',
      );
    });

    it("counts an interpolation opener as one", () => {
      assert.equal(
        inspectWithLimit(Type.bitstring("#{#{a"), 1),
        '"\\#{" <> ...',
      );

      assert.equal(
        inspectWithLimit(Type.bitstring("#{#{a"), 2),
        '"\\#{\\#{" <> ...',
      );

      assert.equal(inspectWithLimit(Type.bitstring("#{#{a"), 3), '"\\#{\\#{a"');
      assert.equal(inspectWithLimit(Type.bitstring("#a"), 1), '"#" <> ...');
    });

    it("shows an invalid byte that an interpolation opener brings within the limit", () => {
      // "#{" and an invalid byte
      assert.equal(
        inspectWithLimit(Bitstring.fromBytes([35, 123, 255]), 2),
        '"\\#{\\xFF"',
      );
    });

    it("checks only the characters within the limit for being printable", () => {
      for (const term of [
        Bitstring.fromBytes([97, 98, 255]),
        Type.bitstring("ab\x01"),
      ]) {
        assert.equal(inspectWithLimit(term, 2), '"ab" <> ...');
      }

      assert.equal(
        inspectWithLimit(Bitstring.fromBytes([97, 98, 255]), 3),
        "<<97, 98, 255>>",
      );

      assert.equal(
        inspectWithLimit(Type.bitstring("ab\x01"), 3),
        "<<97, 98, 1>>",
      );
    });

    it("counts each invalid byte with :as_strings", () => {
      const term = Bitstring.fromBytes([97, 255, 254, 98]);
      const opts = {binaries: Type.atom("as_strings")};

      assert.equal(inspectWithLimit(term, 2, opts), '"a\\xFF" <> ...');
      assert.equal(inspectWithLimit(term, 3, opts), '"a\\xFF\\xFE" <> ...');
      assert.equal(inspectWithLimit(term, 4, opts), '"a\\xFF\\xFEb"');
    });

    it("isn't shared by nested strings", () => {
      const term = Type.list([
        Type.bitstring("abc"),
        Type.map([[Type.atom("a"), Type.bitstring("def")]]),
        Type.tuple([Type.bitstring("gh")]),
      ]);

      assert.equal(
        inspectWithLimit(term, 2),
        '["ab" <> ..., %{a: "de" <> ...}, {"gh"}]',
      );
    });
  });

  describe("printable_limit option, lists", () => {
    const inspectWithLimit = (term, limit, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({
            printable_limit:
              typeof limit === "number" ? Type.integer(limit) : limit,
            ...opts,
          }).map(([name, value]) => [Type.atom(name), value]),
        ),
      );

    const asCharlists = {charlists: Type.atom("as_charlists")};

    it("cuts a charlist longer than the limit", () => {
      const term = Type.charlist("abc");

      for (const opts of [{}, asCharlists]) {
        assert.equal(inspectWithLimit(term, 2, opts), '~c"ab" ++ ...');
        assert.equal(inspectWithLimit(term, 3, opts), '~c"abc"');
        assert.equal(inspectWithLimit(term, 4, opts), '~c"abc"');
      }
    });

    it("zero", () => {
      const keywordList = Type.keywordList([[Type.atom("a"), Type.integer(1)]]);

      for (const opts of [{}, asCharlists]) {
        assert.equal(
          inspectWithLimit(Type.charlist("abc"), 0, opts),
          '~c"" ++ ...',
        );

        // No item is checked for being a character
        assert.equal(inspectWithLimit(keywordList, 0, opts), '~c"" ++ ...');

        assert.equal(inspectWithLimit(Type.list(), 0, opts), "[]");
      }
    });

    it(":infinity", () => {
      const text = "a".repeat(5000);

      for (const opts of [{}, asCharlists]) {
        assert.equal(
          inspectWithLimit(Type.charlist(text), Type.atom("infinity"), opts),
          `~c"${text}"`,
        );
      }
    });

    it("defaults to 4096", () => {
      const text = "a".repeat(4096);

      assert.equal(Interpreter.inspect(Type.charlist(text)), `~c"${text}"`);

      assert.equal(
        Interpreter.inspect(Type.charlist(text + "a")),
        `~c"${text}" ++ ...`,
      );
    });

    it("counts an interpolation opener as two", () => {
      const term = Type.charlist("#{a");

      assert.equal(inspectWithLimit(term, 1), '~c"#" ++ ...');
      assert.equal(inspectWithLimit(term, 2), '~c"\\#{" ++ ...');
      assert.equal(inspectWithLimit(term, 3), '~c"\\#{a"');
    });

    it("checks only the items within the limit", () => {
      const term = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.atom("c"),
      ]);

      for (const opts of [{}, asCharlists]) {
        assert.equal(inspectWithLimit(term, 2, opts), '~c"ab" ++ ...');
        assert.equal(inspectWithLimit(term, 3, opts), "[97, 98, :c]");
      }
    });

    it("improper list", () => {
      const term = Type.improperList([Type.integer(97), Type.integer(98)]);

      for (const opts of [{}, asCharlists]) {
        assert.equal(inspectWithLimit(term, 1, opts), '~c"a" ++ ...');
        assert.equal(inspectWithLimit(term, 2, opts), "[97 | 98]");
      }
    });

    it("isn't shared by nested lists", () => {
      const term = Type.list([
        Type.charlist("abc"),
        Type.map([[Type.atom("a"), Type.charlist("def")]]),
        Type.tuple([Type.charlist("gh")]),
      ]);

      assert.equal(
        inspectWithLimit(term, 2),
        '[~c"ab" ++ ..., %{a: ~c"de" ++ ...}, {~c"gh"}]',
      );
    });

    it("negative, with :as_charlists, leaves out items from the end", () => {
      const term = Type.charlist("abc");

      assert.equal(inspectWithLimit(term, -1, asCharlists), '~c"ab" ++ ...');

      assert.equal(inspectWithLimit(term, -3, asCharlists), '~c"" ++ ...');
      assert.equal(inspectWithLimit(term, -5, asCharlists), '~c"" ++ ...');

      // The whole list is checked
      assert.equal(
        inspectWithLimit(
          Type.list([Type.integer(97), Type.atom("b")]),
          -1,
          asCharlists,
        ),
        "[97, :b]",
      );

      assert.equal(
        inspectWithLimit(
          Type.improperList([Type.integer(97), Type.integer(98)]),
          -1,
          asCharlists,
        ),
        "[97 | 98]",
      );
    });

    it("float, with :as_charlists, doesn't cut the charlist", () => {
      for (const limit of [0.0, 1.0, -1.5]) {
        assert.equal(
          inspectWithLimit(
            Type.charlist("abc"),
            Type.float(limit),
            asCharlists,
          ),
          '~c"abc"',
        );
      }
    });
  });

  describe("structs option", () => {
    // The keys are sorted, as their order on the server depends on the VM
    const inspectWithStructs = (term, structs, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList([
          [Type.atom("structs"), Type.boolean(structs)],
          [
            Type.atom("custom_options"),
            Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
          ],
          ...Object.entries(opts).map(([name, value]) => [
            Type.atom(name),
            value,
          ]),
        ]),
      );

    it("false, prints a range as a map", () => {
      assert.equal(
        inspectWithStructs(Type.range(1, 2, 1), false),
        "%{__struct__: Range, first: 1, last: 2, step: 1}",
      );
    });

    it("false, prints nested ranges as maps", () => {
      const range = Type.range(1, 2, 1);

      const term = Type.list([
        range,
        Type.tuple([Type.range(3, 4, 5)]),
        Type.map([[Type.atom("a"), range]]),
        Type.mapPut(range, Type.atom("last"), Type.range(3, 4, 1)),
      ]);

      assert.equal(
        inspectWithStructs(term, false),
        "[%{__struct__: Range, first: 1, last: 2, step: 1}, {%{__struct__: Range, first: 3, last: 4, step: 5}}, %{a: %{__struct__: Range, first: 1, last: 2, step: 1}}, %{__struct__: Range, first: 1, last: %{__struct__: Range, first: 3, last: 4, step: 1}, step: 1}]",
      );
    });

    it("false, with limit", () => {
      const term = Type.list([Type.range(1, 2, 1), Type.integer(3)]);

      for (const [limit, expected] of [
        [1, "[%{...}, ...]"],
        [3, "[%{__struct__: Range, first: 1, ...}, ...]"],
        [5, "[%{__struct__: Range, first: 1, last: 2, step: 1}, ...]"],
      ]) {
        assert.equal(
          inspectWithStructs(term, false, {limit: Type.integer(limit)}),
          expected,
        );
      }
    });

    it("false, with base", () => {
      assert.equal(
        inspectWithStructs(Type.range(10, 255, 5), false, {
          base: Type.atom("hex"),
        }),
        "%{__struct__: Range, first: 0xA, last: 0xFF, step: 0x5}",
      );
    });

    it("false, with pretty and width", () => {
      assert.equal(
        inspectWithStructs(Type.range(1, 2, 1), false, {
          pretty: Type.boolean(true),
          width: Type.integer(20),
        }),
        "%{\n  __struct__: Range,\n  first: 1,\n  last: 2,\n  step: 1\n}",
      );
    });

    it("false, prints a query as a map", () => {
      assert.equal(
        inspectWithStructs(filteredQueryFixture(), false),
        "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, filter: [{:priority, :in, [255]}], include: %{}, skip: nil, sort: [], source: nil, take: 20, trust: false}",
      );
    });

    it("true, prints a range as a range", () => {
      assert.equal(
        inspectWithStructs(Type.list([Type.range(1, 2, 1)]), true),
        "[1..2]",
      );
    });

    it("false, prints a struct with an implementation as a map", () => {
      const term = module4Fixture(module4Fixture(Type.integer(1)));

      assert.equal(
        inspectWithStructs(term, false),
        `%{__struct__: ${MODULE_4}, value: %{__struct__: ${MODULE_4}, value: 1}}`,
      );
    });
  });

  describe("safe option", () => {
    const trapKey = Type.atom("inspect_trap");

    const runtimeError = (message) =>
      Type.struct("RuntimeError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("message"), Type.bitstring(message)],
      ]);

    // The keys are sorted, as their order on the server depends on the VM
    const inspectWith = (term, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList([
          ...Object.entries(opts).map(([name, value]) => [
            Type.atom(name),
            value,
          ]),
          [
            Type.atom("custom_options"),
            Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
          ],
        ]),
      );

    const catchThrown = (fun) => {
      try {
        fun();
      } catch (error) {
        return error;
      }

      return assert.fail("nothing was thrown");
    };

    const thrownValue = (error) =>
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      Interpreter.catchError(error).value;

    const assertNoTrap = () =>
      assert.isUndefined(ERTS.processDictionary.get(trapKey));

    afterEach(() => ERTS.processDictionary.delete(trapKey));

    it("true, prints the error an implementation raises", () => {
      const term = Type.list([
        module6Fixture("error", runtimeError("a\n\nb\n")),
        Type.integer(1),
      ]);

      for (const opts of [
        {},
        {safe: Type.boolean(true)},
        {safe: Type.integer(1)},
      ]) {
        assert.equal(
          inspectWith(term, opts),
          `[#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n\n      b\n      """\n\n  while inspecting:\n\n      %{\n        __struct__: ${MODULE_6},\n        kind: :error,\n        nested: nil,\n        reason: %RuntimeError{message: "a\\n\\nb\\n"}\n      }\n>, 1]`,
        );
      }
    });

    it("true, prints a reason that isn't an exception as one", () => {
      assert.equal(
        inspectWith(module6Fixture("error", Type.atom("badarith")), {
          width: Type.integer(200),
        }),
        `#Inspect.Error<\n    got ArithmeticError with message:\n\n      """\n      bad argument in arithmetic expression\n      """\n\n  while inspecting:\n\n      %{__struct__: ${MODULE_6}, kind: :error, nested: nil, reason: :badarith}\n>`,
      );
    });

    it("true, prints a struct that raises inside another that raises as a map", () => {
      const term = module6Fixture(
        "error",
        runtimeError("a"),
        module6Fixture("error", Type.integer(1)),
      );

      assert.equal(
        inspectWith(term, {width: Type.integer(500)}),
        `#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n      """\n\n  while inspecting:\n\n      %{__struct__: ${MODULE_6}, kind: :error, nested: %{__struct__: ${MODULE_6}, kind: :error, nested: nil, reason: 1}, reason: %RuntimeError{message: "a"}}\n>`,
      );
    });

    it("true, prints the error raised inside a query", () => {
      // The limit hides the take field in the map
      assert.equal(
        inspectWith(queryFixture({take: Type.integer(20)}), {
          base: Type.atom("abc"),
          limit: Type.integer(3),
        }),
        '#Inspect.Error<\n    got CaseClauseError with message:\n\n      """\n      no case clause matching:\n\n          :abc\n      """\n\n  while inspecting:\n\n      %{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, ...}\n>',
      );
    });

    it("true, raises the error raised when the struct is printed as a map", () => {
      const base = Type.atom("abc");

      assertBoxedError(
        () => inspectWith(Type.range(1, 2, 1), {base}),
        "CaseClauseError",
        buildCaseClauseErrorMsg(base),
      );

      assertNoTrap();
    });

    it("false, raises the error", () => {
      const term = Type.list([module6Fixture("error", runtimeError("a"))]);

      for (const safe of [Type.boolean(false), Type.nil()]) {
        const error = catchThrown(() =>
          inspectWith(term, {safe, width: Type.integer(200)}),
        );

        assert.instanceOf(error, HologramBoxedError);

        assert.deepStrictEqual(
          thrownValue(error),
          Type.struct("Inspect.Error", [
            [Type.atom("__exception__"), Type.boolean(true)],
            [Type.atom("exception_message"), Type.bitstring("a")],
            [Type.atom("exception_module"), Type.alias("RuntimeError")],
            [
              Type.atom("inspected_struct"),
              Type.bitstring(
                `%{__struct__: ${MODULE_6}, kind: :error, nested: nil, reason: %RuntimeError{message: "a"}}`,
              ),
            ],
            [Type.atom("stacktrace"), Type.list()],
          ]),
        );
      }
    });

    // Client-only: on the server every frame has a module and a function.
    it("a frame with no module and function is left out of the printed error, not the raised one", () => {
      const exception = sinon.spy(
        globalThis.Elixir_Inspect_Error,
        "exception/1",
      );

      const stacktraceWith = (safe) => {
        exception.resetHistory();

        try {
          inspectWith(queryFixture({take: Type.integer(20)}), {
            base: Type.atom("abc"),
            limit: Type.integer(3),
            safe: Type.boolean(safe),
          });
        } catch {
          // Raised when safe is false.
        }

        sinon.assert.calledOnce(exception);

        return Interpreter.accessKeywordListElement(
          exception.firstCall.args[0],
          Type.atom("stacktrace"),
        );
      };

      try {
        assert.deepStrictEqual(stacktraceWith(true), Type.list());
        assert.equal(Type.listLength(stacktraceWith(false)), 1);
      } finally {
        exception.restore();
      }
    });

    it("a throw and an exit pass through", () => {
      for (const kind of ["throw", "exit"]) {
        const error = catchThrown(() =>
          inspectWith(Type.list([module6Fixture(kind, Type.atom("abc"))])),
        );

        const caught = Interpreter.catchError(error);

        assert.deepStrictEqual(caught.kind, Type.atom(kind));
        assert.deepStrictEqual(thrownValue(error), Type.atom("abc"));
      }
    });

    it("the trap is deleted after a raise", () => {
      const term = module6Fixture("error", runtimeError("a"));

      inspectWith(term);
      assertNoTrap();

      catchThrown(() => inspectWith(term, {safe: Type.boolean(false)}));
      assertNoTrap();
    });

    it("the trap is deleted after a throw", () => {
      const term = module6Fixture(
        "error",
        runtimeError("a"),
        module6Fixture("throw", Type.atom("abc")),
      );

      const error = catchThrown(() => inspectWith(term));

      assert.deepStrictEqual(thrownValue(error), Type.atom("abc"));

      assertNoTrap();
    });

    it("a struct that raises is printed as a map when the trap is set", () => {
      ERTS.processDictionary.put(trapKey, Type.boolean(true));

      const term = Type.list([
        module6Fixture("error", Type.integer(1)),
        Type.integer(2),
      ]);

      assert.equal(
        inspectWith(term),
        `[%{__struct__: ${MODULE_6}, kind: :error, nested: nil, reason: 1}, 2]`,
      );

      assert.deepStrictEqual(
        ERTS.processDictionary.get(trapKey),
        Type.boolean(true),
      );
    });

    // Client-only: the server has no setting that turns stacktraces on.
    it("the error keeps the stacktrace of the raise when client stacktraces are on", () => {
      const error = raiseWithFrames(() =>
        inspectWith(Type.range(1, 2, 1), {
          base: Type.atom("abc"),
          limit: Type.integer(0),
          safe: Type.boolean(false),
        }),
      );

      const inspectError = thrownValue(error);

      const stacktrace = Type.listToArray(
        Type.mapGet(inspectError, Type.atom("stacktrace")),
      );

      assert.isNotEmpty(stacktrace);

      assert.deepStrictEqual(
        Type.listToArray(Interpreter.boxStacktrace(error)),
        stacktrace,
      );
    });
  });

  // Client-only: the server has every function.
  describe("function the client doesn't have", () => {
    const struct4 = module4Fixture(Type.integer(1));
    const unportedMessage = "Function :my_module.my_fun/1 is not yet ported";

    const throwUnported = () =>
      Interpreter.raiseNotYetPortedError("my_module", "my_fun", 1);

    let implementation, stub;

    const catchThrown = (fun) => {
      try {
        fun();
      } catch (error) {
        return error;
      }

      return assert.fail("nothing was thrown");
    };

    const inspectWith = (term, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries({width: Type.integer(200), ...opts}).map(
            ([name, value]) => [Type.atom(name), value],
          ),
        ),
      );

    // An inspect_fun that calls the implementation of each struct.
    const customFun = Type.compiledFunction(
      Type.atom("my_module"),
      "-my_fun/0-fun-0-",
      2,
      0,
      12345,
      [],
      (term, opts) => globalThis.Elixir_Inspect["inspect/2"](term, opts),
    );

    const assertErrorText = (text, before = "", after = "") => {
      assert.isTrue(
        text.startsWith(
          `${before}#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      ${unportedMessage}.\n`,
        ),
        text,
      );

      assert.isTrue(
        text.endsWith(
          `  while inspecting:\n\n      %{__struct__: ${MODULE_4}, value: 1}\n>${after}`,
        ),
        text,
      );
    };

    beforeEach(() => {
      implementation = throwUnported;

      stub = sinon
        .stub(
          globalThis[Interpreter.moduleJsName(`Elixir.Inspect.${MODULE_4}`)],
          "inspect/2",
        )
        .callsFake(() => implementation());
    });

    afterEach(() => stub.restore());

    it("prints an error with the JS error's message", () => {
      assertErrorText(inspectWith(struct4));
    });

    it("prints the error inside a list", () => {
      const term = Type.list([Type.integer(1), struct4, Type.integer(2)]);

      assertErrorText(inspectWith(term), "[1, ", ", 2]");
    });

    it("prints the error with a custom inspect_fun", () => {
      assertErrorText(inspectWith(struct4, {inspect_fun: customFun}));
    });

    it("prints an error for a regex with a part the engine lacks", () => {
      for (const [pattern, part] of [
        ["(*sr:a)", "scriptRun"],
        ["(*asr:a)", "scriptRun"],
      ]) {
        implementation = () =>
          Erlang_Re["run/3"](
            Type.bitstring("a"),
            Type.bitstring(pattern),
            Type.list([Type.atom("unicode")]),
          );

        const text = inspectWith(struct4);

        assert.isTrue(
          text.startsWith("#Inspect.Error<\n    got RuntimeError"),
          text,
        );

        assert.include(
          text,
          `Function :re.run/3 is not yet ported for the ${part} part of a pattern.`,
        );
      }
    });

    it("prints the struct as a map inside the text of another error", () => {
      const text = inspectWith(
        module6Fixture("error", Type.atom("badarith"), struct4),
      );

      assert.include(text, "got ArithmeticError with message:");
      assert.include(text, `nested: %{__struct__: ${MODULE_4}, value: 1}`);
      assert.notInclude(text, unportedMessage);
    });

    it("passes through with safe: false", () => {
      const error = new HologramInterpreterError("my message", {
        isUnported: true,
      });

      implementation = () => {
        throw error;
      };

      for (const opts of [{}, {inspect_fun: customFun}]) {
        const thrown = catchThrown(() =>
          inspectWith(Type.list([struct4]), {
            safe: Type.boolean(false),
            ...opts,
          }),
        );

        assert.strictEqual(thrown, error);
      }

      assert.isUndefined(ERTS.processDictionary.get(Type.atom("inspect_trap")));
    });

    it("passes through with safe: false when a nested struct throws another JS error", () => {
      const errors = [
        new HologramInterpreterError("my message", {isUnported: true}),
        new TypeError("my fault"),
      ];

      const [error] = errors;

      implementation = () => {
        throw errors.shift();
      };

      const thrown = catchThrown(() =>
        inspectWith(module4Fixture(struct4), {safe: Type.boolean(false)}),
      );

      assert.strictEqual(thrown, error);
    });

    it("another HologramInterpreterError passes through", () => {
      const error = new HologramInterpreterError(
        "my_fun/1 is not yet implemented in Hologram",
      );

      implementation = () => {
        throw error;
      };

      assert.strictEqual(
        catchThrown(() => inspectWith(struct4)),
        error,
      );
    });

    it("the errors of the ported functions that lack a case count", () => {
      for (const fun of [
        () =>
          Erlang["match_spec_test/3"](
            Type.list(),
            Type.list(),
            Type.atom("trace"),
          ),
        () => Erlang["system_info/1"](Type.atom("snifs")),
        () => Erlang["term_to_binary/1"]({entity: "MyEntity"}),
        () => Elixir_Exception["format_stacktrace/1"](Type.nil()),
        () =>
          Bitstring.decodeSegmentChunk(
            Type.bitstringSegment(Type.variablePattern("a"), {type: "utf16"}),
            Bitstring.fromBytes([0, 97]),
          ),
      ]) {
        assert.isTrue(HologramInterpreterError.isUnported(catchThrown(fun)));
      }
    });
  });

  // Client-only: the server doesn't run out of the stack.
  describe("JS stack overflow", () => {
    const opts = Type.keywordList([
      [Type.atom("limit"), Type.atom("infinity")],
    ]);

    // Prints the term with the given implementation of the struct type.
    const inspectWithImplementation = (
      type,
      implementation,
      term,
      options = opts,
    ) => {
      const moduleName = Interpreter.moduleJsName(`Elixir.Inspect.${type}`);

      const stub = sinon
        .stub(globalThis[moduleName], "inspect/2")
        .callsFake(implementation);

      try {
        return Interpreter.inspect(term, options);
      } finally {
        stub.restore();
      }
    };

    const inspectWithThrown = (buildThrown, options) =>
      inspectWithImplementation(
        MODULE_4,
        () => {
          throw buildThrown();
        },
        module4Fixture(Type.integer(1)),
        options,
      );

    // Prints a struct whose implementation raises or throws deeply nested structs.
    const inspectWithDeepReason = (kind, options) =>
      inspectWithImplementation(
        MODULE_5,
        () =>
          Erlang["raise/3"](Type.atom(kind), nestedStructs(5_000), Type.list()),
        module5Fixture(Type.integer(1)),
        options,
      );

    // Prints a struct that holds the value and whose implementation raises.
    const inspectWithRaising = (value, options) =>
      inspectWithImplementation(
        MODULE_5,
        () =>
          Erlang["raise/3"](
            Type.atom("error"),
            Type.atom("badarith"),
            Type.list(),
          ),
        module5Fixture(value),
        options,
      );

    const catchThrown = (fun) => {
      try {
        fun();
      } catch (error) {
        return Interpreter.catchError(error);
      }

      return assert.fail("nothing was thrown");
    };

    const nestedStructs = (depth) => {
      let term = Type.integer(1);

      for (let i = 0; i < depth; ++i) {
        term = module4Fixture(term);
      }

      return term;
    };

    const nestedMapsText = (depth) =>
      `%{__struct__: ${MODULE_4}, value: `.repeat(depth) +
      "1" +
      "}".repeat(depth);

    const structAsMap = `%{__struct__: ${MODULE_4}, value: 1}`;

    it("prints deeply nested structs as maps", () => {
      assert.equal(
        Interpreter.inspect(nestedStructs(5_000), opts),
        nestedMapsText(5_000),
      );

      assert.equal(Interpreter.inspect(nestedStructs(1), opts), "#Module4<1>");
    });

    // Each call prints its own term as maps, so the depth where the maps start varies
    it("prints the inner structs as maps when the implementations call inspect", () => {
      const depth = 5_000;

      const text = inspectWithImplementation(
        MODULE_4,
        (term) =>
          Type.bitstring(
            `#N<${Interpreter.inspect(Type.mapGet(term, Type.atom("value")), opts)}>`,
          ),
        nestedStructs(depth),
      );

      const structCount = text.split("#N<").length - 1;

      assert.isAbove(structCount, 0);
      assert.isBelow(structCount, depth);

      // Not assert.equal(), whose message would hold both texts
      assert.isTrue(
        text ===
          "#N<".repeat(structCount) +
            nestedMapsText(depth - structCount) +
            ">".repeat(structCount),
      );
    });

    it("keeps an error with deeply nested structs, safe: true", () => {
      const text = inspectWithDeepReason("error", opts);

      assert.isTrue(
        text.startsWith(
          `#Inspect.Error<\n    got ErlangError with message:\n\n      """\n      Erlang error: %{__struct__: ${MODULE_4}, value: %{`,
        ),
      );

      assert.isTrue(
        text.endsWith(
          `  while inspecting:\n\n      %{\n        __struct__: ${MODULE_5},\n        result: 1\n      }\n>`,
        ),
      );
    });

    it("keeps an error with deeply nested structs, safe: false", () => {
      const options = Type.keywordList([
        [Type.atom("safe"), Type.boolean(false)],
      ]);

      const caught = catchThrown(() => inspectWithDeepReason("error", options));

      assert.deepStrictEqual(caught.kind, Type.atom("error"));

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Type.mapGet(caught.value, Type.atom("__struct__")),
        Type.alias("Inspect.Error"),
      );
    });

    it("keeps the error of a struct that holds deeply nested structs, safe: true", () => {
      // Without the width, the indentation makes a text of 75 million characters
      const options = Type.keywordList([
        [Type.atom("limit"), Type.atom("infinity")],
        [Type.atom("width"), Type.atom("infinity")],
      ]);

      const text = inspectWithRaising(nestedStructs(5_000), options);

      assert.isTrue(
        text.startsWith(
          '#Inspect.Error<\n    got ArithmeticError with message:\n\n      """\n      bad argument in arithmetic expression\n      """\n\n  while inspecting:\n\n      %{',
        ),
      );

      // The nested structs are maps too
      assert.equal(text.split(`__struct__: ${MODULE_4},`).length - 1, 5_000);
      assert.notInclude(text, "#Module4<");
    });

    it("keeps the error of a struct that holds deeply nested structs, safe: false", () => {
      const options = Type.keywordList([
        [Type.atom("safe"), Type.boolean(false)],
      ]);

      const caught = catchThrown(() =>
        inspectWithRaising(nestedStructs(5_000), options),
      );

      assert.deepStrictEqual(caught.kind, Type.atom("error"));

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Type.mapGet(caught.value, Type.atom("exception_module")),
        Type.alias("ArithmeticError"),
      );
    });

    it("a throw of deeply nested structs passes through", () => {
      const caught = catchThrown(() => inspectWithDeepReason("throw", opts));

      assert.deepStrictEqual(caught.kind, Type.atom("throw"));

      // The outermost struct of the chain
      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Type.mapGet(caught.value, Type.atom("__struct__")),
        Type.alias(MODULE_4),
      );
    });

    it("leaves no call stack frames and puts the trap back", () => {
      const trapKey = Type.atom("inspect_trap");
      const frameCount = CallStack.frames().length;

      for (const trap of [undefined, Type.nil()]) {
        if (trap !== undefined) ERTS.processDictionary.put(trapKey, trap);

        try {
          const text = inspectWithThrown(() => {
            CallStack.push({});
            ERTS.processDictionary.put(trapKey, Type.boolean(true));

            return new RangeError("Maximum call stack size exceeded");
          });

          assert.equal(text, structAsMap);
          assert.equal(CallStack.frames().length, frameCount);

          assert.deepStrictEqual(ERTS.processDictionary.get(trapKey), trap);
        } finally {
          ERTS.processDictionary.delete(trapKey);
        }
      }
    });

    it("recognizes the errors of the JS engines", () => {
      class InternalError extends Error {
        name = "InternalError";
      }

      for (const buildThrown of [
        () => new RangeError("Maximum call stack size exceeded"),
        () => new RangeError("Maximum call stack size exceeded."),
        () => new InternalError("too much recursion"),
      ]) {
        assert.equal(inspectWithThrown(buildThrown), structAsMap);
      }
    });

    it("keeps the colors of a struct printed as a map", () => {
      const text = inspectWithThrown(
        () => new RangeError("Maximum call stack size exceeded"),
        Type.keywordList([
          [
            Type.atom("syntax_colors"),
            Type.keywordList([[Type.atom("number"), Type.atom("red")]]),
          ],
        ]),
      );

      assert.equal(text, structAsMap.replace(/\b1\b/, "\x1b[31m1\x1b[0m"));
    });

    it("rethrows other JS errors", () => {
      for (const thrown of [
        new RangeError("Invalid array length"),
        new Error("too much recursion"),
        new TypeError("Maximum call stack size exceeded"),
        null,
      ]) {
        let caught;

        try {
          inspectWithThrown(() => thrown);
          assert.fail("nothing was thrown");
        } catch (error) {
          caught = error;
        }

        assert.strictEqual(caught, thrown);
      }
    });
  });

  describe("inspect_fun option", () => {
    const raise = () => Interpreter.raiseError("RuntimeError", "a");

    const struct4 = module4Fixture(Type.integer(1));

    // An inspect_fun that calls the given JS function, and passes the terms it returns null for on to
    // Inspect.inspect/2.
    const buildFun = (callback) =>
      Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        2,
        0,
        12345,
        [],
        (term, opts) =>
          callback(term, opts) ??
          globalThis.Elixir_Inspect["inspect/2"](term, opts),
      );

    const isStructOf = (term, type) => Type.isStruct(term, type);

    const markInteger = (term) =>
      Type.isInteger(term) ? Type.bitstring(`<${term}>`) : null;

    const markingFun = buildFun(markInteger);

    // The keys are sorted, as their order on the server depends on the VM
    const inspectWith = (term, inspectFun, opts = {}) =>
      Interpreter.inspect(
        term,
        Type.keywordList([
          ...Object.entries({inspect_fun: inspectFun, ...opts}).map(
            ([name, value]) => [Type.atom(name), value],
          ),
          [
            Type.atom("custom_options"),
            Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
          ],
        ]),
      );

    it("gets every nested term", () => {
      const term = Type.list([
        Type.integer(1),
        Type.tuple([
          Type.integer(2),
          Type.map([
            [Type.integer(3), Type.range(1, 2, 1)],
            [
              Type.atom("a"),
              Type.keywordList([[Type.atom("b"), Type.integer(4)]]),
            ],
          ]),
        ]),
        Type.bitstring("a"),
        module4Fixture(Type.improperList([Type.integer(5), Type.integer(6)])),
      ]);

      assert.equal(
        inspectWith(term, markingFun),
        '[<1>, {<2>, %{<3> => <1>..<2>, :a => [b: <4>]}}, "a", #Module4<[<5> | <6>]>]',
      );
    });

    it("gets structs", () => {
      const fun = buildFun((term) => {
        if (isStructOf(term, MODULE_4)) return Type.bitstring("hidden");
        if (isStructOf(term, "Hologram.Query")) return Type.bitstring("query");

        return null;
      });

      const term = Type.list([
        struct4,
        module3Fixture(Type.integer(1), module4Fixture()),
        filteredQueryFixture(),
      ]);

      assert.equal(
        inspectWith(term, fun),
        `[hidden, %${MODULE_3}{b: 1, a: hidden}, query]`,
      );
    });

    it("gets the values of a query", () => {
      assert.equal(
        inspectWith(filteredQueryFixture(), markingFun),
        "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [<255>]}], take: <20>}",
      );
    });

    it("with limit, pretty and width", () => {
      const term = Type.list([
        Type.integer(1),
        Type.tuple([Type.integer(2), Type.integer(3)]),
        module4Fixture(Type.list([Type.integer(4), Type.integer(5)])),
        Type.integer(6),
      ]);

      assert.equal(
        inspectWith(term, markingFun, {limit: Type.integer(4)}),
        "[<1>, {<2>, <3>}, ...]",
      );

      assert.equal(
        inspectWith(term, markingFun, {
          pretty: Type.boolean(true),
          width: Type.integer(20),
        }),
        "[\n  <1>,\n  {<2>, <3>},\n  #Module4<[<4>,\n   <5>]>,\n  <6>\n]",
      );
    });

    it("gives back options for what comes next", () => {
      const changes = {
        default: [
          "inspect_fun",
          Interpreter.buildFunctionCapture(
            Type.alias("Inspect"),
            Type.atom("inspect"),
            2,
          ),
        ],
        hex: ["base", Type.atom("hex")],
        limit: ["limit", Type.integer(1)],
      };

      const fun = buildFun((term, opts) => {
        if (!Type.isAtom(term)) return null;

        const name = Type.atomToString(term);
        const change = changes[name];

        return change
          ? Type.tuple([
              Type.bitstring(name),
              Type.mapPut(opts, Type.atom(change[0]), change[1]),
            ])
          : Type.bitstring(`<${name}>`);
      });

      const int255 = Type.integer(255);

      assert.equal(
        inspectWith(
          Type.list([
            int255,
            Type.atom("hex"),
            Type.tuple([int255]),
            Type.atom("a"),
            Type.atom("default"),
            Type.atom("a"),
            int255,
          ]),
          fun,
        ),
        "[255, hex, {0xFF}, <a>, default, :a, 0xFF]",
      );

      assert.equal(
        inspectWith(
          Type.list([
            Type.integer(1),
            Type.atom("limit"),
            Type.integer(2),
            Type.integer(3),
          ]),
          fun,
        ),
        "[1, limit, 2, ...]",
      );
    });

    it("with structs: false", () => {
      assert.equal(
        inspectWith(Type.list([struct4]), markingFun, {
          structs: Type.boolean(false),
        }),
        `[%{__struct__: ${MODULE_4}, value: <1>}]`,
      );
    });

    it("lets through what it raises for a term that isn't a struct", () => {
      assertBoxedError(
        () => inspectWith(Type.list([Type.integer(1)]), buildFun(raise)),
        "RuntimeError",
        "a",
      );
    });

    it("prints the error it raises for a struct with the default function", () => {
      const fun = buildFun((term) =>
        isStructOf(term, MODULE_4) ? raise() : markInteger(term),
      );

      assert.equal(
        inspectWith(Type.list([struct4, Type.integer(2)]), fun, {
          width: Type.integer(200),
        }),
        `[#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n      """\n\n  while inspecting:\n\n      %{__struct__: ${MODULE_4}, value: 1}\n>, <2>]`,
      );

      try {
        inspectWith(module4Fixture(), fun, {safe: Type.boolean(false)});
        assert.fail("nothing was raised");
      } catch (error) {
        assert.isTrue(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          isStructOf(Interpreter.catchError(error).value, "Inspect.Error"),
        );
      }
    });

    it("raises BadFunctionError if it isn't a function", () => {
      assertBoxedError(
        () => inspectWith(Type.integer(1), Type.atom("abc")),
        "BadFunctionError",
        "expected a function, got: :abc",
      );
    });

    it("calls another function of Inspect with two params", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Inspect"),
        Type.atom("nope"),
        2,
      );

      // A missing function of a build's module does the same
      globalThis.Elixir_Inspect["nope/2"] = (...args) =>
        Interpreter.raiseUndefinedFunctionError(
          Type.alias("Inspect"),
          "nope",
          args,
        );

      try {
        assertBoxedError(
          () => inspectWith(Type.integer(1), fun),
          "UndefinedFunctionError",
          "function Inspect.nope/2 is undefined or private",
        );
      } finally {
        delete globalThis.Elixir_Inspect["nope/2"];
      }
    });

    const withDefaultFun = (defaultFun, fun) => {
      const key = Type.tuple([
        Type.alias("Inspect.Opts"),
        Type.atom("inspect_fun"),
      ]);

      Erlang_Persistent_Term["put/2"](key, defaultFun);

      try {
        fun();
      } finally {
        Erlang_Persistent_Term["erase/1"](key);
      }
    };

    it("defaults to the function set with Inspect.Opts.default_inspect_fun/1", () => {
      const marked = Type.atom("inspect_fun_test");

      const defaultFun = buildFun((term) =>
        Interpreter.isStrictlyEqual(term, marked)
          ? Type.bitstring("marked")
          : null,
      );

      const protocolFun = Interpreter.buildFunctionCapture(
        Type.alias("Inspect"),
        Type.atom("inspect"),
        2,
      );

      const term = Type.list([Type.integer(1), marked]);

      withDefaultFun(defaultFun, () => {
        assert.equal(Interpreter.inspect(term), "[1, marked]");
        assert.equal(inspectWith(term, protocolFun), "[1, :inspect_fun_test]");

        const fun = buildFun((term) =>
          isStructOf(term, MODULE_4) ? raise() : null,
        );

        assert.include(
          inspectWith(module4Fixture(marked), fun),
          "value: marked",
        );
      });
    });

    it("raises what the default function raises", () => {
      const defaultFun = buildFun((term) =>
        Interpreter.isStrictlyEqual(term, Type.atom("inspect_fun_test"))
          ? raise()
          : null,
      );

      withDefaultFun(defaultFun, () =>
        assertBoxedError(
          () =>
            Interpreter.inspect(
              Type.list([Type.integer(1), Type.atom("inspect_fun_test")]),
            ),
          "RuntimeError",
          "a",
        ),
      );
    });

    // Client-only: on the server the function would break the tests that run at the same time.
    //
    // The report of the error prints terms too, with the function, which raises again.
    it("raises what a default function that raises for every term raises", () => {
      const term = Type.list([Type.integer(1)]);
      let callCount = 0;

      const catchWithDefaultFun = (raiseInFun) => {
        const defaultFun = buildFun(() => {
          ++callCount;
          return raiseInFun();
        });

        let error;

        withDefaultFun(defaultFun, () => {
          try {
            Interpreter.inspect(term);
          } catch (thrown) {
            error = thrown;
          }
        });

        return error;
      };

      const raisedError = catchWithDefaultFun(raise);

      assert.isTrue(HologramBoxedError.isError(raisedError));
      assert.isTrue(isStructOf(raisedError.struct, "RuntimeError"));
      assert.include(raisedError.message, "(RuntimeError) a");

      const thrownError = catchWithDefaultFun(() => Erlang["throw/1"](term));

      assert.isTrue(HologramBoxedError.is(thrownError));
      assert.deepEqual(thrownError.kind, Type.atom("throw"));
      assert.include(thrownError.message, "a value that can't be inspected");
      assert.notInclude(thrownError.message, "[1]");

      assert.isBelow(callCount, 20);
    });

    // Client-only: the server has every function and every case of it.
    it("names the missing function or case that a default function calls", () => {
      const calls = [
        [
          () => Interpreter.raiseNotYetPortedError("aaa_bbb", "my_fun", 2),
          "Function :aaa_bbb.my_fun/2 is not yet ported.",
        ],
        [
          () => Erlang["process_info/2"](ERTS.INIT_PID, Type.atom("memory")),
          "Function :erlang.process_info/2 is not yet ported for the :memory item.",
        ],
        [
          () => Erlang["system_info/1"](Type.atom("snifs")),
          "the :snifs system info item is not yet implemented in Hologram",
        ],
      ];

      for (const [call, message] of calls) {
        withDefaultFun(buildFun(call), () =>
          assert.throw(
            () => Interpreter.inspect(Type.integer(1)),
            HologramInterpreterError,
            message,
          ),
        );
      }
    });

    // Client-only: on the server every value is a term.
    it("doesn't get a value that isn't a term", () => {
      const callback = sinon.fake.returns(null);

      assert.equal(
        inspectWith(Type.list([{a: 1}]), buildFun(callback)),
        '[{"a":1}]',
      );

      sinon.assert.calledOnce(callback);
    });

    // Client-only: the server has the implementation of every struct.
    it("a struct whose implementation the client doesn't have is printed as a map if the function doesn't print it", () => {
      const term = Type.struct("MyApp.NotLoaded", [
        [Type.atom("a"), Type.integer(1)],
      ]);

      assert.equal(
        inspectWith(term, markingFun),
        "%{__struct__: MyApp.NotLoaded, a: <1>}",
      );

      assert.equal(
        inspectWith(
          term,
          buildFun(() => Type.bitstring("hidden")),
        ),
        "hidden",
      );

      assert.include(
        inspectWith(term, buildFun(raise)),
        "got RuntimeError with message",
      );
    });

    // Client-only: the server has the implementation of every struct.
    it("shows the error of another missing function than that implementation's inspect/2", () => {
      const term = Type.struct("MyApp.NotLoaded", [
        [Type.atom("a"), Type.integer(1)],
      ]);

      const callMissingFunction = (module, functionName, args) =>
        buildFun(() =>
          Interpreter.applySync(
            Type.alias(module),
            Type.atom(functionName),
            Type.list(args),
          ),
        );

      for (const [module, functionName, args] of [
        ["MyApp.Missing", "foo", []],
        ["MyApp.Missing", "inspect", [term, term]],
        ["Inspect.MyApp.NotLoaded", "foo", [term, term]],
        ["Inspect.MyApp.NotLoaded", "inspect", [term]],
      ]) {
        const text = inspectWith(
          term,
          callMissingFunction(module, functionName, args),
        );

        assert.include(text, "got UndefinedFunctionError with message");
        assert.include(text, `${module}.${functionName}/${args.length}`);
      }
    });

    // Client-only: the server doesn't run out of the stack.
    describe("JS stack overflow", () => {
      const nest = (depth, wrap) => {
        let term = Type.integer(1);

        for (let i = 0; i < depth; ++i) term = wrap(term);

        return term;
      };

      const assertOverflow = (fun) =>
        assert.throws(fun, RangeError, "Maximum call stack size exceeded");

      it("lets the error through for deeply nested terms", () => {
        const wrapInList = (term) => Type.list([term]);

        for (const wrap of [wrapInList, module4Fixture]) {
          assertOverflow(() =>
            inspectWith(nest(5_000, wrap), markingFun, {
              limit: Type.atom("infinity"),
            }),
          );
        }
      });

      it("lets the error through when an implementation gave back options with the function", () => {
        const stub = sinon
          .stub(
            globalThis[Interpreter.moduleJsName(`Elixir.Inspect.${MODULE_5}`)],
            "inspect/2",
          )
          .callsFake((_term, opts) =>
            Type.tuple([
              Type.bitstring("installed"),
              Type.mapPut(opts, Type.atom("inspect_fun"), markingFun),
            ]),
          );

        const inspectAfterInstall = (depth) =>
          Interpreter.inspect(
            Type.list([
              module5Fixture(Type.integer(1)),
              nest(depth, module4Fixture),
            ]),
            Type.keywordList([[Type.atom("limit"), Type.atom("infinity")]]),
          );

        try {
          assert.include(inspectAfterInstall(1), "<1>");
          assertOverflow(() => inspectAfterInstall(5_000));

          // The next call without the function still falls back to maps
          assert.include(
            Interpreter.inspect(
              nest(5_000, module4Fixture),
              Type.keywordList([[Type.atom("limit"), Type.atom("infinity")]]),
            ),
            `%{__struct__: ${MODULE_4}`,
          );
        } finally {
          stub.restore();
        }
      });

      // Printing again at each level would double the time with each one
      it("lets the error through at once when the function calls inspect without an end", () => {
        let callCount = 0;

        const fun = buildFun((term) => {
          // Ends the test when the time doubles
          if (++callCount > 100_000) throw new Error("too many calls");

          return Type.bitstring(inspectWith(term, fun));
        });

        assertOverflow(() => inspectWith(Type.integer(1), fun));
        assertOverflow(() => inspectWith(struct4, fun));
      });
    });
  });

  describe("refused options", () => {
    const list = Type.list([Type.integer(1)]);

    const inspectWith = (term, opts) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries(opts).map(([name, value]) => [Type.atom(name), value]),
        ),
      );

    it("raises FunctionClauseError if an option isn't a pair", () => {
      for (const option of [
        Type.atom("abc"),
        Type.tuple([Type.atom("limit"), Type.integer(1), Type.integer(2)]),
      ]) {
        assertBoxedError(
          () => Interpreter.inspect(list, Type.list([option])),
          "FunctionClauseError",
          "no function clause matching in anonymous fn/2 in Kernel.struct/2",
        );
      }
    });

    it("raises FunctionClauseError if the options are an improper list", () => {
      const opts = Type.improperList([
        Type.tuple([Type.atom("limit"), Type.integer(1)]),
        Type.atom("abc"),
      ]);

      assertBoxedError(
        () => Interpreter.inspect(list, opts),
        "FunctionClauseError",
        'no function clause matching in Enum."-reduce/3-lists^foldl/2-0-"/3',
      );
    });

    it("ignores unknown options", () => {
      const opts = Type.list([
        Type.tuple([Type.bitstring("limit"), Type.integer(0)]),
        Type.tuple([Type.atom("abc"), Type.integer(0)]),
      ]);

      assert.equal(Interpreter.inspect(list, opts), "[1]");
    });

    it("raises ArithmeticError if the limit isn't a number", () => {
      assertBoxedError(
        () => inspectWith(list, {limit: Type.atom("abc")}),
        "ArithmeticError",
        "bad argument in arithmetic expression: :abc - 1",
      );

      // An empty JS array is <= 0
      assertBoxedError(
        () => inspectWith(list, {limit: Type.tuple()}),
        "ArithmeticError",
        "bad argument in arithmetic expression: {} - 1",
      );
    });

    it("raises ArithmeticError if the limit isn't a number, bitstring", () => {
      for (const term of [
        Bitstring.fromBytes([255]),
        Bitstring.fromBytes([255, 254]),
        Type.bitstring([1, 1]),
      ]) {
        assertBoxedError(
          () => inspectWith(term, {limit: Type.tuple()}),
          "ArithmeticError",
          "bad argument in arithmetic expression: {} - 1",
        );
      }
    });

    it("doesn't read the limit when no container has items", () => {
      const opts = {limit: Type.atom("abc")};

      assert.equal(inspectWith(Type.integer(1), opts), "1");
      assert.equal(inspectWith(Type.list(), opts), "[]");
      assert.equal(inspectWith(Type.bitstring("abc"), opts), '"abc"');
    });

    it("raises CaseClauseError if the base is unknown and an integer or a byte is printed", () => {
      for (const base of [Type.atom("abc"), Type.integer(16)]) {
        for (const term of [
          Type.integer(1),
          list,
          Type.range(1, 2, 1),
          Bitstring.fromBytes([255]),
          Type.bitstring([1, 1]),
          Type.bitstring("abc"),
        ]) {
          assertBoxedError(
            () => inspectWith(term, {base}),
            "CaseClauseError",
            buildCaseClauseErrorMsg(base),
          );
        }
      }
    });

    it("raises the raw case_clause reason for an unknown base", () => {
      const base = Type.atom("abc");

      assertRaisedReason(
        () => inspectWith(Type.integer(1), {base}),
        Type.tuple([Type.atom("case_clause"), base]),
      );
    });

    it("doesn't read the base when no integer or byte is printed", () => {
      const base = Type.atom("abc");
      const limit = Type.integer(0);

      assert.equal(inspectWith(Type.atom("abc"), {base}), ":abc");
      assert.equal(inspectWith(Type.bitstring(""), {base}), "<<>>");
      assert.equal(inspectWith(list, {base, limit}), "[...]");

      assert.equal(
        inspectWith(Type.bitstring("abc"), {base, limit}),
        "<<...>>",
      );

      assert.equal(
        inspectWith(Type.bitstring([1, 1]), {base, limit}),
        "<<...>>",
      );

      // An empty binary doesn't read the limit either
      assert.equal(
        inspectWith(Type.bitstring(""), {base, limit: Type.atom("abc")}),
        "<<>>",
      );
    });

    it("raises for the base before the limit, bitstring", () => {
      assertBoxedError(
        () =>
          inspectWith(Bitstring.fromBytes([255, 254]), {
            base: Type.atom("abc"),
            limit: Type.atom("abc"),
          }),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises CaseClauseError if pretty isn't a boolean", () => {
      // The limit is checked later
      assertBoxedError(
        () => inspectWith(list, {limit: Type.atom("abc"), pretty: Type.nil()}),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.nil()),
      );
    });

    it("raises the raw case_clause reason if pretty isn't a boolean", () => {
      const pretty = Type.atom("abc");

      assertRaisedReason(
        () => inspectWith(Type.integer(1), {pretty}),
        Type.tuple([Type.atom("case_clause"), pretty]),
      );
    });

    it("raises FunctionClauseError if the width isn't :infinity or a non-negative integer", () => {
      // Inspect.Algebra.group/1 of the document of [1], in a group of its own
      const group = (doc) =>
        Type.tuple([Type.atom("doc_group"), doc, Type.atom("normal")]);

      const doc = group(
        group(
          Type.improperList([
            Type.improperList([
              Type.bitstring("["),
              Type.tuple([
                Type.atom("doc_nest"),
                Type.bitstring("1"),
                Type.integer(1),
                Type.atom("always"),
              ]),
            ]),
            Type.bitstring("]"),
          ]),
        ),
      );

      for (const width of [
        Type.atom("abc"),
        Type.integer(-1),
        Type.float(1.5),
      ]) {
        assertBoxedError(
          () => inspectWith(list, {pretty: Type.boolean(true), width}),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", [doc, width]),
        );
      }
    });

    it("raises for the limit before the width", () => {
      assertBoxedError(
        () =>
          inspectWith(list, {
            limit: Type.atom("abc"),
            pretty: Type.boolean(true),
            width: Type.atom("abc"),
          }),
        "ArithmeticError",
        "bad argument in arithmetic expression: :abc - 1",
      );
    });

    it("raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a binary is checked for being printable", () => {
      for (const limit of [
        Type.integer(-1),
        Type.atom("abc"),
        Type.float(1.0),
      ]) {
        for (const term of [Type.bitstring("abc"), Type.bitstring("")]) {
          for (const base of ["decimal", "hex"]) {
            assertBoxedError(
              () =>
                inspectWith(term, {
                  base: Type.atom(base),
                  printable_limit: limit,
                }),
              "FunctionClauseError",
              buildFunctionClauseErrorMsg("String.printable?/2", [term, limit]),
            );
          }
        }
      }
    });

    it("raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a binary is printed with :as_strings", () => {
      for (const limit of [
        Type.integer(-1),
        Type.atom("abc"),
        Type.float(1.0),
      ]) {
        for (const term of [Type.bitstring("abc"), Type.bitstring("")]) {
          assertBoxedError(
            () =>
              inspectWith(term, {
                binaries: Type.atom("as_strings"),
                printable_limit: limit,
              }),
            "FunctionClauseError",
            "no function clause matching in Code.Identifier.escape/4",
          );
        }
      }
    });

    it("doesn't read the printable limit when no binary is printed as a string", () => {
      const opts = {printable_limit: Type.atom("abc")};

      assert.equal(inspectWith(Type.integer(1), opts), "1");
      assert.equal(inspectWith(Type.bitstring([1, 1]), opts), "<<3::size(2)>>");

      assert.equal(
        inspectWith(Type.bitstring("abc"), {
          binaries: Type.atom("as_binaries"),
          ...opts,
        }),
        "<<97, 98, 99>>",
      );
    });

    it("raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a list is checked for being printable", () => {
      for (const limit of [
        Type.integer(-1),
        Type.atom("abc"),
        Type.float(1.0),
      ]) {
        for (const term of [Type.charlist("abc"), Type.list([Type.nil()])]) {
          assertBoxedError(
            () => inspectWith(term, {printable_limit: limit}),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg("List.ascii_printable?/2", [
              term,
              limit,
            ]),
          );
        }
      }
    });

    it("raises ArithmeticError if the printable limit isn't :infinity or a number and a list with :as_charlists starts with a code point", () => {
      const opts = {
        charlists: Type.atom("as_charlists"),
        printable_limit: Type.atom("abc"),
      };

      for (const term of [
        Type.charlist("abc"),
        Type.list([Type.integer(97), Type.atom("b")]),
      ]) {
        assertBoxedError(
          () => inspectWith(term, opts),
          "ArithmeticError",
          "bad argument in arithmetic expression: :abc - 1",
        );
      }

      assert.equal(
        inspectWith(Type.list([Type.atom("b"), Type.integer(97)]), opts),
        "[:b, 97]",
      );
    });

    it("doesn't read the printable limit when no list is checked for being a charlist", () => {
      const opts = {printable_limit: Type.atom("abc")};

      assert.equal(inspectWith(Type.list(), opts), "[]");

      assert.equal(
        inspectWith(Type.charlist("abc"), {
          charlists: Type.atom("as_lists"),
          ...opts,
        }),
        "[97, 98, 99]",
      );
    });

    it("raises FunctionClauseError if custom_options isn't a list and a map is printed", () => {
      const opts = {custom_options: Type.atom("abc")};

      assert.equal(inspectWith(list, opts), "[1]");
      assert.equal(inspectWith(Type.range(1, 2, 1), opts), "1..2");

      assertBoxedError(
        () => inspectWith(Type.map(), opts),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Keyword.get/3", [
          Type.atom("abc"),
          Type.atom("sort_maps"),
          Type.nil(),
        ]),
      );
    });

    it("raises CaseClauseError if the sort_maps custom option isn't a pair and a map is printed", () => {
      for (const option of [
        Type.tuple([Type.atom("sort_maps")]),
        Type.tuple([Type.atom("sort_maps"), Type.integer(1), Type.integer(2)]),
      ]) {
        const opts = {custom_options: Type.list([option])};

        assert.equal(inspectWith(list, opts), "[1]");

        assertBoxedError(
          () => inspectWith(Type.map(), opts),
          "CaseClauseError",
          buildCaseClauseErrorMsg(option),
        );
      }
    });

    it("raises the raw case_clause reason if the sort_maps custom option isn't a pair", () => {
      const option = Type.tuple([
        Type.atom("sort_maps"),
        Type.integer(1),
        Type.integer(2),
      ]);

      assertRaisedReason(
        () => inspectWith(Type.map(), {custom_options: Type.list([option])}),
        Type.tuple([Type.atom("case_clause"), option]),
      );
    });

    it("raises BadBooleanError if structs isn't a boolean and a struct is printed", () => {
      const range = Type.range(1, 2, 1);

      for (const structs of [Type.nil(), Type.integer(1), Type.atom("abc")]) {
        for (const term of [
          range,
          Type.list([range]),
          Type.struct("Abc", []),
          Type.map([[Type.atom("__struct__"), Type.nil()]]),
        ]) {
          assertBoxedError(
            () => inspectWith(term, {structs}),
            "BadBooleanError",
            `expected a boolean on left-side of "and", got:\n\n    ${Interpreter.inspect(structs)}\n`,
          );
        }
      }
    });

    it("doesn't read structs when no map has an atom in __struct__", () => {
      const term = Type.tuple([
        Type.map(),
        Type.map([[Type.atom("a"), Type.integer(1)]]),
        Type.map([[Type.atom("__struct__"), Type.integer(2)]]),
      ]);

      assert.equal(
        inspectWith(term, {structs: Type.nil()}),
        "{%{}, %{a: 1}, %{__struct__: 2}}",
      );
    });
  });

  // Client-only: on the server every value is a term.
  //
  // A query term, the plain object the query stages build, prints this way when the data layer
  // hasn't set Inspector.structFromQueryTerm, as in this file.
  describe("value with no boxed type", () => {
    it("plain object", () => {
      const term = {entity: "MyApp.Task", filter: [["done", "==", true]]};
      const result = Interpreter.inspect(term);

      assert.equal(
        result,
        '{"entity":"MyApp.Task","filter":[["done","==",true]]}',
      );
    });

    it("inside a boxed value", () => {
      const term = {entity: "MyApp.Task"};
      const result = Interpreter.inspect(Type.list([Type.integer(1), term]));

      assert.equal(result, '[1, {"entity":"MyApp.Task"}]');
    });

    it("null", () => {
      assert.equal(Interpreter.inspect(null), "null");
    });

    it("undefined", () => {
      assert.equal(Interpreter.inspect(undefined), "undefined");
    });

    it("object JSON can't encode", () => {
      const cyclic = {};
      cyclic.self = cyclic;

      assert.equal(Interpreter.inspect(cyclic), "[object Object]");
    });

    it("object holding a BigInt", () => {
      assert.equal(
        Interpreter.inspect({count: 9007199254740993n}),
        '{"count":"9007199254740993"}',
      );
    });
  });
});
