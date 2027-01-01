"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedStrictEqual,
  assertRaisedReason,
  boxedErrorMessage,
  buildArgumentErrorMsg,
  buildBadArityErrorMsg,
  buildBadFunctionErrorMsg,
  buildCantWaitErrorMsg,
  buildCantWaitHereErrorMsg,
  buildCaseClauseErrorMsg,
  buildFunctionClauseErrorMsg,
  buildMatchErrorMsg,
  buildUndefinedFunctionErrorMsg,
  clauseFunFixture,
  contextFixture,
  DEEP_NESTING,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineFunctionFixture,
  defineInspectFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  raiseWithFrames,
  resetNodeTable,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import {types} from "node:util";

import {defineModule1Fixture as defineInterpreterModule1Fixture} from "./support/fixtures/ex_js_consistency/interpreter/module_1.mjs";
import {defineModule1Fixture as defineMatchOperatorModule1Fixture} from "./support/fixtures/ex_js_consistency/match_operator/module_1.mjs";

import {UNICODE_LITERALS} from "./support/unicode_runs.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import ERTS from "../../assets/js/erts.mjs";
import Elixir_Exception from "../../assets/js/elixir/exception.mjs";
import Elixir_Inspect_Hologram_Query from "../../assets/js/elixir/inspect/hologram/query.mjs";
import Elixir_IO from "../../assets/js/elixir/io.mjs";
import Erlang from "../../assets/js/erlang/erlang.mjs";
import Erlang_Re from "../../assets/js/erlang/re.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../assets/js/errors/interpreter_error.mjs";
import Inspector from "../../assets/js/inspector.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import Model from "../../assets/js/model.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import ProcessExit from "../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// Printing a name that the compiler generated asks the tokenizer about it.
ERTS.unicodeLiterals = UNICODE_LITERALS;
defineInterpreterModule1Fixture();
defineMatchOperatorModule1Fixture();

// Numbers at and past both safe limits, equal integers and floats, and terms of other types.
function orderingTermsFixture() {
  return [
    Type.integer(-9007199254740992n),
    Type.integer(-9007199254740991),
    Type.integer(-5),
    Type.integer(0),
    Type.integer(1),
    Type.integer(5),
    Type.integer(9007199254740991),
    Type.integer(9007199254740992n),
    Type.integer(9007199254740993n),
    Type.float(-5.5),
    Type.float(-0.0),
    Type.float(0.0),
    Type.float(1.0),
    Type.float(9007199254740992.0),
    Type.atom("a"),
    Type.atom("b"),
    Type.tuple(),
    Type.tuple([Type.integer(1)]),
    Type.map(),
    Type.list(),
    Type.list([Type.integer(1)]),
    Type.bitstring("a"),
    Type.bitstring("b"),
  ];
}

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

// A compiled fun of arity 1 whose lambda returns its arg and env values in a tuple.
function compiledFunFixture(env = [Type.atom("a"), Type.atom("b")]) {
  return Type.compiledFunction(
    Type.atom("my_module"),
    "-my_fun/0-fun-0-",
    1,
    0,
    12345,
    env,
    (...args) => Type.tuple(args),
  );
}

// A compiled fun of arity 1 whose lambda returns :plain, its arg and env values in a tuple, and
// whose waiting copy returns :copy and the same values.
function compiledFunWithAsyncLambdaFixture() {
  return Type.compiledFunction(
    Type.atom("my_module"),
    "-my_fun/0-fun-0-",
    1,
    0,
    12345,
    [Type.atom("a")],
    (...args) => Type.tuple([Type.atom("plain"), ...args]),
    null,
    null,
    async (...args) => Type.tuple([Type.atom("copy"), ...args]),
  );
}

// A term whose every level holds the level below twice, so it has 2^300 paths to the leaf.
function doublingTermFixture(leaf) {
  let term = leaf;

  for (let i = 0; i < 300; ++i) {
    term = Type.tuple([term, term]);
  }

  return term;
}

// Nests maps of 33 keys as the given position ("key" or "value") of each other.
function nestedBigMapsFixture(position, depth, leaf) {
  let term = leaf;

  for (let i = 0; i < depth; ++i) {
    term = Type.map(
      Array.from({length: 33}, (_, j) => {
        const isHolder = j === 0;

        return [
          Type.tuple([
            Type.integer(j),
            isHolder && position === "key" ? term : Type.integer(0),
          ]),
          isHolder && position === "value" ? term : Type.integer(0),
        ];
      }),
    );
  }

  return term;
}

// The tests isEqual() and isStrictlyEqual() share for deeply nested terms.
function defineDeepEqualityTests(isEqual) {
  for (const shape of DEEP_TERM_SHAPES) {
    it(`${shape}, deeply nested terms`, () => {
      const term = deepTermFixture(shape);

      assert.isTrue(isEqual(term, deepTermFixture(shape)));

      assert.isFalse(
        isEqual(term, deepTermFixture(shape, {leaf: Type.integer(2)})),
      );
    });

    it(`${shape}, around the 100th level`, () => {
      for (const depth of [99, 100, 101, 102, 200, 201]) {
        const term = deepTermFixture(shape, {depth});

        assert.isTrue(isEqual(term, deepTermFixture(shape, {depth})));

        assert.isFalse(
          isEqual(term, deepTermFixture(shape, {depth, leaf: Type.integer(2)})),
        );
      }
    });
  }

  it("finds a difference on either side of a deeply nested term", () => {
    const build = (first, deep, last) =>
      Type.tuple([
        Type.tuple([Type.integer(first)]),
        deepTermFixture("tuple", {depth: 350, leaf: Type.integer(deep)}),
        Type.tuple([Type.integer(last)]),
      ]);

    assert.isTrue(isEqual(build(1, 1, 1), build(1, 1, 1)));
    assert.isFalse(isEqual(build(1, 1, 1), build(2, 1, 1)));
    assert.isFalse(isEqual(build(1, 1, 1), build(1, 2, 1)));
    assert.isFalse(isEqual(build(1, 1, 1), build(1, 1, 2)));
  });

  // Going through all the pairs would take 2^300 steps
  it("stops at the first difference of terms that hold the same nested term many times", () => {
    const build = doublingTermFixture;

    assert.isFalse(isEqual(build(Type.integer(1)), build(Type.integer(2))));

    // The difference comes after a deep equal pair and before the pairs of equal terms
    const buildTuple = (value) =>
      Type.tuple([
        deepTermFixture("tuple", {depth: 150}),
        Type.tuple([Type.integer(value)]),
        build(Type.integer(1)),
      ]);

    assert.isFalse(isEqual(buildTuple(1), buildTuple(2)));
  });

  it("maps of more than 32 keys holding deeply nested values", () => {
    const build = (leaf) =>
      nestedBigMapsFixture("value", 1_000, Type.integer(leaf));

    const term = build(1);

    assert.isTrue(isEqual(term, build(1)));
    assert.isFalse(isEqual(term, build(2)));
  });

  it("isn't affected by an earlier check that threw", () => {
    // The getter raises after the deep pair before it was put off
    const faultyTerm = {
      get type() {
        throw new Error("my_message");
      },
    };

    const build = (last) =>
      Type.tuple([
        deepTermFixture("tuple", {depth: 150, leaf: Type.integer(last)}),
        last === 1 ? faultyTerm : Type.atom("a"),
      ]);

    assert.throws(() => isEqual(build(1), build(2)), "my_message");

    assert.isTrue(
      isEqual(Type.tuple([Type.atom("a")]), Type.tuple([Type.atom("a")])),
    );
  });
}

// The tests compareTerms() and compareTermsExactly() share for deeply nested terms.
function defineDeepComparisonTests(compare) {
  const assertBefore = (term1, term2) => {
    assert.equal(compare(term1, term2), -1);
    assert.equal(compare(term2, term1), 1);
  };

  for (const shape of DEEP_TERM_SHAPES) {
    it(`${shape}, deeply nested terms`, () => {
      const term = deepTermFixture(shape);

      assert.equal(compare(term, deepTermFixture(shape)), 0);
      assertBefore(term, deepTermFixture(shape, {leaf: Type.integer(2)}));
    });

    it(`${shape}, around the 100th level`, () => {
      for (const depth of [99, 100, 101, 102, 200, 201]) {
        const term = deepTermFixture(shape, {depth});

        assert.equal(compare(term, deepTermFixture(shape, {depth})), 0);

        assertBefore(
          term,
          deepTermFixture(shape, {depth, leaf: Type.integer(2)}),
        );
      }
    });
  }

  it("decides by the first difference, however deep it is", () => {
    const nest = (value) =>
      deepTermFixture("tuple", {depth: 150, leaf: Type.integer(value)});

    assertBefore(
      Type.tuple([nest(1), Type.integer(2)]),
      Type.tuple([nest(2), Type.integer(1)]),
    );

    assertBefore(
      Type.tuple([Type.integer(1), nest(2)]),
      Type.tuple([Type.integer(2), nest(1)]),
    );

    assertBefore(
      Type.tuple([nest(1), Type.integer(1)]),
      Type.tuple([nest(1), Type.integer(2)]),
    );
  });

  it("compares map keys before map values, however deep the keys are", () => {
    const build = (size, deepKeyLeaf, value) =>
      Type.map(
        Array.from({length: size}, (_, i) => [
          Type.tuple([
            Type.integer(i),
            deepTermFixture("tuple", {
              depth: 150,
              leaf: Type.integer(i === 0 ? deepKeyLeaf : 0),
            }),
          ]),
          Type.integer(value),
        ]),
      );

    for (const size of [1, 3, 33]) {
      assertBefore(build(size, 1, 2), build(size, 2, 1));
      assertBefore(build(size, 1, 1), build(size, 1, 2));
    }
  });

  // Going through all the pairs would take 2^300 steps
  it("stops at the first difference of terms that hold the same nested term many times", () => {
    assertBefore(
      doublingTermFixture(Type.integer(1)),
      doublingTermFixture(Type.integer(2)),
    );
  });

  it("maps of more than 32 keys holding deeply nested values", () => {
    const build = (leaf) =>
      nestedBigMapsFixture("value", 1_000, Type.integer(leaf));

    const term = build(1);

    assert.equal(compare(term, build(1)), 0);
    assertBefore(term, build(2));
  });

  // Comparing a pair of keys twice at each level would take 2^120 steps
  it("maps of more than 32 keys nested as keys of each other", () => {
    const build = (leaf) =>
      nestedBigMapsFixture("key", 120, Type.integer(leaf));

    const term = build(1);

    assert.equal(compare(term, build(1)), 0);
    assertBefore(term, build(2));
  });

  it("maps with container keys around the levels where their order is put off", () => {
    for (const size of [3, 33]) {
      for (const depth of [49, 50, 51, 52, 98, 99, 100, 101]) {
        const build = (lastValue) =>
          deepTermFixture("tuple", {
            depth,
            leaf: Type.map(
              Array.from({length: size}, (_, i) => [
                Type.tuple([Type.integer(i)]),
                Type.integer(i === size - 1 ? lastValue : 0),
              ]),
            ),
          });

        assert.equal(compare(build(1), build(1)), 0);
        assertBefore(build(1), build(2));
      }
    }
  });

  it("isn't affected by an earlier comparison that threw", () => {
    const faultyTerm = {
      get type() {
        throw new Error("my_message");
      },
    };

    const deepTerm = (leaf) =>
      deepTermFixture("tuple", {depth: 150, leaf: Type.integer(leaf)});

    assert.throws(
      () =>
        compare(
          Type.tuple([deepTerm(1), faultyTerm]),
          Type.tuple([deepTerm(2), Type.atom("a")]),
        ),
      "my_message",
    );

    assert.equal(compare(deepTerm(1), deepTerm(1)), 0);
    assertBefore(deepTerm(1), deepTerm(2));
  });
}

// A compiled fun of arity 1 restored before its code was there.
function pendingFunFixture(
  module,
  {name = "-my_fun/0-fun-0-", newUniq = null} = {},
) {
  return Type.compiledFunction(
    Type.atom(module),
    name,
    1,
    0,
    12345,
    [Type.atom("a"), Type.atom("b")],
    Interpreter.PENDING_LAMBDA,
    newUniq,
  );
}

// Registers a lambda that returns its arg and env values in a tuple.
function defineLambdaFixture(
  module,
  index,
  oldUniq,
  {newUniq = null, totalArity = 3} = {},
) {
  Interpreter.defineCompiledLambda(
    module,
    `-my_fun/0-fun-${index}-`,
    totalArity,
    index,
    oldUniq,
    (...args) => Type.tuple(args),
    newUniq,
  );
}

// The calls of compiled funs whose lambda is pending, for each function that calls funs.
// tailCall says whether the call hides the caller's frame once the fun counts as called.
function testPendingLambda(call, {tailCall}) {
  describe("compiled fun with a pending lambda", () => {
    const args = [Type.integer(1)];

    const buildFrame = (functionName) => ({
      module: "my_module",
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: 1,
      file: null,
      line: null,
      errorInfo: null,
      hidden: false,
    });

    const boxedFrame = (functionName) =>
      Type.tuple([
        Type.atom("my_module"),
        Type.atom(functionName),
        Type.integer(1),
        Type.list(),
      ]);

    const raise = (fun, callArgs) => {
      try {
        call(fun, callArgs);
      } catch (error) {
        return error;
      }

      assert.fail("nothing was raised");
    };

    // The caller's frame is kept when the call fails before the fun counts as called.
    const keptFrames = [boxedFrame("my_fun"), boxedFrame("my_outer_fun")];

    const assertUndef = (fun) => {
      const error = raise(fun, args);
      const callerFrames = tailCall ? keptFrames.slice(1) : keptFrames;

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("undef"));

      assert.deepStrictEqual(
        Interpreter.boxStacktrace(error),
        Type.list([
          Type.tuple([fun, Type.list(args), Type.list()]),
          ...callerFrames,
        ]),
      );
    };

    beforeEach(() => {
      CallStack.reset();
      CallStack.push(buildFrame("my_outer_fun"));
      CallStack.push(buildFrame("my_fun"));
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("runs the lambda registered since, with the env", () => {
      const fun = pendingFunFixture("pending_lambda_test_registered");
      defineLambdaFixture("pending_lambda_test_registered", 0, 12345);

      assert.deepStrictEqual(
        call(fun, args),
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("raises badarity for the wrong number of args, whether the code is there or not", () => {
      defineLambdaFixture("pending_lambda_test_registered", 0, 12345);
      defineLambdaFixture("pending_lambda_test_other_version", 0, 54321);

      for (const module of [
        "pending_lambda_test_registered",
        "pending_lambda_test_other_version",
        "pending_lambda_test_no_module",
      ]) {
        const fun = pendingFunFixture(module);
        const error = raise(fun, []);

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.value,
          Type.tuple([Type.atom("badarity"), Type.tuple([fun, Type.list([])])]),
        );

        assert.deepStrictEqual(
          Interpreter.boxStacktrace(error),
          Type.list(keptFrames),
        );
      }
    });

    it("raises badfun when only another version of the module is there", () => {
      const fun = pendingFunFixture("pending_lambda_test_other_version");
      defineLambdaFixture("pending_lambda_test_other_version", 0, 54321);

      const error = raise(fun, args);

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        error.value,
        Type.tuple([Type.atom("badfun"), fun]),
      );

      assert.deepStrictEqual(
        Interpreter.boxStacktrace(error),
        Type.list(keptFrames),
      );
    });

    it("raises undef when the module isn't there", () => {
      assertUndef(pendingFunFixture("pending_lambda_test_no_module"));
    });

    it("raises undef when the module's version is there but not the lambda", () => {
      defineLambdaFixture("pending_lambda_test_other_lambda", 1, 12345);

      assertUndef(pendingFunFixture("pending_lambda_test_other_lambda"));
    });
  });
}

describe("Interpreter", () => {
  const message1 = Type.atom("message_1");
  const message2 = Type.atom("message_2");
  const message3 = Type.atom("message_3");

  describe("accessKeywordListElement()", () => {
    const keywordList = Type.keywordList([
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
      [Type.atom("c"), Type.integer(3)],
    ]);

    it("keyword list has the given key", () => {
      const result = Interpreter.accessKeywordListElement(
        keywordList,
        Type.atom("b"),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("keyword list doesn't have the given key, no default value provided", () => {
      const result = Interpreter.accessKeywordListElement(
        keywordList,
        Type.atom("d"),
      );

      assert.isNull(result);
    });

    it("keyword list doesn't have the given key, default value is provided", () => {
      const result = Interpreter.accessKeywordListElement(
        keywordList,
        Type.atom("d"),
        Type.atom("my_default_value"),
      );

      assert.deepStrictEqual(result, Type.atom("my_default_value"));
    });
  });

  describe("applyArgsError()", () => {
    const a = Type.atom("a");

    it("returns null for a list with as many items as the limit", () => {
      assert.isNull(Interpreter.applyArgsError(Type.list([a, a]), 2));
    });

    it("returns system_limit for a list with more items than the limit", () => {
      assert.strictEqual(
        Interpreter.applyArgsError(Type.list([a, a, a]), 2),
        "system_limit",
      );
    });

    it("doesn't count the tail of an improper list", () => {
      assert.strictEqual(
        Interpreter.applyArgsError(Type.improperList([a, a, a]), 2),
        "badarg",
      );

      assert.strictEqual(
        Interpreter.applyArgsError(Type.improperList([a, a, a, a]), 2),
        "system_limit",
      );
    });

    it("returns badarg for a term that isn't a list", () => {
      assert.strictEqual(Interpreter.applyArgsError(a, 2), "badarg");
    });
  });

  describe("applySync()", () => {
    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("returns what a function that doesn't wait returns", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, (x) =>
        Type.tuple([Type.atom("plain"), x]),
      );

      const result = Interpreter.applySync(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("plain"), Type.integer(1)]),
      );
    });

    it("raises for a function that waits, naming it", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, async (x) => x);

      assertBoxedError(
        () =>
          Interpreter.applySync(
            Type.atom("aaa_bbb"),
            Type.atom("my_fun"),
            Type.list([Type.integer(1)]),
          ),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          ":aaa_bbb.my_fun/1",
          "it was called from code that can't wait for it",
        ),
      );
    });

    it("raises ArgumentError for invalid args, as the apply/3 port does", () => {
      assertBoxedError(
        () =>
          Interpreter.applySync(
            Type.atom("aaa_bbb"),
            Type.atom("my_fun"),
            Type.integer(1),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });
  });

  describe("asyncApply()", () => {
    const buildFrame = (functionName, hidden = false) => ({
      module: "my_module",
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 7,
      errorInfo: null,
      hidden,
    });

    // The apply/3 port wrapped the way a bundle registers it.
    const applyPort = () =>
      Interpreter.defineErlangFunction(
        "erlang",
        "apply",
        3,
        Erlang["apply/3"],
        false,
      );

    const raiseWithFrames = async (fun) => {
      globalThis.Hologram.config.stacktraces = true;
      CallStack.push(buildFrame("my_fun", true));

      try {
        await fun();
      } catch (error) {
        return error;
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      assert.fail("nothing was raised");
    };

    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, (x) =>
        Type.tuple([Type.atom("plain"), x]),
      );
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
      CallStack.reset();
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("calls the function itself when it has no waiting copy", async () => {
      const result = await Interpreter.asyncApply(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("plain"), Type.integer(1)]),
      );
    });

    it("resolves to the awaited result of the function's waiting copy", async () => {
      Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun", 1, async (x) =>
        Type.tuple([Type.atom("copy"), x]),
      );

      const result = await Interpreter.asyncApply(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1)]),
      );
    });

    it("raises SystemLimitError for 1024 args", async () => {
      await assertBoxedErrorAsync(
        () =>
          Interpreter.asyncApply(
            Type.atom("aaa_bbb"),
            Type.atom("my_fun"),
            Type.list(Array(1024).fill(Type.integer(1))),
          ),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("calls the waiting copy of a function it's given through apply/3", async () => {
      applyPort();

      Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun", 1, async (x) =>
        Type.tuple([Type.atom("copy"), x]),
      );

      const result = await Interpreter.asyncApply(
        Type.atom("erlang"),
        Type.atom("apply"),
        Type.list([
          Type.atom("aaa_bbb"),
          Type.atom("my_fun"),
          Type.list([Type.integer(1)]),
        ]),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1)]),
      );
    });

    it("shows no frame of its own while the function runs", async () => {
      let framesDuringCall;

      Interpreter.defineErlangFunctionCopy(
        "aaa_bbb",
        "my_fun",
        1,
        async (x) => {
          framesDuringCall = CallStack.snapshot();
          return x;
        },
      );

      const callerFrame = buildFrame("my_fun");
      CallStack.push(callerFrame);
      globalThis.Hologram.config.stacktraces = true;

      await Interpreter.asyncApply(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
      );

      assert.deepStrictEqual(
        framesDuringCall.map((frame) => frame.function),
        ["my_fun", "my_fun"],
      );

      assert.equal(framesDuringCall[1], callerFrame);
    });

    it("raises ArgumentError for invalid args, with the apply/3 port's stack trace", async () => {
      const args = [Type.integer(1), Type.atom("my_fun"), Type.list()];

      const error = await raiseWithFrames(() =>
        Interpreter.asyncApply(...args),
      );
      const portError = await raiseWithFrames(() => applyPort()(...args));

      assert.deepStrictEqual(error.stacktrace, portError.stacktrace);

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => frame.function),
        ["apply", "my_fun"],
      );

      assert.equal(
        boxedErrorMessage(error),
        "(ArgumentError) you attempted to apply a function named :my_fun on 1. If you are using Kernel.apply/3, make sure the module is an atom. If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module",
      );
    });

    it("keeps the caller a tail call hid when it calls error/1, as the apply/3 port does", async () => {
      const args = [
        Type.atom("erlang"),
        Type.atom("error"),
        Type.list([Type.atom("my_reason")]),
      ];

      const error = await raiseWithFrames(() =>
        Interpreter.asyncApply(...args),
      );
      const portError = await raiseWithFrames(() => applyPort()(...args));

      assert.deepStrictEqual(error.stacktrace, portError.stacktrace);
      assert.equal(error.stacktrace.at(-1).function, "my_fun");
    });
  });

  describe("asyncCallAnonymousFunction()", () => {
    const context = contextFixture({module: Type.alias("Aaa.Bbb")});

    const clausesReturning = (tag) => [
      {
        params: (_context) => [Type.variablePattern("x")],
        guards: [],
        body: (context) => Type.tuple([Type.atom(tag), context.vars.x]),
      },
    ];

    beforeEach(() => {
      // def my_fun(x), do: {:plain, x}
      defineFunctionFixture(
        "Aaa.Bbb",
        "my_fun",
        1,
        "public",
        clausesReturning("plain"),
      );

      // def my_fun(x), do: {:copy, x}, the waiting copy
      Interpreter.defineErlangFunctionCopy(
        "Elixir.Aaa.Bbb",
        "my_fun",
        1,
        async (x) => Type.tuple([Type.atom("copy"), x]),
      );

      // defp my_private(x), do: {:plain, x}
      defineFunctionFixture(
        "Aaa.Bbb",
        "my_private",
        1,
        "private",
        clausesReturning("plain"),
      );

      // defp my_private(x), do: {:copy, x}, the waiting copy
      Interpreter.defineErlangFunctionCopy(
        "Elixir.Aaa.Bbb",
        "my_private",
        1,
        async (x) => Type.tuple([Type.atom("copy"), x]),
      );
    });

    afterEach(() => {
      delete globalThis.Elixir_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("calls the waiting copy of an Elixir function a capture names", async () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        1,
      );

      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1)]),
      );
    });

    it("calls the waiting copy of a private function a capture in its module names", async () => {
      // &my_private/1, built in Aaa.Bbb
      const fun = Type.functionCapture("Aaa.Bbb", "my_private", 1, context);

      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1)]),
      );
    });

    it("calls the async version of an Erlang function a capture names", async () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, () =>
        Type.atom("sync"),
      );

      Interpreter.defineAsyncErlangFunction("aaa_bbb", "my_fun", 1, async () =>
        Type.atom("async"),
      );

      const fun = Interpreter.buildFunctionCapture(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        1,
      );

      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(result, Type.atom("async"));
    });

    // Like &Hologram.DB.sql/1
    it("raises UndefinedFunctionError for a capture of a function the client doesn't have", () => {
      const missingFunction = Interpreter.buildFunctionCapture(
        Type.alias("Aaa.Bbb"),
        Type.atom("missing"),
        1,
      );

      const missingModule = Interpreter.buildFunctionCapture(
        Type.alias("Xxx"),
        Type.atom("my_fun"),
        1,
      );

      const args = [Type.integer(1)];

      assertBoxedError(
        () => Interpreter.asyncCallAnonymousFunction(missingFunction, args),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Aaa.Bbb"), "missing", 1),
      );

      assertBoxedError(
        () => Interpreter.asyncCallAnonymousFunction(missingModule, args),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Xxx"), "my_fun", 1, false),
      );
    });

    it("raises BadFunctionError for a term that isn't a fun", () => {
      const term = Type.integer(1);

      assertBoxedError(
        () => Interpreter.asyncCallAnonymousFunction(term, [Type.integer(1)]),
        "BadFunctionError",
        buildBadFunctionErrorMsg(term),
      );
    });

    it("calls a compiled fun's lambda with the args followed by the env", () => {
      const fun = compiledFunFixture();

      const result = Interpreter.asyncCallAnonymousFunction(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("calls a compiled fun's waiting lambda with the args followed by the env", async () => {
      const fun = compiledFunWithAsyncLambdaFixture();

      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1), Type.atom("a")]),
      );
    });

    it("raises BadArityError when a compiled fun gets the wrong number of args", () => {
      const fun = compiledFunFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.asyncCallAnonymousFunction(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("raises BadArityError when a capture gets the wrong number of args", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        1,
      );

      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.asyncCallAnonymousFunction(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    describe("frame tracking", () => {
      beforeEach(() => {
        CallStack.reset();
        globalThis.Hologram.config = {stacktraces: true};
      });

      afterEach(() => {
        globalThis.Hologram.config = {stacktraces: false};
      });

      it("pushes no frame of its own for a capture", async () => {
        let framesDuringCall;

        Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun",
          1,
          async (_x) => {
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        const fun = Interpreter.buildFunctionCapture(
          Type.alias("Aaa.Bbb"),
          Type.atom("my_fun"),
          1,
        );

        await Interpreter.asyncCallAnonymousFunction(fun, [Type.integer(1)]);

        assert.deepStrictEqual(
          framesDuringCall.map((frame) => frame.function),
          ["my_fun"],
        );

        assert.deepStrictEqual(CallStack.snapshot(), []);
      });
    });
  });

  describe("asyncCallFunLast()", () => {
    const buildFrame = (functionName) => ({
      module: "my_module",
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 7,
      errorInfo: null,
      hidden: false,
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("resolves to the result of the fun's waiting lambda", async () => {
      const result = await Interpreter.asyncCallFunLast(
        compiledFunWithAsyncLambdaFixture(),
        [Type.integer(1)],
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1), Type.atom("a")]),
      );
    });

    it("calls the lambda of a fun with no waiting lambda", async () => {
      const result = await Interpreter.asyncCallFunLast(compiledFunFixture(), [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("hides the caller's frame while the fun runs", async () => {
      let framesDuringCall;

      const fun = Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        (x) => x,
        null,
        null,
        async (x) => {
          framesDuringCall = CallStack.snapshot();
          return x;
        },
      );

      const outerFrame = buildFrame("my_outer_fun");
      CallStack.push(outerFrame);
      CallStack.push(buildFrame("my_fun"));

      await Interpreter.asyncCallFunLast(fun, [Type.integer(1)]);

      assert.deepStrictEqual(framesDuringCall, [outerFrame]);
    });

    it("raises BadFunctionError for a term that isn't a fun", () => {
      const term = Type.integer(1);

      assertBoxedError(
        () => Interpreter.asyncCallFunLast(term, [Type.integer(1)]),
        "BadFunctionError",
        buildBadFunctionErrorMsg(term),
      );
    });

    it("raises BadArityError when the fun gets the wrong number of args", () => {
      const fun = compiledFunWithAsyncLambdaFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.asyncCallFunLast(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("calls a capture of a named function, hiding the caller's frame", async () => {
      globalThis.Hologram.config = {stacktraces: true};

      try {
        let framesDuringCall;

        Interpreter.defineErlangFunction(
          "aaa_bbb",
          "my_captured_fun",
          1,
          (_x) => Type.atom("plain"),
        );

        Interpreter.defineErlangFunctionCopy(
          "aaa_bbb",
          "my_captured_fun",
          1,
          async (x) => {
            framesDuringCall = CallStack.snapshot();
            return x;
          },
        );

        const fun = Interpreter.buildFunctionCapture(
          Type.atom("aaa_bbb"),
          Type.atom("my_captured_fun"),
          1,
        );

        CallStack.push(buildFrame("my_outer_fun"));
        CallStack.push(buildFrame("my_fun"));

        const result = await Interpreter.asyncCallFunLast(fun, [
          Type.integer(1),
        ]);

        assert.deepStrictEqual(result, Type.integer(1));

        assert.deepStrictEqual(
          framesDuringCall.map((frame) => frame.function),
          ["my_captured_fun", "my_outer_fun"],
        );
      } finally {
        globalThis.Hologram.config = {stacktraces: false};
        delete globalThis.Erlang_Aaa_Bbb;
      }
    });

    it("raises UndefinedFunctionError for a capture of a missing function", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Xxx"),
        Type.atom("my_fun"),
        1,
      );

      assertBoxedError(
        () => Interpreter.asyncCallFunLast(fun, [Type.integer(1)]),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Xxx"), "my_fun", 1, false),
      );
    });

    it("raises BadArityError when a capture gets the wrong number of args", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("abs"),
        1,
      );

      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.asyncCallFunLast(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    testPendingLambda(Interpreter.asyncCallFunLast, {tailCall: true});
  });

  describe("asyncCallNamedFunction()", () => {
    beforeEach(() => {
      // def my_fun(x), do: {:plain, x}
      defineFunctionFixture("Aaa.Bbb", "my_fun", 1, "public", [
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [],
          body: (context) => Type.tuple([Type.atom("plain"), context.vars.x]),
        },
      ]);

      // defp my_private(x), do: x
      defineFunctionFixture("Aaa.Bbb", "my_private", 1, "private", [
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [],
          body: (context) => context.vars.x,
        },
      ]);
    });

    afterEach(() => {
      delete globalThis.Elixir_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("calls the function itself when it has no waiting copy", async () => {
      const result = await Interpreter.asyncCallNamedFunction(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
        contextFixture(),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("plain"), Type.integer(1)]),
      );
    });

    it("calls the waiting copy", async () => {
      // def my_fun(x), do: {:copy, x}
      Interpreter.defineErlangFunctionCopy(
        "Elixir.Aaa.Bbb",
        "my_fun",
        1,
        async (x) => Type.tuple([Type.atom("copy"), x]),
      );

      const result = await Interpreter.asyncCallNamedFunction(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
        contextFixture(),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("copy"), Type.integer(1)]),
      );
    });

    it("calls the async version of an Erlang function that has one", async () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, () =>
        Type.atom("sync"),
      );

      Interpreter.defineAsyncErlangFunction("aaa_bbb", "my_fun", 1, async () =>
        Type.atom("async"),
      );

      const result = await Interpreter.asyncCallNamedFunction(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
        contextFixture(),
      );

      assert.deepStrictEqual(result, Type.atom("async"));
    });

    it("calls an Erlang function that has no async version", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, () =>
        Type.atom("sync"),
      );

      const result = Interpreter.asyncCallNamedFunction(
        Type.atom("aaa_bbb"),
        Type.atom("my_fun"),
        Type.list([Type.integer(1)]),
        contextFixture(),
      );

      assert.deepStrictEqual(result, Type.atom("sync"));
    });

    it("calls a manually ported function, which has no waiting version", () => {
      Interpreter.defineManuallyPortedFunction(
        "Aaa.Bbb",
        "my_ported/1",
        "public",
        () => Type.atom("ported"),
      );

      const result = Interpreter.asyncCallNamedFunction(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_ported"),
        Type.list([Type.integer(1)]),
        contextFixture(),
      );

      assert.deepStrictEqual(result, Type.atom("ported"));
    });

    it("calls a private function from its own module", async () => {
      const result = await Interpreter.asyncCallNamedFunction(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_private"),
        Type.list([Type.integer(1)]),
        contextFixture({module: Type.alias("Aaa.Bbb")}),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("raises UndefinedFunctionError for a private function of another module", () => {
      assertBoxedError(
        () =>
          Interpreter.asyncCallNamedFunction(
            Type.alias("Aaa.Bbb"),
            Type.atom("my_private"),
            Type.list([Type.integer(1)]),
            contextFixture({module: Type.alias("Ccc")}),
          ),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Aaa.Bbb"), "my_private", 1),
      );
    });

    it("raises UndefinedFunctionError for an undefined function", () => {
      assertBoxedError(
        () =>
          Interpreter.asyncCallNamedFunction(
            Type.alias("Aaa.Bbb"),
            Type.atom("my_fun"),
            Type.list([Type.integer(1), Type.integer(2)]),
            contextFixture(),
          ),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Aaa.Bbb"), "my_fun", 2),
      );
    });

    it("raises UndefinedFunctionError for a module that isn't available", () => {
      assertBoxedError(
        () =>
          Interpreter.asyncCallNamedFunction(
            Type.alias("Xxx"),
            Type.atom("my_fun"),
            Type.list([Type.integer(1)]),
            contextFixture(),
          ),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Xxx"), "my_fun", 1, false),
      );
    });
  });

  describe("blameError()", () => {
    it("normalizes a bare reason", () => {
      const result = Interpreter.blameError(Type.atom("badarg"));

      assert.deepStrictEqual(
        result,
        Type.errorStruct("ArgumentError", "argument error"),
      );
    });

    it("applies the exception module's blame/2 callback", () => {
      globalThis.Elixir_MyBlamedType = {
        "blame/2": (_struct, stacktrace) =>
          Type.tuple([
            Type.errorStruct("MyBlamedType", "my blamed message"),
            stacktrace,
          ]),
      };

      const struct = Type.errorStruct("MyBlamedType", "my message");
      const result = Interpreter.blameError(struct);

      delete globalThis.Elixir_MyBlamedType;

      assert.deepStrictEqual(
        result,
        Type.errorStruct("MyBlamedType", "my blamed message"),
      );
    });

    it("returns the struct unchanged when the exception module has no blame/2 callback", () => {
      const struct = Type.errorStruct("MyType", "my message");
      const result = Interpreter.blameError(struct);

      assert.deepStrictEqual(result, struct);
    });
  });

  describe("buildContext()", () => {
    it("module undefined, vars undefined", () => {
      const result = Interpreter.buildContext();
      const expected = {module: null, vars: {}};

      assert.deepStrictEqual(result, expected);
    });

    it("module defined, string", () => {
      const result = Interpreter.buildContext({module: "MyModule"});

      const expected = {
        module: Type.atom("Elixir.MyModule"),
        vars: {},
      };

      assert.deepStrictEqual(result, expected);
    });

    it("module defined, boxed alias", () => {
      const result = Interpreter.buildContext({module: Type.alias("MyModule")});

      const expected = {
        module: Type.atom("Elixir.MyModule"),
        vars: {},
      };

      assert.deepStrictEqual(result, expected);
    });

    it("module defined, null", () => {
      const result = Interpreter.buildContext({module: null});
      const expected = {module: null, vars: {}};

      assert.deepStrictEqual(result, expected);
    });

    it("vars defined", () => {
      const result = Interpreter.buildContext({
        vars: {a: Type.integer(1), b: Type.integer(2)},
      });

      const expected = {
        module: null,
        vars: {a: Type.integer(1), b: Type.integer(2)},
      };

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("buildFunctionCapture()", () => {
    it("captures an Elixir module function", () => {
      const result = Interpreter.buildFunctionCapture(
        Type.alias("Kernel"),
        Type.atom("inspect"),
        1,
      );

      assert.equal(result.capturedModule, "Kernel");
      assert.equal(result.capturedFunction, "inspect");
      assert.equal(result.arity, 1);
      assert.deepStrictEqual(result.context, Interpreter.buildContext());

      const callResult = Interpreter.callAnonymousFunction(result, [
        Type.integer(123),
      ]);

      assert.deepStrictEqual(callResult, Type.bitstring("123"));
    });

    it("captures an Erlang module function", () => {
      const result = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("+"),
        2,
      );

      assert.equal(result.capturedModule, ":erlang");
      assert.equal(result.capturedFunction, "+");
      assert.equal(result.arity, 2);

      const callResult = Interpreter.callAnonymousFunction(result, [
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(callResult, Type.integer(5));
    });

    it("keeps the full name of an Elixir module whose name starts with a colon", () => {
      const result = Interpreter.buildFunctionCapture(
        Type.atom("Elixir.:foo"),
        Type.atom("bar"),
        0,
      );

      assert.equal(result.capturedModule, ":Elixir.:foo");
    });

    it("raises UndefinedFunctionError when the captured function is not exported", () => {
      const result = Interpreter.buildFunctionCapture(
        Type.alias("Kernel"),
        Type.atom("not_a_function"),
        1,
      );

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(result, [Type.integer(1)]),
        "UndefinedFunctionError",
        "function Kernel.not_a_function/1 is undefined or private",
      );
    });
  });

  describe("asyncCallAnonymousFunction() pending lambda", () => {
    testPendingLambda(Interpreter.asyncCallAnonymousFunction, {
      tailCall: false,
    });
  });

  describe("callAnonymousFunction()", () => {
    it("calls a compiled fun's lambda with the args followed by the env", () => {
      const fun = compiledFunFixture();

      const result = Interpreter.callAnonymousFunction(fun, [Type.integer(1)]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("calls a compiled fun's lambda without env", () => {
      const fun = compiledFunFixture([]);

      const result = Interpreter.callAnonymousFunction(fun, [Type.integer(1)]);

      assert.deepStrictEqual(result, Type.tuple([Type.integer(1)]));
    });

    it("calls a compiled fun's lambda, not its waiting lambda", () => {
      const fun = compiledFunWithAsyncLambdaFixture();

      const result = Interpreter.callAnonymousFunction(fun, [Type.integer(1)]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("plain"), Type.integer(1), Type.atom("a")]),
      );
    });

    it("raises BadFunctionError for a term that isn't a fun", () => {
      const term = Type.integer(1);

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(term, [Type.integer(1)]),
        "BadFunctionError",
        buildBadFunctionErrorMsg(term),
      );
    });

    it("raises BadArityError when a compiled fun gets the wrong number of args", () => {
      const fun = compiledFunFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    testPendingLambda(Interpreter.callAnonymousFunction, {tailCall: false});

    it("raises UndefinedFunctionError naming the fun when a compiled fun has no code", () => {
      const fun = pendingFunFixture("pending_lambda_test_no_module");

      let error;

      try {
        Interpreter.callAnonymousFunction(fun, [Type.integer(1)]);
      } catch (caught) {
        error = caught;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.type, "UndefinedFunctionError");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(error.text, "undefined function");

      for (const key of ["module", "function", "arity", "reason"]) {
        assert.deepStrictEqual(
          Type.mapGet(error.struct, Type.atom(key)),
          Type.nil(),
        );
      }

      assert.include(error.message, `${Interpreter.inspect(fun)}(1)`);
    });
  });

  describe("callAnonymousFunction() frame tracking", () => {
    beforeEach(() => {
      CallStack.reset();
      globalThis.Hologram.config = {stacktraces: true};
    });

    afterEach(() => {
      globalThis.Hologram.config = {stacktraces: false};
    });

    it("doesn't push a frame for a capture of a named function", () => {
      let framesDuringCall;

      defineFunctionFixture("Ccc.Ddd", "my_fun", 1, "public", [
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [],
          body: (_context) => {
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
        },
      ]);

      const capture = Interpreter.buildFunctionCapture(
        Type.alias("Ccc.Ddd"),
        Type.atom("my_fun"),
        1,
      );

      try {
        Interpreter.callAnonymousFunction(capture, [Type.integer(1)]);
      } finally {
        delete globalThis.Elixir_Ccc_Ddd;
      }

      // The one frame is the function's own.
      assert.deepStrictEqual(
        framesDuringCall.map((frame) => [frame.module, frame.function]),
        [["Ccc.Ddd", "my_fun"]],
      );

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("callAnonymousFunctionSync()", () => {
    const context = contextFixture({module: Type.alias("Aaa.Bbb")});

    const clauses = (body) => [
      {
        params: (_context) => [Type.variablePattern("x")],
        guards: [],
        body,
      },
    ];

    const waitingClauses = clauses(async (context) => context.vars.x);

    it("returns what a callback that doesn't wait returns", () => {
      const fun = clauseFunFixture(
        1,
        clauses((context) => context.vars.x),
        context,
      );

      const result = Interpreter.callAnonymousFunctionSync(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("names the caller when code in the callback can't wait", () => {
      const fun = clauseFunFixture(
        1,
        clauses(() => Interpreter.raiseCantWaitHereError("wait")),
        context,
      );

      assertBoxedError(
        () =>
          Interpreter.callAnonymousFunctionSync(
            fun,
            [Type.integer(1)],
            "Aaa.my_fun/1",
          ),
        "Hologram.MisuseError",
        buildCantWaitHereErrorMsg("wait", "a callback passed to Aaa.my_fun/1"),
      );
    });

    it("raises for a compiled fun that waits, naming where it was defined", () => {
      const fun = Type.compiledFunction(
        Type.alias("Aaa.Bbb"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        async (x) => x,
      );

      assertBoxedError(
        () => Interpreter.callAnonymousFunctionSync(fun, [Type.integer(1)]),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in Aaa.Bbb.my_fun/0",
          "it was called from code that can't wait for it",
        ),
      );
    });

    it("raises for a capture of a function that waits", () => {
      defineFunctionFixture("Aaa.Bbb", "my_fun", 1, "public", waitingClauses);

      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        1,
      );

      try {
        assertBoxedError(
          () => Interpreter.callAnonymousFunctionSync(fun, [Type.integer(1)]),
          "Hologram.MisuseError",
          buildCantWaitErrorMsg(
            "the function &Aaa.Bbb.my_fun/1",
            "it was called from code that can't wait for it",
          ),
        );
      } finally {
        delete globalThis.Elixir_Aaa_Bbb;
      }
    });

    it("quotes the names of a capture that need it", () => {
      Interpreter.defineErlangFunction("a-b", "my fun", 1, async (x) => x);

      // &:"a-b"."my fun"/1
      const fun = Interpreter.buildFunctionCapture(
        Type.atom("a-b"),
        Type.atom("my fun"),
        1,
      );

      try {
        assertBoxedError(
          () => Interpreter.callAnonymousFunctionSync(fun, [Type.integer(1)]),
          "Hologram.MisuseError",
          buildCantWaitErrorMsg(
            'the function &:"a-b"."my fun"/1',
            "it was called from code that can't wait for it",
          ),
        );
      } finally {
        delete globalThis[Interpreter.moduleJsName("a-b")];
      }
    });

    it("names the caller when given", () => {
      const fun = clauseFunFixture(1, waitingClauses, context);

      assertBoxedError(
        () =>
          Interpreter.callAnonymousFunctionSync(
            fun,
            [Type.integer(1)],
            "IO.warn_once/3",
          ),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in Aaa.Bbb",
          "it was called from IO.warn_once/3, which can't wait for it",
        ),
      );
    });

    describe("plain function reached from waiting code by a call the compiler can't follow", () => {
      beforeEach(() => {
        // def run(fun), do: fun.(1), with no waiting copy, so its waiting key is the plain
        // function itself
        defineFunctionFixture("Aaa.Bbb", "run", 1, "public", [
          {
            params: (_context) => [Type.variablePattern("fun")],
            guards: [],
            body: (context) =>
              Interpreter.callAnonymousFunctionSync(context.vars.fun, [
                Type.integer(1),
              ]),
          },
        ]);
      });

      afterEach(() => {
        delete globalThis.Elixir_Aaa_Bbb;
      });

      const callback = () => clauseFunFixture(1, waitingClauses, context);

      const expectedMessage = buildCantWaitErrorMsg(
        "the anonymous function in Aaa.Bbb",
        "it was called from code that can't wait for it",
      );

      it("raises when reached through apply/3", () => {
        assertBoxedError(
          () =>
            Interpreter.asyncCallNamedFunction(
              Type.alias("Aaa.Bbb"),
              Type.atom("run"),
              Type.list([callback()]),
              context,
            ),
          "Hologram.MisuseError",
          expectedMessage,
        );
      });

      it("raises when reached through a capture passed around", () => {
        const capture = Interpreter.buildFunctionCapture(
          Type.alias("Aaa.Bbb"),
          Type.atom("run"),
          1,
        );

        assertBoxedError(
          () => Interpreter.asyncCallAnonymousFunction(capture, [callback()]),
          "Hologram.MisuseError",
          expectedMessage,
        );
      });
    });

    it("leaves no unhandled rejection when the callback's promise rejects", async () => {
      const unhandledRejections = [];
      const onUnhandledRejection = (reason) => unhandledRejections.push(reason);

      process.on("unhandledRejection", onUnhandledRejection);

      try {
        const fun = clauseFunFixture(
          1,
          clauses(async (_context) => {
            await waitForEventLoop();
            Interpreter.raiseArgumentError("rejected later");
          }),
          context,
        );

        assert.throws(
          () => Interpreter.callAnonymousFunctionSync(fun, [Type.integer(1)]),
          HologramBoxedError,
        );

        await waitForEventLoop();
        await waitForEventLoop();
      } finally {
        process.off("unhandledRejection", onUnhandledRejection);
      }

      assert.deepStrictEqual(unhandledRejections, []);
    });

    it("calls a compiled fun's lambda with the args followed by the env", () => {
      const fun = compiledFunFixture();

      const result = Interpreter.callAnonymousFunctionSync(fun, [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });
  });

  describe("callFun()", () => {
    it("calls a compiled fun", () => {
      const fun = compiledFunFixture();

      const result = Interpreter.callFun(fun, [Type.integer(1)]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("calls a capture", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("+"),
        2,
      );

      const result = Interpreter.callFun(fun, [
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, Type.integer(5));
    });

    it("raises BadFunctionError for a term that isn't a fun", () => {
      const term = Type.atom("foo");

      assertBoxedError(
        () => Interpreter.callFun(term, [Type.integer(1)]),
        "BadFunctionError",
        buildBadFunctionErrorMsg(term),
      );
    });

    it("raises BadArityError when a compiled fun gets the wrong number of args", () => {
      const fun = compiledFunFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.callFun(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("raises BadArityError when a capture gets the wrong number of args", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("+"),
        2,
      );

      const args = [Type.integer(1)];

      assertBoxedError(
        () => Interpreter.callFun(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("raises UndefinedFunctionError for a capture of a missing function", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Xxx"),
        Type.atom("my_fun"),
        1,
      );

      assertBoxedError(
        () => Interpreter.callFun(fun, [Type.integer(1)]),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Xxx"), "my_fun", 1, false),
      );
    });

    it("raises for a compiled fun whose lambda waits", () => {
      const fun = Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        async (x) => x,
      );

      assertBoxedError(
        () => Interpreter.callFun(fun, [Type.integer(1)]),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in :my_module.my_fun/0",
          "it was called from code that can't wait for it",
        ),
      );
    });
  });

  describe("callFunLast()", () => {
    const buildFrame = (functionName) => ({
      module: "my_module",
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 7,
      errorInfo: null,
      hidden: false,
    });

    const raise = (fun, args) => {
      try {
        Interpreter.callFunLast(fun, args);
      } catch (error) {
        return error;
      }

      assert.fail("nothing was raised");
    };

    afterEach(() => {
      CallStack.reset();
    });

    it("calls the fun", () => {
      const result = Interpreter.callFunLast(compiledFunFixture(), [
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.atom("a"), Type.atom("b")]),
      );
    });

    it("hides the caller's frame while the fun runs", () => {
      let framesDuringCall;

      const fun = Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        (x) => {
          framesDuringCall = CallStack.snapshot();
          return x;
        },
      );

      const outerFrame = buildFrame("my_outer_fun");
      CallStack.push(outerFrame);
      CallStack.push(buildFrame("my_fun"));

      Interpreter.callFunLast(fun, [Type.integer(1)]);

      assert.deepStrictEqual(framesDuringCall, [outerFrame]);
    });

    // Stacktraces are off by default in JS tests, so no frame is on the stack.
    it("raises BadFunctionError for a term that isn't a fun", () => {
      const term = Type.integer(1);

      assertBoxedError(
        () => Interpreter.callFunLast(term, [Type.integer(1)]),
        "BadFunctionError",
        buildBadFunctionErrorMsg(term),
      );
    });

    it("raises BadArityError when the fun gets the wrong number of args", () => {
      const fun = compiledFunFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.callFunLast(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    // The BEAM's interpreter keeps the frame the caller returns to as well, and Hologram
    // follows it.
    it("keeps the caller's frame and the one it returns to when the call fails", () => {
      CallStack.push(buildFrame("my_outermost_fun"));
      CallStack.push(buildFrame("my_outer_fun"));
      CallStack.push(buildFrame("my_fun"));

      for (const [fun, args] of [
        [Type.atom("foo"), [Type.integer(1)]],
        [compiledFunFixture(), []],
      ]) {
        const error = raise(fun, args);

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["my_fun", "my_outer_fun", "my_outermost_fun"],
        );

        assert.isFalse(CallStack.peek().hidden);
      }
    });

    it("calls a capture of a named function, hiding the caller's frame", () => {
      globalThis.Hologram.config = {stacktraces: true};

      try {
        let framesDuringCall;

        Interpreter.defineErlangFunction(
          "aaa_bbb",
          "my_captured_fun",
          1,
          (x) => {
            framesDuringCall = CallStack.snapshot();
            return x;
          },
        );

        const fun = Interpreter.buildFunctionCapture(
          Type.atom("aaa_bbb"),
          Type.atom("my_captured_fun"),
          1,
        );

        CallStack.push(buildFrame("my_outer_fun"));
        CallStack.push(buildFrame("my_fun"));

        const result = Interpreter.callFunLast(fun, [Type.integer(1)]);

        assert.deepStrictEqual(result, Type.integer(1));

        assert.deepStrictEqual(
          framesDuringCall.map((frame) => frame.function),
          ["my_captured_fun", "my_outer_fun"],
        );
      } finally {
        globalThis.Hologram.config = {stacktraces: false};
        delete globalThis.Erlang_Aaa_Bbb;
      }
    });

    it("raises UndefinedFunctionError for a capture of a missing function", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.alias("Xxx"),
        Type.atom("my_fun"),
        1,
      );

      assertBoxedError(
        () => Interpreter.callFunLast(fun, [Type.integer(1)]),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.alias("Xxx"), "my_fun", 1, false),
      );
    });

    it("raises for a capture of a function that waits", () => {
      Interpreter.defineErlangFunction(
        "aaa_bbb",
        "my_captured_fun",
        1,
        async (x) => x,
      );

      const fun = Interpreter.buildFunctionCapture(
        Type.atom("aaa_bbb"),
        Type.atom("my_captured_fun"),
        1,
      );

      try {
        assertBoxedError(
          () => Interpreter.callFunLast(fun, [Type.integer(1)]),
          "Hologram.MisuseError",
          buildCantWaitErrorMsg(
            "the function &:aaa_bbb.my_captured_fun/1",
            "it was called from code that can't wait for it",
          ),
        );
      } finally {
        delete globalThis.Erlang_Aaa_Bbb;
      }
    });

    it("raises BadArityError when a capture gets the wrong number of args", () => {
      const fun = Interpreter.buildFunctionCapture(
        Type.atom("erlang"),
        Type.atom("abs"),
        1,
      );

      const args = [Type.integer(1), Type.integer(2)];

      assertBoxedError(
        () => Interpreter.callFunLast(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    testPendingLambda(Interpreter.callFunLast, {tailCall: true});
  });

  describe("canCallFun()", () => {
    const args = [Type.integer(1)];

    it("accepts a fun of the arity of the args", () => {
      assert.isTrue(Interpreter.canCallFun(compiledFunFixture(), args));
    });

    it("rejects a term that isn't a fun", () => {
      assert.isFalse(Interpreter.canCallFun(Type.atom("foo"), args));
    });

    it("rejects a fun of another arity", () => {
      assert.isFalse(Interpreter.canCallFun(compiledFunFixture(), []));
    });

    it("sets a pending lambda registered by now", () => {
      const fun = pendingFunFixture("can_call_fun_test_registered");

      assert.isTrue(Interpreter.canCallFun(fun, args));
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);

      defineLambdaFixture("can_call_fun_test_registered", 0, 12345);

      assert.isTrue(Interpreter.canCallFun(fun, args));

      assert.strictEqual(
        fun.lambda,
        Interpreter.compiledLambda("can_call_fun_test_registered", 0, 12345)
          .lambda,
      );
    });

    it("rejects a fun of another version of a module", () => {
      const fun = pendingFunFixture("can_call_fun_test_versions");

      // The old uniq of this version ends with the fun's.
      defineLambdaFixture("can_call_fun_test_versions", 0, 912345);

      assert.isFalse(Interpreter.canCallFun(fun, args));
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
    });

    it("accepts a fun of a version registered next to another one", () => {
      const fun = pendingFunFixture("can_call_fun_test_two_versions");
      defineLambdaFixture("can_call_fun_test_two_versions", 0, 54321);
      defineLambdaFixture("can_call_fun_test_two_versions", 1, 12345);

      assert.isTrue(Interpreter.canCallFun(fun, args));
    });

    it("sets a pending lambda registered by now, found by the new uniq", () => {
      const newUniq = Type.bitstring("can_call_fun_nu1");

      const fun = pendingFunFixture("can_call_fun_test_new_uniq", {
        name: null,
        newUniq,
      });

      defineLambdaFixture("can_call_fun_test_new_uniq", 0, 12345, {newUniq});

      assert.isTrue(Interpreter.canCallFun(fun, args));
      assert.notStrictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
      assert.equal(fun.name, "-my_fun/0-fun-0-");
    });

    it("rejects a fun of another version of a module, told by the new uniq", () => {
      const fun = pendingFunFixture("can_call_fun_test_new_uniq_versions", {
        newUniq: Type.bitstring("can_call_fun_nu2"),
      });

      // The same old uniq, but another new uniq.
      defineLambdaFixture("can_call_fun_test_new_uniq_versions", 0, 12345, {
        newUniq: Type.bitstring("can_call_fun_nu3"),
      });

      assert.isFalse(Interpreter.canCallFun(fun, args));
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
    });

    it("rejects a fun whose lambda takes another number of args", () => {
      const fun = pendingFunFixture("can_call_fun_test_total_arity");

      defineLambdaFixture("can_call_fun_test_total_arity", 0, 12345, {
        totalArity: 2,
      });

      assert.isFalse(Interpreter.canCallFun(fun, args));
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
    });

    // A bundle can hold some lambdas of a module version and not others, so the call raises undef
    // where the BEAM raises badfun.
    it("accepts a fun of a registered version that has no lambda of its index", () => {
      const fun = pendingFunFixture("can_call_fun_test_missing_index");
      defineLambdaFixture("can_call_fun_test_missing_index", 1, 12345);

      assert.isTrue(Interpreter.canCallFun(fun, args));
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);

      assert.throw(
        () => Interpreter.callAnonymousFunction(fun, args),
        HologramBoxedError,
      );
    });
  });

  describe("stacktrace boxing", () => {
    const frameAt = (line) => ({
      module: "MyModule",
      function: "my_fun",
      arityOrArgs: 1,
      file: "lib/my_module.ex",
      line,
      errorInfo: null,
    });

    // A recursion of 3 calls, then 9 other frames.
    const frames = [1, 1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map(frameAt);

    const boxed = (lines) =>
      Type.list(lines.map((line) => CallStack.boxFrame(frameAt(line))));

    const limited = boxed([1, 2, 3, 4, 5, 6, 7, 8]);

    let error;

    beforeEach(() => {
      CallStack.reset();
      error = new HologramBoxedError(Type.atom("my_reason"));
      error.stacktrace = frames;
    });

    it("boxStacktrace() gives at most 8 entries, one for a recursion", () => {
      assert.deepStrictEqual(Interpreter.boxStacktrace(error), limited);
    });

    it("boxStacktrace() cuts to the backtrace depth of the raise, not of the read", () => {
      CallStack.backtraceDepth = 3;
      const shortError = new HologramBoxedError(Type.atom("my_reason"));
      shortError.stacktrace = frames;

      assert.deepStrictEqual(Interpreter.boxStacktrace(error), limited);

      CallStack.backtraceDepth = 20;

      assert.deepStrictEqual(
        Interpreter.boxStacktrace(shortError),
        boxed([1, 2, 3]),
      );
    });

    it("boxStacktrace() gives one entry for an error raised with a backtrace depth of 0", () => {
      CallStack.backtraceDepth = 0;
      error = new HologramBoxedError(Type.atom("my_reason"));
      error.stacktrace = frames;

      assert.deepStrictEqual(Interpreter.boxStacktrace(error), boxed([1]));
    });

    it("boxStacktrace() gives an already boxed stacktrace as it is", () => {
      error.stacktrace = boxed([1, 1]);

      assert.strictEqual(Interpreter.boxStacktrace(error), error.stacktrace);
    });

    it("boxFullStacktrace() gives all the frames", () => {
      assert.deepStrictEqual(
        Interpreter.boxFullStacktrace(error),
        boxed([1, 1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
      );
    });

    it("boxFullStacktrace() gives an already boxed stacktrace as it is", () => {
      error.stacktrace = boxed([1, 1]);

      assert.strictEqual(
        Interpreter.boxFullStacktrace(error),
        error.stacktrace,
      );
    });

    it("catchValue() gives the limited stacktrace", () => {
      assert.deepStrictEqual(
        Interpreter.catchValue(error),
        Type.tuple([
          Type.atom("EXIT"),
          Type.tuple([Type.atom("my_reason"), limited]),
        ]),
      );
    });

    it("formatBoxedError() renders all the frames", () => {
      const lines = Interpreter.formatBoxedError(error).trimEnd().split("\n");

      assert.deepStrictEqual(
        lines.slice(1),
        frames.map(
          ({line}) => `    lib/my_module.ex:${line}: MyModule.my_fun/1`,
        ),
      );
    });

    it("the derivations of an error read the limited stacktrace", () => {
      const blameError = sinon.spy(Interpreter, "blameError");

      try {
        error.rederive();
        sinon.assert.calledOnceWithExactly(
          blameError,
          Type.atom("my_reason"),
          limited,
          null,
        );
      } finally {
        blameError.restore();
      }
    });

    it("a reraise with the boxed stacktrace carries the limited stacktrace, also to the report", () => {
      let reraised;

      try {
        Erlang["raise/3"](
          Type.atom("error"),
          Type.atom("my_reason"),
          Interpreter.boxStacktrace(error),
        );
      } catch (thrown) {
        reraised = thrown;
      }

      assert.deepStrictEqual(reraised.stacktrace, limited);
      assert.include(reraised.message, "lib/my_module.ex:8:");
      assert.notInclude(reraised.message, "lib/my_module.ex:9:");
    });
  });

  describe("catchError()", () => {
    const frame = (functionName, line) => ({
      module: "my_module",
      function: functionName,
      arityOrArgs: 1,
      file: "my_module.erl",
      line: line,
      errorInfo: null,
    });

    let caller, callee, catcher;

    beforeEach(() => {
      CallStack.reset();

      caller = frame("caller", 1);
      catcher = frame("catcher", 2);
      callee = frame("callee", 3);

      CallStack.push(caller);
      CallStack.push(catcher);
      CallStack.push(callee);
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("replaces the live frame of the catching function with a copy", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      CallStack.pop();

      Interpreter.catchError(error);

      const [calleeEntry, catcherEntry, callerEntry] = error.stacktrace;

      assert.strictEqual(calleeEntry, callee);
      assert.strictEqual(callerEntry, caller);
      assert.notStrictEqual(catcherEntry, catcher);
      assert.deepStrictEqual(catcherEntry, catcher);

      catcher.line = 9;

      assert.equal(catcherEntry.line, 2);
    });

    it("leaves the trace as it is when the call stack is empty", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      const stacktrace = error.stacktrace;

      CallStack.reset();
      Interpreter.catchError(error);

      assert.strictEqual(error.stacktrace, stacktrace);
      assert.deepStrictEqual(error.stacktrace, [callee, catcher, caller]);
      assert.strictEqual(error.stacktrace[1], catcher);
    });

    it("leaves a trace that doesn't hold the live frame as it is", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      const raisingFrame = {...callee};
      error.stacktrace = [raisingFrame, caller];
      CallStack.pop();

      Interpreter.catchError(error);

      assert.deepStrictEqual(error.stacktrace, [raisingFrame, caller]);
      assert.strictEqual(error.stacktrace[0], raisingFrame);
      assert.strictEqual(error.stacktrace[1], caller);
    });

    it("leaves a boxed stacktrace as it is", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      const stacktrace = Type.list([CallStack.boxFrame(catcher)]);
      error.stacktrace = stacktrace;
      CallStack.pop();

      Interpreter.catchError(error);

      assert.strictEqual(error.stacktrace, stacktrace);
    });

    it("returns the error", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      CallStack.pop();

      assert.strictEqual(Interpreter.catchError(error), error);
    });
  });

  describe("catchValue()", () => {
    const frame = {
      module: "my_module",
      function: "my_fun",
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 2,
      errorInfo: null,
    };

    beforeEach(() => {
      CallStack.reset();
      CallStack.push(frame);
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("throw gives the value", () => {
      const error = new HologramBoxedError(
        Type.atom("my_value"),
        Type.atom("throw"),
      );

      assert.deepStrictEqual(
        Interpreter.catchValue(error),
        Type.atom("my_value"),
      );
    });

    it("exit gives {'EXIT', Reason}", () => {
      const error = new HologramBoxedError(
        Type.atom("my_reason"),
        Type.atom("exit"),
      );

      assert.deepStrictEqual(
        Interpreter.catchValue(error),
        Type.tuple([Type.atom("EXIT"), Type.atom("my_reason")]),
      );
    });

    it("error gives {'EXIT', {Reason, Stacktrace}}", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));

      assert.deepStrictEqual(
        Interpreter.catchValue(error),
        Type.tuple([
          Type.atom("EXIT"),
          Type.tuple([
            Type.atom("my_reason"),
            Type.list([CallStack.boxFrame(frame)]),
          ]),
        ]),
      );
    });

    it("error with a boxed stacktrace keeps it", () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));
      const stacktrace = Type.list([Type.atom("my_frame")]);
      error.stacktrace = stacktrace;

      assert.deepStrictEqual(
        Interpreter.catchValue(error),
        Type.tuple([
          Type.atom("EXIT"),
          Type.tuple([Type.atom("my_reason"), stacktrace]),
        ]),
      );
    });
  });

  describe("compareTerms()", () => {
    describe("different types", () => {
      it("first term smaller than second term", () => {
        const result = Interpreter.compareTerms(
          Type.integer(123),
          Type.atom("abc"),
        );

        assert.equal(result, -1);
      });

      it("first term bigger than second term", () => {
        const result = Interpreter.compareTerms(
          Type.atom("abc"),
          Type.integer(123),
        );

        assert.equal(result, 1);
      });

      it("function > atom", () => {
        const result = Interpreter.compareTerms(
          clauseFunFixture(0, [], contextFixture()),
          Type.atom("abc"),
        );

        assert.equal(result, 1);
      });

      it("function > reference", () => {
        const result = Interpreter.compareTerms(
          clauseFunFixture(0, [], contextFixture()),
          Type.reference("my_node@my_host", 1, [3, 2, 1]),
        );

        assert.equal(result, 1);
      });

      it("port > function", () => {
        const result = Interpreter.compareTerms(
          Type.port("my_node@my_host", [11, 0]),
          clauseFunFixture(0, [], contextFixture()),
        );

        assert.equal(result, 1);
      });

      it("reference > integer", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [3, 2, 1]),
          Type.integer(123),
        );

        assert.equal(result, 1);
      });

      it("port < pid", () => {
        const result = Interpreter.compareTerms(
          Type.port("my_node@my_host", [11, 0]),
          Type.pid("my_node@my_host", [11, 0, 0]),
        );

        assert.equal(result, -1);
      });
    });

    describe("anonymous function type", () => {
      const capture = (module, fun, arity) =>
        Type.functionCapture(module, fun, arity, contextFixture());

      const compiledFun = (module, index, oldUniq, env) =>
        Type.compiledFunction(
          Type.atom(module),
          "-my_fun/0-fun-0-",
          1,
          index,
          oldUniq,
          env,
          () => null,
        );

      it("equal captures", () => {
        const result = Interpreter.compareTerms(
          Type.functionCapture("MyModule", "my_fun", 2, contextFixture()),
          Type.functionCapture("MyModule", "my_fun", 2, contextFixture()),
        );

        assert.equal(result, 0);
      });

      it("the same local function", () => {
        const fun = clauseFunFixture(0, [], contextFixture());
        const result = Interpreter.compareTerms(fun, fun);

        assert.equal(result, 0);
      });

      it("compiled function < capture", () => {
        const fun = compiledFun("my_module", 0, 1, []);
        const captured = capture(":lists", "reverse", 1);

        assert.equal(Interpreter.compareTerms(fun, captured), -1);
        assert.equal(Interpreter.compareTerms(captured, fun), 1);
      });

      it("compiled functions by module", () => {
        const result = Interpreter.compareTerms(
          compiledFun("module_b", 0, 1, []),
          compiledFun("module_a", 0, 1, []),
        );

        assert.equal(result, 1);
      });

      it("compiled functions by index before env", () => {
        const result = Interpreter.compareTerms(
          compiledFun("my_module", 0, 1, [Type.integer(9)]),
          compiledFun("my_module", 1, 1, [Type.integer(1)]),
        );

        assert.equal(result, -1);
      });

      it("compiled functions by oldUniq", () => {
        const result = Interpreter.compareTerms(
          compiledFun("my_module", 0, 2, []),
          compiledFun("my_module", 0, 1, []),
        );

        assert.equal(result, 1);
      });

      it("compiled functions by env length", () => {
        const result = Interpreter.compareTerms(
          compiledFun("my_module", 0, 1, [Type.integer(9)]),
          compiledFun("my_module", 0, 1, [Type.integer(1), Type.integer(1)]),
        );

        assert.equal(result, -1);
      });

      it("compiled functions by env item", () => {
        const result = Interpreter.compareTerms(
          compiledFun("my_module", 0, 1, [Type.integer(1)]),
          compiledFun("my_module", 0, 1, [Type.integer(2)]),
        );

        assert.equal(result, -1);
      });

      it("compiled functions with env items equal by value", () => {
        const result = Interpreter.compareTerms(
          compiledFun("my_module", 0, 1, [Type.integer(1)]),
          compiledFun("my_module", 0, 1, [Type.float(1.0)]),
        );

        assert.equal(result, 0);
      });

      it("captures by module atom text", () => {
        // Elixir.Enum < lists, while the stored "Enum" > ":lists"
        const result = Interpreter.compareTerms(
          capture("Enum", "map", 2),
          capture(":lists", "map", 2),
        );

        assert.equal(result, -1);
      });

      it("captures by function", () => {
        const result = Interpreter.compareTerms(
          capture(":lists", "sort", 1),
          capture(":lists", "reverse", 1),
        );

        assert.equal(result, 1);
      });

      it("captures by arity", () => {
        const result = Interpreter.compareTerms(
          capture(":lists", "reverse", 1),
          capture(":lists", "reverse", 2),
        );

        assert.equal(result, -1);
      });

      it("captures that differ only in module spelling", () => {
        const fun1 = capture(":Elixir.Foo", "my_fun", 1);
        const fun2 = capture("Foo", "my_fun", 1);

        assert.equal(Interpreter.compareTerms(fun1, fun2), -1);
        assert.equal(Interpreter.compareTerms(fun2, fun1), 1);
      });
    });

    describe("atom type", () => {
      it("atom == atom", () => {
        const result = Interpreter.compareTerms(
          Type.atom("abc"),
          Type.atom("abc"),
        );

        assert.equal(result, 0);
      });

      it("atom < atom", () => {
        const result = Interpreter.compareTerms(
          Type.atom("aaa"),
          Type.atom("bbb"),
        );

        assert.equal(result, -1);
      });

      it("atom > atom", () => {
        const result = Interpreter.compareTerms(
          Type.atom("bbb"),
          Type.atom("aaa"),
        );

        assert.equal(result, 1);
      });

      it("unicode chars", () => {
        const result = Interpreter.compareTerms(
          Type.atom("álien"),
          Type.atom("office"),
        );

        assert.equal(result, 1);
      });

      // In UTF-16 a character above U+FFFF is two code units from 0xD800-0xDFFF, which sort below the
      // code units 0xE000-0xFFFF - while the character sorts above them.
      it("atom < atom, character above U+FFFF", () => {
        const result = Interpreter.compareTerms(
          Type.atom("\uFFFD"),
          Type.atom("😀"),
        );

        assert.equal(result, -1);
      });

      it("atom > atom, character above U+FFFF", () => {
        const result = Interpreter.compareTerms(
          Type.atom("😀"),
          Type.atom("\uFFFD"),
        );

        assert.equal(result, 1);
      });
    });

    it("bitstring type", () => {
      const result = Interpreter.compareTerms(
        Type.bitstring("aaa"),
        Type.bitstring("bbb"),
      );

      assert.equal(result, -1);
    });

    describe("list type", () => {
      it("list == list", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 0);
      });

      it("list < list", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(1), Type.integer(3)]),
        );

        assert.equal(result, -1);
      });

      it("list > list", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(3)]),
          Type.list([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 1);
      });

      it("empty list precedes nonempty list", () => {
        const result = Interpreter.compareTerms(
          Type.list(),
          Type.list([Type.integer(1)]),
        );

        assert.equal(result, -1);
      });

      it("prefix precedes longer list", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        );

        assert.equal(result, -1);
      });

      it("element difference beats length", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(3)]),
          Type.list([Type.integer(1), Type.integer(2), Type.integer(9)]),
        );

        assert.equal(result, 1);
      });

      it("nested lists compare recursively", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
          Type.list([Type.list([Type.integer(1), Type.integer(3)])]),
        );

        assert.equal(result, -1);
      });

      it("improper list == improper list", () => {
        const result = Interpreter.compareTerms(
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 0);
      });

      it("improper tails compare", () => {
        const result = Interpreter.compareTerms(
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.improperList([Type.integer(1), Type.integer(3)]),
        );

        assert.equal(result, -1);
      });

      it("proper list follows improper list with non-list tail", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1)]),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 1);
      });

      it("integer tail precedes list remainder", () => {
        const result = Interpreter.compareTerms(
          Type.improperList([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, -1);
      });

      it("bitstring tail follows list remainder", () => {
        const result = Interpreter.compareTerms(
          Type.improperList([Type.integer(1), Type.bitstring("x")]),
          Type.list([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 1);
      });

      it("list remainder follows integer tail", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 1);
      });

      it("atom tail precedes improper list remainder", () => {
        const result = Interpreter.compareTerms(
          Type.improperList([Type.integer(1), Type.atom("x")]),
          Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ]),
        );

        assert.equal(result, -1);
      });
    });

    describe("map type", () => {
      it("empty map == empty map", () => {
        const result = Interpreter.compareTerms(Type.map(), Type.map());

        assert.equal(result, 0);
      });

      it("map == map", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
          Type.map([
            [Type.atom("b"), Type.integer(2)],
            [Type.atom("a"), Type.integer(1)],
          ]),
        );

        assert.equal(result, 0);
      });

      it("smaller map < bigger map", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.atom("b"), Type.integer(2)]]),
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("bigger map > smaller map", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(1)],
          ]),
          Type.map([[Type.atom("b"), Type.integer(2)]]),
        );

        assert.equal(result, 1);
      });

      it("size decides before function keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
            [clauseFunFixture(0, [], contextFixture()), Type.integer(2)],
          ]),
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
            [Type.atom("c"), Type.integer(3)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("size decides before function keys, reversed", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
            [Type.atom("c"), Type.integer(3)],
          ]),
          Type.map([
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
            [clauseFunFixture(0, [], contextFixture()), Type.integer(2)],
          ]),
        );

        assert.equal(result, 1);
      });

      it("the same map with function keys", () => {
        const map = Type.map([
          [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
          [clauseFunFixture(0, [], contextFixture()), Type.integer(2)],
        ]);

        const result = Interpreter.compareTerms(map, map);

        assert.equal(result, 0);
      });

      it("equal maps with function keys", () => {
        const fun1 = clauseFunFixture(0, [], contextFixture());
        const fun2 = clauseFunFixture(0, [], contextFixture());

        const result = Interpreter.compareTerms(
          Type.map([
            [fun1, Type.integer(1)],
            [fun2, Type.integer(2)],
          ]),
          Type.map([
            [fun2, Type.float(2.0)],
            [fun1, Type.integer(1)],
          ]),
        );

        assert.equal(result, 0);
      });

      it("a key of a lower type decides before function keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
          Type.map([
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
            [clauseFunFixture(0, [], contextFixture()), Type.integer(2)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("a key of a lower type decides before function keys, reversed", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
            [clauseFunFixture(0, [], contextFixture()), Type.integer(2)],
          ]),
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
        );

        assert.equal(result, 1);
      });

      it("values of a lower type key decide before function keys", () => {
        const fun1 = clauseFunFixture(0, [], contextFixture());
        const fun2 = clauseFunFixture(0, [], contextFixture());

        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [fun1, Type.integer(1)],
            [fun2, Type.integer(2)],
          ]),
          Type.map([
            [Type.atom("a"), Type.integer(2)],
            [fun1, Type.integer(2)],
            [fun2, Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("keys of a lower type that only one map has decide", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
            [clauseFunFixture(0, [], contextFixture()), Type.integer(1)],
          ]),
          Type.map([
            [Type.tuple([Type.atom("a")]), Type.integer(1)],
            [Type.tuple([Type.atom("b")]), Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("values decide under function keys", () => {
        const fun1 = clauseFunFixture(0, [], contextFixture());
        const fun2 = clauseFunFixture(0, [], contextFixture());

        const result = Interpreter.compareTerms(
          Type.map([
            [fun1, Type.integer(1)],
            [fun2, Type.integer(2)],
          ]),
          Type.map([
            [fun1, Type.integer(1)],
            [fun2, Type.integer(3)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("equal captures built separately as keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [
              Type.functionCapture("MyModule", "my_fun", 1, contextFixture()),
              Type.integer(1),
            ],
          ]),
          Type.map([
            [
              Type.functionCapture("MyModule", "my_fun", 1, contextFixture()),
              Type.integer(1),
            ],
          ]),
        );

        assert.equal(result, 0);
      });

      it("values decide under equal captures built separately as keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [
              Type.functionCapture("MyModule", "my_fun", 1, contextFixture()),
              Type.integer(2),
            ],
          ]),
          Type.map([
            [
              Type.functionCapture("MyModule", "my_fun", 1, contextFixture()),
              Type.integer(1),
            ],
          ]),
        );

        assert.equal(result, 1);
      });

      it("equal references with different trailing zero words as keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.reference("my_node@my_host", 1, [5]), Type.integer(1)],
          ]),
          Type.map([
            [Type.reference("my_node@my_host", 1, [5, 0, 0]), Type.integer(1)],
          ]),
        );

        assert.equal(result, 0);
      });

      it("values decide under equal references with different trailing zero words as keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.reference("my_node@my_host", 1, [5]), Type.integer(2)],
          ]),
          Type.map([
            [Type.reference("my_node@my_host", 1, [5, 0, 0]), Type.integer(1)],
          ]),
        );

        assert.equal(result, 1);
      });

      it("function keys decide in order", () => {
        const fun1 = clauseFunFixture(0, [], contextFixture());
        const fun2 = clauseFunFixture(0, [], contextFixture());

        const result = Interpreter.compareTerms(
          Type.map([
            [fun1, Type.integer(1)],
            [fun2, Type.integer(2)],
          ]),
          Type.map([
            [fun1, Type.integer(2)],
            [fun2, Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("function keys compare exactly", () => {
        const fun = (value) =>
          Type.compiledFunction(
            Type.atom("my_module"),
            "-my_fun/0-fun-0-",
            1,
            0,
            1,
            [value],
            () => null,
          );

        const result = Interpreter.compareTerms(
          Type.map([[fun(Type.integer(1)), Type.integer(1)]]),
          Type.map([[fun(Type.float(1.0)), Type.integer(1)]]),
        );

        assert.equal(result, -1);
      });

      it("keys decide", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.map([[Type.atom("b"), Type.integer(1)]]),
        );

        assert.equal(result, -1);
      });

      it("keys decide, reversed", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.atom("b"), Type.integer(1)]]),
          Type.map([[Type.atom("a"), Type.integer(1)]]),
        );

        assert.equal(result, 1);
      });

      it("first differing key decides over values", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(2)],
            [Type.atom("b"), Type.integer(1)],
          ]),
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("c"), Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("values decide in key order", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
          Type.map([
            [Type.atom("b"), Type.integer(1)],
            [Type.atom("a"), Type.integer(2)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("values decide in the order of atom key names", () => {
        // The atoms are first used here, in the reverse order of their names
        const key1 = Type.atom("zz_key_order");
        const key2 = Type.atom("aa_key_order");

        const result = Interpreter.compareTerms(
          Type.map([
            [key1, Type.integer(1)],
            [key2, Type.integer(2)],
          ]),
          Type.map([
            [key1, Type.integer(2)],
            [key2, Type.integer(1)],
          ]),
        );

        assert.equal(result, 1);
      });

      it("values decide in exact key order, integer keys before float keys", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.integer(2), Type.integer(1)],
            [Type.float(1.5), Type.integer(2)],
          ]),
          Type.map([
            [Type.integer(2), Type.integer(2)],
            [Type.float(1.5), Type.integer(1)],
          ]),
        );

        assert.equal(result, -1);
      });

      it("values decide in exact key order in maps of more than 32 keys", () => {
        const build = (value1, value2) =>
          Type.map([
            ...Array.from({length: 33}, (_, i) => [
              Type.tuple([Type.integer(i)]),
              Type.integer(0),
            ]),
            [Type.integer(2), Type.integer(value1)],
            [Type.float(1.5), Type.integer(value2)],
          ]);

        assert.equal(Interpreter.compareTerms(build(1, 2), build(2, 1)), -1);
        assert.equal(Interpreter.compareTerms(build(2, 1), build(1, 2)), 1);
      });

      it("keys compare exactly in maps of more than 32 keys", () => {
        const build = (key) =>
          Type.map([
            ...Array.from({length: 33}, (_, i) => [
              Type.tuple([Type.integer(i)]),
              Type.integer(0),
            ]),
            [key, Type.integer(0)],
          ]);

        const map1 = build(Type.integer(1));
        const map2 = build(Type.float(1.0));

        assert.equal(Interpreter.compareTerms(map1, map2), -1);
        assert.equal(Interpreter.compareTerms(map2, map1), 1);
      });

      it("values compare loosely", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.map([[Type.atom("a"), Type.float(1.0)]]),
        );

        assert.equal(result, 0);
      });

      it("integer key < float key with the same value", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.integer(1), Type.atom("a")]]),
          Type.map([[Type.float(1.0), Type.atom("a")]]),
        );

        assert.equal(result, -1);
      });

      it("integer key < float key with a smaller value", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.integer(2), Type.atom("a")]]),
          Type.map([[Type.float(1.0), Type.atom("a")]]),
        );

        assert.equal(result, -1);
      });

      it("float key > integer key", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.float(1.0), Type.atom("a")]]),
          Type.map([[Type.integer(2), Type.atom("a")]]),
        );

        assert.equal(result, 1);
      });

      it("-0.0 key < 0.0 key", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.float(-0.0), Type.atom("a")]]),
          Type.map([[Type.float(0.0), Type.atom("a")]]),
        );

        assert.equal(result, -1);
      });

      it("0.0 key > -0.0 key", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.float(0.0), Type.atom("a")]]),
          Type.map([[Type.float(-0.0), Type.atom("a")]]),
        );

        assert.equal(result, 1);
      });

      it("integer inside a key < float inside a key", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.tuple([Type.integer(1)]), Type.atom("a")]]),
          Type.map([[Type.tuple([Type.float(1.0)]), Type.atom("a")]]),
        );

        assert.equal(result, -1);
      });

      it("values inside a map key compare exactly", () => {
        const result = Interpreter.compareTerms(
          Type.map([
            [Type.map([[Type.atom("a"), Type.integer(1)]]), Type.atom("x")],
          ]),
          Type.map([
            [Type.map([[Type.atom("a"), Type.float(1.0)]]), Type.atom("x")],
          ]),
        );

        assert.equal(result, -1);
      });

      it("tuple < map", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1)]),
          Type.map([[Type.atom("a"), Type.integer(1)]]),
        );

        assert.equal(result, -1);
      });

      it("map < list", () => {
        const result = Interpreter.compareTerms(
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.list([Type.integer(1)]),
        );

        assert.equal(result, -1);
      });

      it("map nested in a tuple", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([
            Type.integer(1),
            Type.map([[Type.atom("a"), Type.integer(1)]]),
          ]),
          Type.tuple([
            Type.integer(1),
            Type.map([[Type.atom("b"), Type.integer(1)]]),
          ]),
        );

        assert.equal(result, -1);
      });

      it("map nested in a list", () => {
        const result = Interpreter.compareTerms(
          Type.list([Type.map([[Type.atom("b"), Type.integer(1)]])]),
          Type.list([Type.map([[Type.atom("a"), Type.integer(1)]])]),
        );

        assert.equal(result, 1);
      });
    });

    describe("number types (float or integer)", () => {
      it("float == float", () => {
        const result = Interpreter.compareTerms(
          Type.float(1.23),
          Type.float(1.23),
        );

        assert.equal(result, 0);
      });

      it("integer == integer", () => {
        const result = Interpreter.compareTerms(
          Type.integer(123),
          Type.integer(123),
        );

        assert.equal(result, 0);
      });

      it("float == integer", () => {
        const result = Interpreter.compareTerms(
          Type.float(123.0),
          Type.integer(123),
        );

        assert.equal(result, 0);
      });

      it("integer == float", () => {
        const result = Interpreter.compareTerms(
          Type.integer(123),
          Type.float(123.0),
        );

        assert.equal(result, 0);
      });

      it("float < float", () => {
        const result = Interpreter.compareTerms(
          Type.float(1.23),
          Type.float(2.34),
        );

        assert.equal(result, -1);
      });

      it("float < integer", () => {
        const result = Interpreter.compareTerms(
          Type.float(1.23),
          Type.integer(2),
        );

        assert.equal(result, -1);
      });

      it("float > float", () => {
        const result = Interpreter.compareTerms(
          Type.float(2.34),
          Type.float(1.23),
        );

        assert.equal(result, 1);
      });

      it("float > integer", () => {
        const result = Interpreter.compareTerms(
          Type.float(2.34),
          Type.integer(1),
        );

        assert.equal(result, 1);
      });

      it("integer < integer", () => {
        const result = Interpreter.compareTerms(
          Type.integer(1),
          Type.integer(2),
        );

        assert.equal(result, -1);
      });

      it("integer < float", () => {
        const result = Interpreter.compareTerms(
          Type.integer(1),
          Type.float(2.34),
        );

        assert.equal(result, -1);
      });

      it("integer > integer", () => {
        const result = Interpreter.compareTerms(
          Type.integer(2),
          Type.integer(1),
        );

        assert.equal(result, 1);
      });

      it("integer > float", () => {
        const result = Interpreter.compareTerms(
          Type.integer(2),
          Type.float(1.23),
        );

        assert.equal(result, 1);
      });
    });

    describe("pid type", () => {
      it("pid == pid", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 222, 1]),
          Type.pid("a@host", [11, 222, 1]),
        );

        assert.equal(result, 0);
      });

      it("pid < pid, only the serial differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 1, 1]),
          Type.pid("a@host", [11, 2, 1]),
        );

        assert.equal(result, -1);
      });

      it("pid > pid, only the serial differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 2, 1]),
          Type.pid("a@host", [11, 1, 1]),
        );

        assert.equal(result, 1);
      });

      it("pid < pid, only the id differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [1, 5, 1]),
          Type.pid("a@host", [2, 5, 1]),
        );

        assert.equal(result, -1);
      });

      it("pid > pid, only the id differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [2, 5, 1]),
          Type.pid("a@host", [1, 5, 1]),
        );

        assert.equal(result, 1);
      });

      it("pid < pid, only the node differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 5, 1]),
          Type.pid("b@host", [11, 5, 1]),
        );

        assert.equal(result, -1);
      });

      it("pid > pid, only the node differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("b@host", [11, 5, 1]),
          Type.pid("a@host", [11, 5, 1]),
        );

        assert.equal(result, 1);
      });

      it("pid < pid, only the creation differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 5, 1]),
          Type.pid("a@host", [11, 5, 2]),
        );

        assert.equal(result, -1);
      });

      it("pid > pid, only the creation differs", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 5, 2]),
          Type.pid("a@host", [11, 5, 1]),
        );

        assert.equal(result, 1);
      });

      it("the serial decides before the id", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [2, 1, 1]),
          Type.pid("a@host", [1, 2, 1]),
        );

        assert.equal(result, -1);
      });

      it("the id decides before the node", () => {
        const result = Interpreter.compareTerms(
          Type.pid("b@host", [1, 5, 1]),
          Type.pid("a@host", [2, 5, 1]),
        );

        assert.equal(result, -1);
      });

      it("the node decides before the creation", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 5, 2]),
          Type.pid("b@host", [11, 5, 1]),
        );

        assert.equal(result, -1);
      });

      it("the id decides before the creation", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [0, 5, 9]),
          Type.pid("a@host", [1, 5, 1]),
        );

        assert.equal(result, -1);
      });

      it("PIDs of different nodes with the same id and serial order by node", () => {
        const result = Interpreter.compareTerms(
          Type.pid("a@host", [11, 222, 0]),
          Type.pid("b@host", [11, 222, 0]),
        );

        assert.equal(result, -1);
      });
    });

    describe("port type", () => {
      it("port == port", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [11, 1]),
          Type.port("a@host", [11, 1]),
        );

        assert.equal(result, 0);
      });

      it("port < port, only the node differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [5, 1]),
          Type.port("b@host", [5, 1]),
        );

        assert.equal(result, -1);
      });

      it("port > port, only the node differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("b@host", [5, 1]),
          Type.port("a@host", [5, 1]),
        );

        assert.equal(result, 1);
      });

      it("port < port, only the creation differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [5, 1]),
          Type.port("a@host", [5, 2]),
        );

        assert.equal(result, -1);
      });

      it("port > port, only the creation differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [5, 2]),
          Type.port("a@host", [5, 1]),
        );

        assert.equal(result, 1);
      });

      it("port < port, only the id differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [1, 1]),
          Type.port("a@host", [2, 1]),
        );

        assert.equal(result, -1);
      });

      it("port > port, only the id differs", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [2, 1]),
          Type.port("a@host", [1, 1]),
        );

        assert.equal(result, 1);
      });

      it("the node decides before the creation", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [5, 2]),
          Type.port("b@host", [5, 1]),
        );

        assert.equal(result, -1);
      });

      it("the creation decides before the id", () => {
        const result = Interpreter.compareTerms(
          Type.port("a@host", [1, 1]),
          Type.port("a@host", [0, 9]),
        );

        assert.equal(result, -1);
      });
    });

    describe("reference type", () => {
      it("reference == reference", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [3, 2, 1]),
          Type.reference("my_node@my_host", 1, [3, 2, 1]),
        );

        assert.equal(result, 0);
      });

      it("node decides", () => {
        const result = Interpreter.compareTerms(
          Type.reference("aaa@my_host", 2, [4, 4, 4]),
          Type.reference("bbb@my_host", 1, [3, 3, 3]),
        );

        assert.equal(result, -1);
      });

      it("node decides, reversed", () => {
        const result = Interpreter.compareTerms(
          Type.reference("bbb@my_host", 1, [3, 3, 3]),
          Type.reference("aaa@my_host", 2, [4, 4, 4]),
        );

        assert.equal(result, 1);
      });

      it("creation decides", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [4, 4, 4]),
          Type.reference("my_node@my_host", 2, [3, 3, 3]),
        );

        assert.equal(result, -1);
      });

      it("a missing high word counts as 0", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [9, 9, 9]),
          Type.reference("my_node@my_host", 1, [1, 1, 1, 1]),
        );

        assert.equal(result, -1);
      });

      it("a missing high word counts as 0, so lower words decide", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [9, 9, 9]),
          Type.reference("my_node@my_host", 1, [1, 1, 1, 0]),
        );

        assert.equal(result, 1);
      });

      it("zero-padded id words == the same id words", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [5]),
          Type.reference("my_node@my_host", 1, [5, 0, 0]),
        );

        assert.equal(result, 0);
      });

      it("most significant word decides over lower ones", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [9, 9, 1]),
          Type.reference("my_node@my_host", 1, [1, 1, 2]),
        );

        assert.equal(result, -1);
      });

      it("least significant word decides when the others are equal", () => {
        const result = Interpreter.compareTerms(
          Type.reference("my_node@my_host", 1, [2, 1, 1]),
          Type.reference("my_node@my_host", 1, [1, 1, 1]),
        );

        assert.equal(result, 1);
      });
    });

    describe("tuple type", () => {
      it("empty tuple == empty tuple", () => {
        const result = Interpreter.compareTerms(Type.tuple([]), Type.tuple([]));

        assert.equal(result, 0);
      });

      it("empty tuple < non-empty tuple", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([]),
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, -1);
      });

      it("non-empty tuple > empty tuple", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(2)]),
          Type.tuple([]),
        );

        assert.equal(result, 1);
      });

      it("non-empty tuple == non-empty tuple", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(2)]),
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 0);
      });

      it("non-empty tuple < non-empty tuple, diffent item count", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(1)]),
          Type.tuple([Type.integer(1), Type.integer(1), Type.integer(1)]),
        );

        assert.equal(result, -1);
      });

      it("non-empty tuple < non-empty tuple, diffent items", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(2)]),
          Type.tuple([Type.integer(1), Type.integer(3)]),
        );

        assert.equal(result, -1);
      });

      it("non-empty tuple > non-empty tuple, diffent item count", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(1), Type.integer(1)]),
          Type.tuple([Type.integer(1), Type.integer(1)]),
        );

        assert.equal(result, 1);
      });

      it("non-empty tuple > non-empty tuple, diffent items", () => {
        const result = Interpreter.compareTerms(
          Type.tuple([Type.integer(1), Type.integer(3)]),
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(result, 1);
      });
    });

    // Probed on OTP 29
    describe("native record type", () => {
      const rec = nativeRecordFixture;
      const compare = Interpreter.compareTerms;

      it("native record > tuple", () => {
        assert.equal(compare(rec(), Type.tuple([Type.integer(1)])), 1);
      });

      it("native record < list", () => {
        assert.equal(compare(rec(), Type.list()), -1);
      });

      it("native record < bitstring", () => {
        assert.equal(compare(rec(), Type.bitstring("")), -1);
      });

      it("records built from separate definitions are equal", () => {
        assert.equal(compare(rec(), rec()), 0);
      });

      it("integer and float of the same value are equal inside", () => {
        const record1 = rec([Type.integer(1), Type.integer(2)]);
        const record2 = rec([Type.float(1.0), Type.integer(2)]);

        assert.equal(compare(record1, record2), 0);
      });

      it("module decides first", () => {
        const record1 = rec(undefined, {module: "a", name: "z"});
        const record2 = rec(undefined, {module: "b", name: "a"});

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });

      it("name decides after module", () => {
        const record1 = rec(undefined, {name: "a", isExported: true});
        const record2 = rec(undefined, {name: "b", isExported: false});

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });

      it("export decides after name, not exported first", () => {
        const record1 = rec([Type.integer(1), Type.integer(2)], {
          isExported: false,
          fieldNames: ["x", "y"],
        });

        const record2 = rec([Type.integer(1)], {
          isExported: true,
          fieldNames: ["x"],
        });

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });

      it("field count decides after export", () => {
        const record1 = rec([Type.integer(1)], {fieldNames: ["z"]});

        const record2 = rec([Type.integer(1), Type.integer(2)], {
          fieldNames: ["a", "b"],
        });

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });

      it("field names in declaration order decide after field count", () => {
        const record1 = rec([Type.integer(9), Type.integer(9)], {
          fieldNames: ["b", "a"],
        });

        const record2 = rec([Type.integer(1), Type.integer(1)], {
          fieldNames: ["b", "c"],
        });

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });

      it("values in declaration order decide last", () => {
        const record1 = rec([Type.integer(1), Type.integer(3)]);
        const record2 = rec([Type.integer(2), Type.integer(1)]);

        assert.equal(compare(record1, record2), -1);
        assert.equal(compare(record2, record1), 1);
      });
    });

    describe("deeply nested terms", () => {
      defineDeepComparisonTests(Interpreter.compareTerms);

      it("compares numbers by value and map keys exactly", () => {
        const build = (shape, leaf) =>
          deepTermFixture(shape, {depth: 150, leaf});

        for (const shape of ["tuple", "mapValue"]) {
          const term1 = build(shape, Type.integer(1));
          const term2 = build(shape, Type.float(1.0));

          assert.equal(Interpreter.compareTerms(term1, term2), 0);
        }

        const map1 = build("mapKey", Type.integer(1));
        const map2 = build("mapKey", Type.float(1.0));

        assert.equal(Interpreter.compareTerms(map1, map2), -1);
        assert.equal(Interpreter.compareTerms(map2, map1), 1);
      });
    });
  });

  describe("compareTermsExactly()", () => {
    it("integer before a float, even a smaller one", () => {
      const result = Interpreter.compareTermsExactly(
        Type.integer(2),
        Type.float(1.0),
      );

      assert.equal(result, -1);
    });

    it("equal terms", () => {
      const result = Interpreter.compareTermsExactly(
        Type.integer(1),
        Type.integer(1),
      );

      assert.equal(result, 0);
    });

    it("-0.0 before 0.0", () => {
      const result = Interpreter.compareTermsExactly(
        Type.float(-0.0),
        Type.float(0.0),
      );

      assert.equal(result, -1);
    });

    it("compares nested items exactly", () => {
      const result = Interpreter.compareTermsExactly(
        Type.list([Type.integer(1)]),
        Type.list([Type.float(1.0)]),
      );

      assert.equal(result, -1);
    });

    describe("deeply nested terms", () => {
      defineDeepComparisonTests(Interpreter.compareTermsExactly);

      it("compares numbers exactly", () => {
        const term1 = deepTermFixture("tuple", {leaf: Type.integer(1)});
        const term2 = deepTermFixture("tuple", {leaf: Type.float(1.0)});

        assert.equal(Interpreter.compareTermsExactly(term1, term2), -1);
        assert.equal(Interpreter.compareTermsExactly(term2, term1), 1);
      });
    });
  });

  describe("compiledLambda()", () => {
    const lambda = () => Type.atom("result");

    beforeEach(() => {
      Interpreter.defineCompiledLambda(
        "compiled_lambda_test",
        "-f/1-fun-0-",
        2,
        3,
        123,
        lambda,
      );
    });

    it("registered lambda", () => {
      const entry = Interpreter.compiledLambda("compiled_lambda_test", 3, 123);

      assert.deepStrictEqual(entry, {
        module: Type.atom("compiled_lambda_test"),
        name: "-f/1-fun-0-",
        totalArity: 2,
        index: 3,
        oldUniq: 123,
        lambda: lambda,
        newUniq: null,
      });
    });

    it("unknown module", () => {
      assert.isNull(
        Interpreter.compiledLambda("compiled_lambda_test_other", 3, 123),
      );
    });

    it("unknown index", () => {
      assert.isNull(Interpreter.compiledLambda("compiled_lambda_test", 4, 123));
    });

    it("unknown old uniq", () => {
      assert.isNull(Interpreter.compiledLambda("compiled_lambda_test", 3, 124));
    });

    describe("lambda with a new uniq", () => {
      const newUniq = Type.bitstring("compiled_lambda1");

      beforeEach(() => {
        Interpreter.defineCompiledLambda(
          "compiled_lambda_test_new_uniq",
          "-f/1-fun-0-",
          2,
          3,
          123,
          lambda,
          newUniq,
        );
      });

      it("found by its new uniq, whatever the old uniq", () => {
        const entry = Interpreter.compiledLambda(
          "compiled_lambda_test_new_uniq",
          3,
          999,
          Type.bitstring("compiled_lambda1"),
        );

        assert.strictEqual(entry.lambda, lambda);
      });

      it("not found by its old uniq alone", () => {
        assert.isNull(
          Interpreter.compiledLambda("compiled_lambda_test_new_uniq", 3, 123),
        );
      });

      it("not found by another new uniq", () => {
        assert.isNull(
          Interpreter.compiledLambda(
            "compiled_lambda_test_new_uniq",
            3,
            123,
            Type.bitstring("compiled_lambda2"),
          ),
        );
      });
    });
  });

  describe("consOperator()", () => {
    it("constructs a proper list when the tail param is a proper non-empty list", () => {
      const head = Type.integer(1);
      const tail = Type.list([Type.integer(2), Type.integer(3)]);
      const result = Interpreter.consOperator(head, tail);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("constructs a proper list when the tail param is an empty list", () => {
      const head = Type.integer(1);
      const tail = Type.list();
      const result = Interpreter.consOperator(head, tail);
      const expected = Type.list([Type.integer(1)]);

      assert.deepStrictEqual(result, expected);
    });

    it("constructs an improper list when the tail param is not a list", () => {
      const head = Type.integer(1);
      const tail = Type.atom("abc");
      const result = Interpreter.consOperator(head, tail);
      const expected = Type.improperList([Type.integer(1), Type.atom("abc")]);

      assert.deepStrictEqual(result, expected);
    });

    it("constructs an improper list when the tail param is an improper list", () => {
      const head = Type.integer(1);
      const tail = Type.improperList([Type.integer(2), Type.integer(3)]);
      const result = Interpreter.consOperator(head, tail);

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("constructs an improper list when the tail param is a nested cons with a non-list tail", () => {
      const result = Interpreter.consOperator(
        Type.integer(1),
        Interpreter.consOperator(Type.integer(2), Type.integer(3)),
      );

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("createNativeRecord()", () => {
    const createNativeRecord = Interpreter.createNativeRecord;

    const entry = Interpreter.defineNativeRecord(
      "create_native_record_test",
      "point",
      true,
      [Type.atom("x"), Type.atom("y")],
      [Type.integer(0), undefined],
    );

    Interpreter.defineNativeRecord(
      "create_native_record_test",
      "hidden",
      false,
      [Type.atom("x")],
      [undefined],
    );

    const create = (name, external, fieldNames, values, raise = true) =>
      createNativeRecord(
        "create_native_record_test",
        name,
        external,
        fieldNames,
        values,
        raise,
      );

    it("sets the given fields in declaration order", () => {
      const result = create(
        "point",
        false,
        ["y", "x"],
        [Type.integer(2), Type.integer(1)],
      );

      assert.deepStrictEqual(Type.nativeRecordValues(result), [
        Type.integer(1),
        Type.integer(2),
      ]);
    });

    it("uses the default of a field not given", () => {
      const result = create("point", false, ["y"], [Type.integer(2)]);

      assert.deepStrictEqual(Type.nativeRecordValues(result), [
        Type.integer(0),
        Type.integer(2),
      ]);
    });

    it("shares the entry's definition", () => {
      const result = create("point", false, ["y"], [Type.integer(2)]);

      assert.strictEqual(
        Type.nativeRecordDefinitionOf(result),
        entry.definition,
      );
    });

    it("doesn't change the entry's defaults", () => {
      create("point", false, ["x", "y"], [Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(entry.defaults, [Type.integer(0), undefined]);
    });

    it("local create of an unexported record", () => {
      const result = create("hidden", false, ["x"], [Type.integer(1)]);
      assert.deepStrictEqual(Type.nativeRecordValues(result), [
        Type.integer(1),
      ]);
    });

    it("external create of an exported record", () => {
      const result = create("point", true, ["y"], [Type.integer(2)]);
      assert.strictEqual(
        Type.nativeRecordDefinitionOf(result),
        entry.definition,
      );
    });

    it("external create of an unexported record raises badrecord", () => {
      assertBoxedError(
        () => create("hidden", true, ["x"], [Type.integer(1)]),
        "ErlangError",
        "Erlang error: {:badrecord, {:create_native_record_test, :hidden}}",
      );
    });

    it("external create of a record not registered raises badrecord", () => {
      assertBoxedError(
        () => create("absent", true, ["x"], [Type.integer(1)]),
        "ErlangError",
        "Erlang error: {:badrecord, {:create_native_record_test, :absent}}",
      );
    });

    it("external create checks the export before the fields", () => {
      assertBoxedError(
        () => create("hidden", true, ["z"], [Type.integer(1)]),
        "ErlangError",
        "Erlang error: {:badrecord, {:create_native_record_test, :hidden}}",
      );
    });

    it("field the definition lacks raises badfield", () => {
      assertBoxedError(
        () =>
          create(
            "point",
            false,
            ["y", "z"],
            [Type.integer(2), Type.integer(3)],
          ),
        "ErlangError",
        "Erlang error: {:badfield, {{:create_native_record_test, :point}, :z}}",
      );
    });

    it("field with neither a given value nor a default raises novalue", () => {
      assertBoxedError(
        () => create("point", false, ["x"], [Type.integer(1)]),
        "ErlangError",
        "Erlang error: {:novalue, {{:create_native_record_test, :point}, :y}}",
      );
    });

    it("badfield wins over novalue", () => {
      assertBoxedError(
        () => create("point", false, ["z"], [Type.integer(1)]),
        "ErlangError",
        "Erlang error: {:badfield, {{:create_native_record_test, :point}, :z}}",
      );
    });

    it("external create of an unexported record returns undefined when not raising", () => {
      assert.isUndefined(
        create("hidden", true, ["x"], [Type.integer(1)], false),
      );
    });

    it("external create of a record not registered returns undefined when not raising", () => {
      assert.isUndefined(
        create("absent", true, ["x"], [Type.integer(1)], false),
      );
    });

    it("field the definition lacks returns undefined when not raising", () => {
      assert.isUndefined(
        create(
          "point",
          false,
          ["y", "z"],
          [Type.integer(2), Type.integer(3)],
          false,
        ),
      );
    });

    it("field with neither a given value nor a default returns undefined when not raising", () => {
      assert.isUndefined(
        create("point", false, ["x"], [Type.integer(1)], false),
      );
    });
  });

  describe("currentNoWaitPlace()", () => {
    it("gives the text of the place the running code is in", () => {
      const result = Interpreter.withNoWaitPlace(
        () => "my place",
        () => Interpreter.currentNoWaitPlace(),
      );

      assert.equal(result, "my place");
    });

    it("gives null when the running code is in none", () => {
      assert.isNull(Interpreter.currentNoWaitPlace());
    });
  });

  describe("define functions register the function's name as an atom", () => {
    const fun = () => null;

    const defineCalls = {
      defineAsyncErlangFunction: ["aaa_bbb", "my_fun", 1, fun],
      defineErlangFunction: ["aaa_bbb", "my_fun", 1, fun, false],
      defineErlangFunctionCopy: ["aaa_bbb", "my_fun", 1, fun, false],
      defineManuallyPortedFunction: ["Aaa.Bbb", "my_fun/1", "private", fun],
      defineNotImplementedErlangFunction: ["aaa_bbb", "my_fun", 1],
      definePausableFunction: ["aaa_bbb", "my_fun", 1, fun, false],
      defineWaitingPort: ["aaa_bbb", "my_fun", 1, fun],
    };

    afterEach(() => {
      sinon.restore();
      delete globalThis.Elixir_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Bbb;
    });

    for (const [name, args] of Object.entries(defineCalls)) {
      it(`${name}()`, () => {
        const atom = sinon.spy(Type, "atom");

        Interpreter[name](...args);

        sinon.assert.calledWithExactly(atom, "my_fun");
      });
    }
  });

  describe("defineAsyncErlangFunction()", () => {
    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_a", 1, () =>
        Type.atom("sync"),
      );

      Interpreter.defineAsyncErlangFunction(
        "aaa_bbb",
        "my_fun_a",
        1,
        async () => Type.atom("async"),
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      delete globalThis.Erlang_Ddd;
    });

    it("initiates the module global var if it is not initiated yet", () => {
      assert.isUndefined(globalThis.Erlang_Ddd);

      Interpreter.defineAsyncErlangFunction("ddd", "my_fun_d", 3, async () =>
        Type.atom("ok"),
      );

      assert.isDefined(globalThis.Erlang_Ddd);
      assert.isDefined(globalThis.Erlang_Ddd["my_fun_d@async/3"]);
    });

    it("defines the function under the async key, next to the port", async () => {
      const result = await globalThis.Erlang_Aaa_Bbb["my_fun_a@async/1"](
        Type.integer(1),
      );

      assert.deepStrictEqual(result, Type.atom("async"));

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb["my_fun_a/1"](Type.integer(1)),
        Type.atom("sync"),
      );
    });

    it("doesn't export the function", () => {
      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb.__exports__,
        new Set(["my_fun_a/1"]),
      );
    });

    describe("frame tracking", () => {
      beforeEach(() => {
        CallStack.reset();
        globalThis.Hologram.config = {stacktraces: true};
      });

      afterEach(() => {
        globalThis.Hologram.config = {stacktraces: false};
      });

      it("pushes the port's frame until the function's promise settles", async () => {
        let framesDuringCall;

        Interpreter.defineAsyncErlangFunction(
          "aaa_bbb",
          "my_fun_b",
          2,
          async () => {
            await Promise.resolve();
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        await globalThis.Erlang_Aaa_Bbb["my_fun_b@async/2"](
          Type.integer(1),
          Type.integer(2),
        );

        assert.deepStrictEqual(framesDuringCall, [
          {
            module: "aaa_bbb",
            moduleIsAtom: true,
            function: "my_fun_b",
            arityOrArgs: 2,
            file: null,
            line: null,
            errorInfo: null,
            hidden: false,
            site: 0,
          },
        ]);

        assert.deepStrictEqual(CallStack.snapshot(), []);
      });
    });
  });

  describe("defineCompiledLambda()", () => {
    const define = (index, oldUniq, lambda) =>
      Interpreter.defineCompiledLambda(
        "define_compiled_lambda_test",
        "-f/1-fun-0-",
        1,
        index,
        oldUniq,
        lambda,
      );

    const registered = (index, oldUniq) =>
      Interpreter.compiledLambda("define_compiled_lambda_test", index, oldUniq)
        .lambda;

    it("defining a lambda again replaces it", () => {
      const lambda = () => Type.atom("new");

      define(0, 1, () => Type.atom("old"));
      define(0, 1, lambda);

      assert.strictEqual(registered(0, 1), lambda);
    });

    it("keeps the lambdas of one module and of its versions separate", () => {
      const lambda1 = () => Type.atom("a");
      const lambda2 = () => Type.atom("b");
      const lambda3 = () => Type.atom("c");

      define(1, 1, lambda1);
      define(2, 1, lambda2);
      define(1, 2, lambda3);

      assert.strictEqual(registered(1, 1), lambda1);
      assert.strictEqual(registered(2, 1), lambda2);
      assert.strictEqual(registered(1, 2), lambda3);
    });

    it("returns the entry it registers", () => {
      const lambda = () => Type.atom("a");

      const entry = Interpreter.defineCompiledLambda(
        "define_compiled_lambda_test",
        "-f/1-fun-0-",
        3,
        6,
        1,
        lambda,
      );

      assert.deepStrictEqual(entry, {
        module: Type.atom("define_compiled_lambda_test"),
        name: "-f/1-fun-0-",
        totalArity: 3,
        index: 6,
        oldUniq: 1,
        lambda: lambda,
        newUniq: null,
      });

      assert.strictEqual(
        entry,
        Interpreter.compiledLambda("define_compiled_lambda_test", 6, 1),
      );
    });

    it("stores the new uniq", () => {
      const newUniq = Type.bitstring("0123456789abcdef");

      Interpreter.defineCompiledLambda(
        "define_compiled_lambda_test",
        "-f/1-fun-0-",
        1,
        5,
        1,
        () => Type.atom("a"),
        newUniq,
      );

      const entry = Interpreter.compiledLambda(
        "define_compiled_lambda_test",
        5,
        1,
        newUniq,
      );

      assert.strictEqual(entry.newUniq, newUniq);
    });
  });

  describe("defineErlangFunction()", () => {
    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_a", 2, () =>
        Type.atom("expr_a"),
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("initiates the module global var if it is not initiated yet", () => {
      Interpreter.defineErlangFunction("ddd", "my_fun_d", 3, []);

      assert.isDefined(globalThis.Erlang_Ddd);
      assert.isDefined(globalThis.Erlang_Ddd["my_fun_d/3"]);

      // cleanup
      delete globalThis.Erlang_Ddd;
    });

    it("appends to the module global var if it is already initiated", () => {
      globalThis.Erlang_Eee = {
        __exModule__: Type.atom("eee"),
        __exports__: new Set(),
        __jsName__: "Erlang_Eee",
        "dummy/1": "dummy_body",
      };

      Interpreter.defineErlangFunction("eee", "my_fun_e", 1, []);

      assert.isDefined(globalThis.Erlang_Eee);
      assert.isDefined(globalThis.Erlang_Eee["my_fun_e/1"]);
      assert.equal(globalThis.Erlang_Eee["dummy/1"], "dummy_body");

      // cleanup
      delete globalThis.Erlang_Eee;
    });

    it("defines function", () => {
      const result = globalThis.Erlang_Aaa_Bbb["my_fun_a/2"](Type.integer(1));
      assert.deepStrictEqual(result, Type.atom("expr_a"));
    });

    it("returns the registered wrapper", () => {
      const result = Interpreter.defineErlangFunction(
        "aaa_bbb",
        "my_fun_c",
        0,
        () => Type.atom("expr_c"),
      );

      assert.strictEqual(result, globalThis.Erlang_Aaa_Bbb["my_fun_c/0"]);
    });

    it("adds the function to the exports by default", () => {
      assert.isTrue(globalThis.Erlang_Aaa_Bbb.__exports__.has("my_fun_a/2"));
    });

    it("returns a local function's wrapper without putting it on the module proxy", () => {
      const wrapper = Interpreter.defineErlangFunction(
        "aaa_bbb",
        "my_fun_c",
        0,
        () => Type.atom("expr_c"),
        false,
      );

      assert.deepStrictEqual(wrapper(), Type.atom("expr_c"));
      assert.isFalse(globalThis.Erlang_Aaa_Bbb.__exports__.has("my_fun_c/0"));

      assertBoxedError(
        () => globalThis.Erlang_Aaa_Bbb["my_fun_c/0"](),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.atom("aaa_bbb"), "my_fun_c", 0),
      );
    });

    it("initiates the module global var for a local function", () => {
      Interpreter.defineErlangFunction("fff", "my_fun_f", 0, () => null, false);

      assert.isDefined(globalThis.Erlang_Fff);

      // cleanup
      delete globalThis.Erlang_Fff;
    });

    describe("frame tracking", () => {
      beforeEach(() => {
        CallStack.reset();
        globalThis.Hologram.config = {stacktraces: true};
      });

      afterEach(() => {
        globalThis.Hologram.config = {stacktraces: false};
      });

      it("pushes the function's frame for the duration of the call", () => {
        let framesDuringCall;

        Interpreter.defineErlangFunction("aaa_bbb", "my_fun_b", 2, () => {
          framesDuringCall = CallStack.snapshot();
          return Type.atom("ok");
        });

        globalThis.Erlang_Aaa_Bbb["my_fun_b/2"](
          Type.integer(1),
          Type.integer(2),
        );

        assert.deepStrictEqual(framesDuringCall, [
          {
            module: "aaa_bbb",
            moduleIsAtom: true,
            function: "my_fun_b",
            arityOrArgs: 2,
            file: null,
            line: null,
            errorInfo: null,
            hidden: false,
            site: 0,
          },
        ]);

        assert.deepStrictEqual(CallStack.snapshot(), []);
      });

      it("tracks the frame of a local function's wrapper", () => {
        let framesDuringCall;

        const wrapper = Interpreter.defineErlangFunction(
          "aaa_bbb",
          "my_fun_h",
          0,
          () => {
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
          false,
        );

        wrapper();

        assert.deepStrictEqual(framesDuringCall, [
          {
            module: "aaa_bbb",
            moduleIsAtom: true,
            function: "my_fun_h",
            arityOrArgs: 0,
            file: null,
            line: null,
            errorInfo: null,
            hidden: false,
            site: 0,
          },
        ]);

        assert.deepStrictEqual(CallStack.snapshot(), []);
      });
    });

    describe("waiting copy defined in a script", () => {
      const defineCopy = () =>
        Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun_i", 0, () =>
          Type.atom("copy"),
        );

      const definePlain = () =>
        Interpreter.defineErlangFunction("aaa_bbb", "my_fun_i", 0, () =>
          Type.atom("plain"),
        );

      afterEach(() => {
        Interpreter.definingScriptDigest = null;
      });

      it("is dropped once a live reload released every script that defined it", () => {
        Interpreter.definingScriptDigest = "erlang_page_a_digest";
        definePlain();
        defineCopy();

        Interpreter.releaseScriptCopies("erlang_page_a_digest");

        Interpreter.definingScriptDigest = "erlang_page_b_digest";
        definePlain();

        assert.isFalse("my_fun_i@async/0" in globalThis.Erlang_Aaa_Bbb);
      });

      it("is defined again by a script after being dropped", () => {
        Interpreter.definingScriptDigest = "erlang_page_c_digest";
        defineCopy();

        Interpreter.releaseScriptCopies("erlang_page_c_digest");
        definePlain();

        Interpreter.definingScriptDigest = "erlang_page_d_digest";
        defineCopy();

        Interpreter.definingScriptDigest = "erlang_page_e_digest";
        definePlain();

        assert.deepStrictEqual(
          globalThis.Erlang_Aaa_Bbb["my_fun_i@async/0"](),
          Type.atom("copy"),
        );
      });

      it("is kept while a script that defined it isn't released", () => {
        Interpreter.definingScriptDigest = "erlang_page_f_digest";
        defineCopy();

        Interpreter.definingScriptDigest = "erlang_page_g_digest";
        defineCopy();

        Interpreter.releaseScriptCopies("erlang_page_g_digest");

        Interpreter.definingScriptDigest = "erlang_page_h_digest";
        definePlain();

        assert.deepStrictEqual(
          globalThis.Erlang_Aaa_Bbb["my_fun_i@async/0"](),
          Type.atom("copy"),
        );
      });

      it("is kept when defined outside a script", () => {
        defineCopy();
        definePlain();

        assert.deepStrictEqual(
          globalThis.Erlang_Aaa_Bbb["my_fun_i@async/0"](),
          Type.atom("copy"),
        );
      });

      describe("defined by a script that's defined again after another build's script", () => {
        const defineCopy = (result) =>
          Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun_j", 0, () =>
            Type.atom(result),
          );

        const definePlain = (result) =>
          Interpreter.defineErlangFunction("aaa_bbb", "my_fun_j", 0, () =>
            Type.atom(result),
          );

        const callPlain = () => globalThis.Erlang_Aaa_Bbb["my_fun_j/0"]();
        const callWaiting = () =>
          globalThis.Erlang_Aaa_Bbb["my_fun_j@async/0"]();

        it("is protected again once its script is held", () => {
          Interpreter.definingScriptDigest = "erlang_rerun_held_digest";
          defineCopy("copy");

          Interpreter.releaseScriptCopies("erlang_rerun_held_digest");
          Interpreter.holdScriptCopies("erlang_rerun_held_digest");

          Interpreter.definingScriptDigest = "erlang_rerun_other_digest";
          definePlain("plain");

          assert.deepStrictEqual(callWaiting(), Type.atom("copy"));
        });

        it("replaces the other build's copy, with its function", () => {
          const defineOld = () => {
            Interpreter.definingScriptDigest = "erlang_rerun_old_1_digest";
            definePlain("old plain");
            defineCopy("old copy");
          };

          defineOld();
          Interpreter.releaseScriptCopies("erlang_rerun_old_1_digest");

          Interpreter.definingScriptDigest = "erlang_rerun_new_1_digest";
          definePlain("new plain");
          defineCopy("new copy");

          assert.deepStrictEqual(callPlain(), Type.atom("new plain"));
          assert.deepStrictEqual(callWaiting(), Type.atom("new copy"));

          Interpreter.releaseScriptCopies("erlang_rerun_new_1_digest");
          Interpreter.holdScriptCopies("erlang_rerun_old_1_digest");
          defineOld();

          assert.deepStrictEqual(callPlain(), Type.atom("old plain"));
          assert.deepStrictEqual(callWaiting(), Type.atom("old copy"));
        });

        it("is gone when only the other build's script defined one", () => {
          const defineOld = () => {
            Interpreter.definingScriptDigest = "erlang_rerun_old_2_digest";
            definePlain("old plain");
          };

          defineOld();
          Interpreter.releaseScriptCopies("erlang_rerun_old_2_digest");

          Interpreter.definingScriptDigest = "erlang_rerun_new_2_digest";
          definePlain("new plain");
          defineCopy("new copy");

          Interpreter.releaseScriptCopies("erlang_rerun_new_2_digest");
          Interpreter.holdScriptCopies("erlang_rerun_old_2_digest");
          defineOld();

          assert.deepStrictEqual(callPlain(), Type.atom("old plain"));
          assert.isFalse("my_fun_j@async/0" in globalThis.Erlang_Aaa_Bbb);
        });
      });
    });

    it("keeps an async twin no script defined", async () => {
      Interpreter.defineAsyncErlangFunction(
        "aaa_bbb",
        "my_fun_a",
        2,
        async () => Type.atom("async"),
      );

      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_a", 2, () =>
        Type.atom("expr_a"),
      );

      assert.deepStrictEqual(
        await globalThis.Erlang_Aaa_Bbb["my_fun_a@async/2"](),
        Type.atom("async"),
      );
    });

    describe("function of an Elixir module", () => {
      afterEach(() => {
        Interpreter.definingScriptDigest = null;
        delete globalThis.Elixir_Aaa_Bbb;
      });

      it("is registered under the async key, which isn't exported", () => {
        Interpreter.defineErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("plain"),
          true,
        );

        assert.isDefined(globalThis.Elixir_Aaa_Bbb["my_fun_a/2"]);

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );

        assert.deepStrictEqual(
          globalThis.Elixir_Aaa_Bbb.__exports__,
          new Set(["my_fun_a/2"]),
        );
      });

      it("doesn't register a local function under the async key", () => {
        Interpreter.defineErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("plain"),
          false,
        );

        assert.isFalse("my_fun_a@async/2" in globalThis.Elixir_Aaa_Bbb);
      });

      it("doesn't replace a waiting copy whose script isn't released", () => {
        Interpreter.definingScriptDigest = "compiled_page_a_digest";

        const copy = Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.definingScriptDigest = "compiled_page_b_digest";
        Interpreter.defineErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("plain"),
          true,
        );

        assert.strictEqual(globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"], copy);
      });

      it("replaces a waiting copy whose script is released", () => {
        Interpreter.definingScriptDigest = "compiled_page_c_digest";

        Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.releaseScriptCopies("compiled_page_c_digest");

        Interpreter.definingScriptDigest = "compiled_page_d_digest";
        Interpreter.defineErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("plain"),
          true,
        );

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );
      });

      describe("waiting copy defined before", () => {
        const defineCopy = () =>
          Interpreter.defineErlangFunctionCopy(
            "Elixir.Aaa.Bbb",
            "my_fun_b",
            0,
            () => Type.atom("copy"),
          );

        const definePlain = () =>
          Interpreter.defineErlangFunction(
            "Elixir.Aaa.Bbb",
            "my_fun_b",
            0,
            () => Type.atom("plain"),
          );

        const callWaiting = () =>
          globalThis.Elixir_Aaa_Bbb["my_fun_b@async/0"]();

        it("is kept when defined outside a script", () => {
          defineCopy();
          definePlain();

          assert.deepStrictEqual(callWaiting(), Type.atom("copy"));
        });

        it("is kept when a live reload released another script", () => {
          Interpreter.definingScriptDigest = "compiled_page_e_digest";
          defineCopy();

          Interpreter.releaseScriptCopies("compiled_page_f_digest");
          definePlain();

          assert.deepStrictEqual(callWaiting(), Type.atom("copy"));
        });

        it("is kept until every script that defined it is released", () => {
          Interpreter.definingScriptDigest = "compiled_page_g_digest";
          defineCopy();

          Interpreter.definingScriptDigest = "compiled_page_h_digest";
          defineCopy();

          Interpreter.releaseScriptCopies("compiled_page_h_digest");

          Interpreter.definingScriptDigest = "compiled_page_i_digest";
          definePlain();

          assert.deepStrictEqual(callWaiting(), Type.atom("copy"));

          Interpreter.releaseScriptCopies("compiled_page_g_digest");
          definePlain();

          assert.deepStrictEqual(callWaiting(), Type.atom("plain"));
        });
      });

      describe("defined by a script that's defined again after another build's script", () => {
        const defineCopy = (result) =>
          Interpreter.defineErlangFunctionCopy(
            "Elixir.Aaa.Bbb",
            "my_fun_c",
            0,
            () => Type.atom(result),
          );

        const definePlain = (result) =>
          Interpreter.defineErlangFunction(
            "Elixir.Aaa.Bbb",
            "my_fun_c",
            0,
            () => Type.atom(result),
          );

        const callPlain = () => globalThis.Elixir_Aaa_Bbb["my_fun_c/0"]();
        const callWaiting = () =>
          globalThis.Elixir_Aaa_Bbb["my_fun_c@async/0"]();

        it("is protected again once its script is held", () => {
          Interpreter.definingScriptDigest = "compiled_rerun_held_digest";
          defineCopy("copy");

          Interpreter.releaseScriptCopies("compiled_rerun_held_digest");
          Interpreter.holdScriptCopies("compiled_rerun_held_digest");

          Interpreter.definingScriptDigest = "compiled_rerun_other_digest";
          definePlain("plain");

          assert.deepStrictEqual(callWaiting(), Type.atom("copy"));
        });

        it("replaces the other build's copy, with its function", () => {
          const defineOld = () => {
            Interpreter.definingScriptDigest = "compiled_rerun_old_1_digest";
            definePlain("old plain");
            defineCopy("old copy");
          };

          defineOld();
          Interpreter.releaseScriptCopies("compiled_rerun_old_1_digest");

          Interpreter.definingScriptDigest = "compiled_rerun_new_1_digest";
          definePlain("new plain");
          defineCopy("new copy");

          assert.deepStrictEqual(callPlain(), Type.atom("new plain"));
          assert.deepStrictEqual(callWaiting(), Type.atom("new copy"));

          Interpreter.releaseScriptCopies("compiled_rerun_new_1_digest");
          Interpreter.holdScriptCopies("compiled_rerun_old_1_digest");
          defineOld();

          assert.deepStrictEqual(callPlain(), Type.atom("old plain"));
          assert.deepStrictEqual(callWaiting(), Type.atom("old copy"));
        });

        it("is gone when only the other build's script defined one", () => {
          const defineOld = () => {
            Interpreter.definingScriptDigest = "compiled_rerun_old_2_digest";
            definePlain("old plain");
          };

          defineOld();
          Interpreter.releaseScriptCopies("compiled_rerun_old_2_digest");

          Interpreter.definingScriptDigest = "compiled_rerun_new_2_digest";
          definePlain("new plain");
          defineCopy("new copy");

          Interpreter.releaseScriptCopies("compiled_rerun_new_2_digest");
          Interpreter.holdScriptCopies("compiled_rerun_old_2_digest");
          defineOld();

          assert.deepStrictEqual(callPlain(), Type.atom("old plain"));
          assert.deepStrictEqual(callWaiting(), Type.atom("old plain"));
        });
      });
    });

    it("doesn't register a function of an Erlang module under the async key", () => {
      Interpreter.defineErlangFunction(
        "aaa_bbb",
        "my_fun_a",
        2,
        () => Type.atom("plain"),
        true,
      );

      assert.isFalse("my_fun_a@async/2" in globalThis.Erlang_Aaa_Bbb);
    });
  });

  describe("defineErlangFunctionCopy()", () => {
    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_a", 1, () =>
        Type.atom("plain"),
      );

      Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun_a", 1, async () =>
        Type.atom("copy"),
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      delete globalThis.Erlang_Ddd;
    });

    it("initiates the module global var if it is not initiated yet", () => {
      assert.isUndefined(globalThis.Erlang_Ddd);

      Interpreter.defineErlangFunctionCopy("ddd", "my_fun_d", 3, async () =>
        Type.atom("ok"),
      );

      assert.isDefined(globalThis.Erlang_Ddd);
      assert.isDefined(globalThis.Erlang_Ddd["my_fun_d@async/3"]);
    });

    it("defines the copy under the async key, next to the function", async () => {
      assert.deepStrictEqual(
        await globalThis.Erlang_Aaa_Bbb["my_fun_a@async/1"](Type.integer(1)),
        Type.atom("copy"),
      );

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb["my_fun_a/1"](Type.integer(1)),
        Type.atom("plain"),
      );
    });

    it("returns the registered wrapper", () => {
      const result = Interpreter.defineErlangFunctionCopy(
        "aaa_bbb",
        "my_fun_b",
        0,
        async () => Type.atom("copy"),
      );

      assert.strictEqual(result, globalThis.Erlang_Aaa_Bbb["my_fun_b@async/0"]);
    });

    it("doesn't export the copy", () => {
      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb.__exports__,
        new Set(["my_fun_a/1"]),
      );
    });

    it("returns a local copy's wrapper without putting it on the module proxy", async () => {
      const wrapper = Interpreter.defineErlangFunctionCopy(
        "aaa_bbb",
        "my_fun_c",
        0,
        async () => Type.atom("copy"),
        false,
      );

      assert.deepStrictEqual(await wrapper(), Type.atom("copy"));
      assert.isFalse("my_fun_c@async/0" in globalThis.Erlang_Aaa_Bbb);
      assert.isFalse(globalThis.Erlang_Aaa_Bbb.__exports__.has("my_fun_c/0"));
    });

    it("pushes the function's own frame until the copy's promise settles", async () => {
      CallStack.reset();
      globalThis.Hologram.config = {stacktraces: true};

      let framesDuringCall;

      Interpreter.defineErlangFunctionCopy(
        "aaa_bbb",
        "my_fun_e",
        2,
        async () => {
          await Promise.resolve();
          framesDuringCall = CallStack.snapshot();
          return Type.atom("ok");
        },
      );

      try {
        await globalThis.Erlang_Aaa_Bbb["my_fun_e@async/2"](
          Type.integer(1),
          Type.integer(2),
        );

        assert.deepStrictEqual(framesDuringCall, [
          {
            module: "aaa_bbb",
            moduleIsAtom: true,
            function: "my_fun_e",
            arityOrArgs: 2,
            file: null,
            line: null,
            errorInfo: null,
            hidden: false,
            site: 0,
          },
        ]);

        assert.deepStrictEqual(CallStack.snapshot(), []);
      } finally {
        globalThis.Hologram.config = {stacktraces: false};
        CallStack.reset();
      }
    });
  });

  describe("defineFunctionClauseHeads()", () => {
    const clauseHeads = [
      {
        params: (_context) => [Type.variablePattern("module_0")],
        guards: [(_context) => Type.boolean(true)],
        blame: {params: ["module"], guards: [{source: "is_atom(module)"}]},
      },
    ];

    it("registers the clause heads under the function's identity", () => {
      Interpreter.defineFunctionClauseHeads(
        "MyModuleExName",
        "my_fun",
        1,
        "public",
        clauseHeads,
      );

      assert.deepStrictEqual(
        Interpreter.functionClauseHeads("MyModuleExName", "my_fun", 1),
        {visibility: "public", clauses: clauseHeads},
      );
    });

    it("registers each arity separately", () => {
      Interpreter.defineFunctionClauseHeads(
        "MyModuleExName",
        "my_other_fun",
        2,
        "private",
        clauseHeads,
      );

      assert.isNull(
        Interpreter.functionClauseHeads("MyModuleExName", "my_other_fun", 1),
      );

      assert.deepStrictEqual(
        Interpreter.functionClauseHeads("MyModuleExName", "my_other_fun", 2),
        {visibility: "private", clauses: clauseHeads},
      );
    });
  });

  describe("defineManuallyPortedFunction()", () => {
    beforeEach(() => delete globalThis.Elixir_MyModuleExName);

    it("initializes function's module proxy if it hasn't been initialized", () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "my_defined_fun/3 result",
      );

      assertBoxedError(
        () =>
          globalThis.Elixir_MyModuleExName["my_undefined_fun/3"](
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(
          Type.alias("MyModuleExName"),
          "my_undefined_fun",
          3,
        ),
      );
    });

    it("makes the function available through its module proxy", () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "my_defined_fun/3 result",
      );

      assert.equal(
        globalThis.Elixir_MyModuleExName["my_defined_fun/3"](),
        "my_defined_fun/3 result",
      );
    });

    it("registers the function under its async key too", () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "my_defined_fun/3 result",
      );

      assert.equal(
        globalThis.Elixir_MyModuleExName["my_defined_fun@async/3"](),
        "my_defined_fun/3 result",
      );

      assert.isFalse(
        globalThis.Elixir_MyModuleExName.__exports__.has(
          "my_defined_fun@async/3",
        ),
      );
    });

    it("registers the waiting version under the async key when there is one", async () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "plain result",
        async () => "waiting result",
      );

      const proxy = globalThis.Elixir_MyModuleExName;

      assert.equal(proxy["my_defined_fun/3"](), "plain result");
      assert.equal(await proxy["my_defined_fun@async/3"](), "waiting result");
      assert.deepStrictEqual(proxy.__exports__, new Set(["my_defined_fun/3"]));
    });

    it("keeps the other functions of the module", () => {
      const define = (functionArityStr) =>
        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          functionArityStr,
          "public",
          () => `${functionArityStr} result`,
        );

      define("my_defined_fun/3");
      define("my_other_fun/0");

      assert.equal(
        globalThis.Elixir_MyModuleExName["my_defined_fun/3"](),
        "my_defined_fun/3 result",
      );
    });

    it("replaces the function under both keys when defined again", () => {
      for (const result of ["first", "second"]) {
        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/3",
          "public",
          () => result,
        );
      }

      assert.equal(
        globalThis.Elixir_MyModuleExName["my_defined_fun/3"](),
        "second",
      );

      assert.equal(
        globalThis.Elixir_MyModuleExName["my_defined_fun@async/3"](),
        "second",
      );
    });

    it("keeps a copy defined before", async () => {
      Interpreter.defineErlangFunctionCopy(
        "Elixir.MyModuleExName",
        "my_defined_fun",
        3,
        async () => Type.atom("copy"),
      );

      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "my_defined_fun/3 result",
      );

      assert.deepStrictEqual(
        await globalThis.Elixir_MyModuleExName["my_defined_fun@async/3"](
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
        ),
        Type.atom("copy"),
      );
    });

    it("adds the function to the list of module exports if it is public", () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "public",
        () => "my_defined_fun/3 result",
      );

      assert.deepStrictEqual(
        globalThis.Elixir_MyModuleExName.__exports__,
        new Set(["my_defined_fun/3"]),
      );
    });

    it("doesn't add the function to the list of module exports if it is private", () => {
      Interpreter.defineManuallyPortedFunction(
        "MyModuleExName",
        "my_defined_fun/3",
        "private",
        () => "my_defined_fun/3 result",
      );

      assert.deepStrictEqual(
        globalThis.Elixir_MyModuleExName.__exports__,
        new Set([]),
      );
    });

    describe("frame tracking", () => {
      const frame = {
        module: "MyModuleExName",
        moduleIsAtom: false,
        function: "my_defined_fun",
        arityOrArgs: 0,
        file: null,
        line: null,
        errorInfo: null,
        site: 0,
      };

      // The frame as the wrapper pushes it, still live on the call stack.
      const liveFrame = {...frame, hidden: false};

      beforeEach(() => {
        CallStack.reset();
        globalThis.Hologram.config = {stacktraces: true};
      });

      afterEach(() => {
        globalThis.Hologram.config = {stacktraces: false};
      });

      it("pushes the function's frame for the duration of the call", () => {
        let framesDuringCall;

        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/3",
          "public",
          () => {
            framesDuringCall = CallStack.snapshot();
            return "my_defined_fun/3 result";
          },
        );

        globalThis.Elixir_MyModuleExName["my_defined_fun/3"]();

        assert.deepStrictEqual(framesDuringCall, [
          {
            module: "MyModuleExName",
            moduleIsAtom: false,
            function: "my_defined_fun",
            arityOrArgs: 3,
            file: null,
            line: null,
            errorInfo: null,
            hidden: false,
            site: 0,
          },
        ]);

        assert.deepStrictEqual(CallStack.snapshot(), []);
      });

      it("pops the frame when the function raises, and the error has it", () => {
        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/0",
          "public",
          () => Interpreter.raiseArgumentError("my message"),
        );

        let error;

        try {
          globalThis.Elixir_MyModuleExName["my_defined_fun/0"]();
        } catch (thrownError) {
          error = thrownError;
        }

        assert.instanceOf(error, HologramBoxedError);
        assert.deepStrictEqual(error.stacktrace, [frame]);
        assert.deepStrictEqual(CallStack.snapshot(), []);
      });

      it("keeps the frame until the promise of an async function settles", async () => {
        let framesAfterAwait;

        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/0",
          "public",
          async () => {
            await Promise.resolve();
            framesAfterAwait = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        const resultPromise =
          globalThis.Elixir_MyModuleExName["my_defined_fun/0"]();

        assert.deepStrictEqual(CallStack.snapshot(), [liveFrame]);

        assert.deepStrictEqual(await resultPromise, Type.atom("ok"));

        assert.deepStrictEqual(framesAfterAwait, [liveFrame]);
        assert.deepStrictEqual(CallStack.snapshot(), []);
      });

      it("keeps the function's own frame until the waiting version settles", async () => {
        let framesAfterAwait;

        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/0",
          "public",
          () => Type.atom("plain"),
          async () => {
            await Promise.resolve();
            framesAfterAwait = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        const resultPromise =
          globalThis.Elixir_MyModuleExName["my_defined_fun@async/0"]();

        assert.deepStrictEqual(CallStack.snapshot(), [liveFrame]);

        assert.deepStrictEqual(await resultPromise, Type.atom("ok"));

        assert.deepStrictEqual(framesAfterAwait, [liveFrame]);
        assert.deepStrictEqual(CallStack.snapshot(), []);
      });

      it("doesn't track frames when client stacktraces are disabled", () => {
        globalThis.Hologram.config = {stacktraces: false};

        let framesDuringCall;

        Interpreter.defineManuallyPortedFunction(
          "MyModuleExName",
          "my_defined_fun/0",
          "public",
          () => {
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        globalThis.Elixir_MyModuleExName["my_defined_fun/0"]();

        assert.deepStrictEqual(framesDuringCall, []);
      });
    });
  });

  describe("defineModuleInfo()", () => {
    const attributes = Type.keywordList([
      [Type.atom("vsn"), Type.list([Type.integer(1)])],
    ]);

    const compile = Type.keywordList([
      [Type.atom("version"), Type.charlist("9.0")],
    ]);

    const md5 = Type.bitstring("0123456789abcdef");
    const buildTerms = () => [attributes, compile, md5];

    const fun = (name, arity) =>
      Type.tuple([Type.atom(name), Type.integer(arity)]);

    it("registers the module's info", () => {
      Interpreter.defineModuleInfo(
        "define_module_info_test_1",
        ["fun_c", 2, 1, "fun_a", 0, 0, "fun_b", 1, 1],
        ["fun_b", 1, "fun_a", 0],
        buildTerms,
      );

      assert.deepStrictEqual(
        Interpreter.moduleInfo("define_module_info_test_1"),
        {
          attributes,
          compile,
          exports: Type.list([fun("fun_c", 2), fun("fun_b", 1)]),
          functions: Type.list([
            fun("fun_c", 2),
            fun("fun_a", 0),
            fun("fun_b", 1),
          ]),
          md5,
          nifs: Type.list([fun("fun_b", 1), fun("fun_a", 0)]),
        },
      );
    });

    it("module without functions and NIFs", () => {
      Interpreter.defineModuleInfo(
        "define_module_info_test_2",
        [],
        [],
        buildTerms,
      );

      const info = Interpreter.moduleInfo("define_module_info_test_2");

      assert.deepStrictEqual(info.exports, Type.list());
      assert.deepStrictEqual(info.functions, Type.list());
      assert.deepStrictEqual(info.nifs, Type.list());
    });

    it("builds the terms once, when the info is first read", () => {
      const spy = sinon.spy(buildTerms);

      Interpreter.defineModuleInfo("define_module_info_test_3", [], [], spy);
      sinon.assert.notCalled(spy);

      Interpreter.moduleInfo("define_module_info_test_3");
      Interpreter.moduleInfo("define_module_info_test_3");
      sinon.assert.calledOnce(spy);
    });

    it("makes the function names atoms before the info is first read", () => {
      const names = ["module_info_exported_fun", "module_info_private_nif"];

      for (const name of names) {
        assert.isNull(Type.existingAtom(name));
      }

      Interpreter.defineModuleInfo(
        "define_module_info_test_5",
        [names[0], 2, 1, names[1], 0, 0],
        [names[1], 0],
        buildTerms,
      );

      for (const name of names) {
        assert.deepStrictEqual(Type.existingAtom(name), Type.atom(name));
      }
    });

    it("the same module can be defined again", () => {
      const define = () =>
        Interpreter.defineModuleInfo(
          "define_module_info_test_4",
          ["fun_a", 0, 1],
          [],
          buildTerms,
        );

      define();
      const info = Interpreter.moduleInfo("define_module_info_test_4");
      define();

      assert.deepStrictEqual(
        Interpreter.moduleInfo("define_module_info_test_4"),
        info,
      );
    });
  });

  describe("defineNativeRecord()", () => {
    const fieldNames = [Type.atom("x"), Type.atom("y")];
    const defaults = [Type.integer(0n), undefined];

    it("registers the entry and returns it", () => {
      const entry = Interpreter.defineNativeRecord(
        "define_native_record_test_1",
        "point",
        true,
        fieldNames,
        defaults,
      );

      assert.strictEqual(
        Interpreter.nativeRecordEntry("define_native_record_test_1", "point"),
        entry,
      );

      const record = Type.nativeRecord(entry.definition, [
        Type.integer(1n),
        Type.integer(2n),
      ]);

      assert.deepStrictEqual(
        Type.nativeRecordModule(record),
        Type.atom("define_native_record_test_1"),
      );

      assert.deepStrictEqual(Type.nativeRecordName(record), Type.atom("point"));
      assert.isTrue(Type.nativeRecordIsExported(record));
      assert.deepStrictEqual(Type.nativeRecordFieldNames(record), fieldNames);
      assert.deepStrictEqual(entry.defaults, defaults);
    });

    it("unexported record", () => {
      const entry = Interpreter.defineNativeRecord(
        "define_native_record_test_2",
        "point",
        false,
        fieldNames,
        defaults,
      );

      assert.isFalse(entry.definition.isExported);
    });

    it("record without fields", () => {
      const entry = Interpreter.defineNativeRecord(
        "define_native_record_test_3",
        "empty",
        true,
        [],
        [],
      );

      assert.deepStrictEqual(entry.definition.fieldNames, []);
      assert.deepStrictEqual(entry.defaults, []);
    });

    it("defining a record again replaces its entry", () => {
      Interpreter.defineNativeRecord(
        "define_native_record_test_4",
        "point",
        true,
        fieldNames,
        defaults,
      );

      const entry = Interpreter.defineNativeRecord(
        "define_native_record_test_4",
        "point",
        false,
        [Type.atom("z")],
        [undefined],
      );

      assert.strictEqual(
        Interpreter.nativeRecordEntry("define_native_record_test_4", "point"),
        entry,
      );

      assert.deepStrictEqual(entry.definition.fieldNames, [Type.atom("z")]);
    });

    it("keeps two records of one module separate", () => {
      const point = Interpreter.defineNativeRecord(
        "define_native_record_test_5",
        "point",
        true,
        fieldNames,
        defaults,
      );

      const empty = Interpreter.defineNativeRecord(
        "define_native_record_test_5",
        "empty",
        true,
        [],
        [],
      );

      assert.strictEqual(
        Interpreter.nativeRecordEntry("define_native_record_test_5", "point"),
        point,
      );

      assert.strictEqual(
        Interpreter.nativeRecordEntry("define_native_record_test_5", "empty"),
        empty,
      );
    });

    it("the entry is frozen", () => {
      const entry = Interpreter.defineNativeRecord(
        "define_native_record_test_6",
        "point",
        true,
        fieldNames,
        defaults,
      );

      assert.isTrue(Object.isFrozen(entry));
      assert.isTrue(Object.isFrozen(entry.defaults));
    });
  });

  describe("defineNotImplementedErlangFunction()", () => {
    beforeEach(() => {
      Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "my_fun_a", 2);
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("initiates the module global var if it is not initiated yet", () => {
      Interpreter.defineNotImplementedErlangFunction("ddd", "my_fun_d", 3, []);

      assert.isDefined(globalThis.Erlang_Ddd);
      assert.isDefined(globalThis.Erlang_Ddd["my_fun_d/3"]);

      // cleanup
      delete globalThis.Erlang_Ddd;
    });

    it("appends to the module global var if it is already initiated", () => {
      globalThis.Erlang_Eee = {dummy: "dummy"};
      Interpreter.defineNotImplementedErlangFunction("eee", "my_fun_e", 1, []);

      assert.isDefined(globalThis.Erlang_Eee);
      assert.isDefined(globalThis.Erlang_Eee["my_fun_e/1"]);
      assert.equal(globalThis.Erlang_Eee.dummy, "dummy");

      // cleanup
      delete globalThis.Erlang_Eee;
    });

    it("defines a function which raises an exception with instructions", () => {
      const expectedMessage =
        `Function :aaa_bbb.my_fun_a/2 is not yet ported.\n` +
        `  * Check implementation status: https://hologram.page/reference/client-runtime\n` +
        `  * If the function is not marked 'in progress' and is critical for your project, you may request it here: https://github.com/bartblast/hologram/issues`;

      assert.throw(
        () =>
          globalThis.Erlang_Aaa_Bbb["my_fun_a/2"](
            Type.integer(1),
            Type.integer(2),
          ),
        Error,
        expectedMessage,
      );
    });

    it("names an Elixir module the way Elixir does in the exception", () => {
      Interpreter.defineNotImplementedErlangFunction(
        "Elixir.Aaa.Bbb",
        "my_fun_a",
        2,
      );

      try {
        assert.throw(
          () => globalThis.Elixir_Aaa_Bbb["my_fun_a/2"](),
          HologramInterpreterError,
          "Function Aaa.Bbb.my_fun_a/2 is not yet ported.",
        );
      } finally {
        delete globalThis.Elixir_Aaa_Bbb;
      }
    });

    describe("function of an Elixir module", () => {
      afterEach(() => {
        Interpreter.definingScriptDigest = null;
        delete globalThis.Elixir_Aaa_Bbb;
      });

      it("is registered under the async key, which isn't exported", () => {
        Interpreter.defineNotImplementedErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
        );

        assert.isDefined(globalThis.Elixir_Aaa_Bbb["my_fun_a/2"]);

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );

        assert.deepStrictEqual(
          globalThis.Elixir_Aaa_Bbb.__exports__,
          new Set(),
        );
      });

      it("doesn't replace a waiting copy whose script isn't released", () => {
        Interpreter.definingScriptDigest = "not_implemented_page_a_digest";

        const copy = Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.definingScriptDigest = "not_implemented_page_b_digest";
        Interpreter.defineNotImplementedErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
        );

        assert.strictEqual(globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"], copy);
      });

      it("replaces a waiting copy whose script is released", () => {
        Interpreter.definingScriptDigest = "not_implemented_page_c_digest";

        Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.releaseScriptCopies("not_implemented_page_c_digest");

        Interpreter.definingScriptDigest = "not_implemented_page_d_digest";
        Interpreter.defineNotImplementedErlangFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
        );

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );
      });
    });

    it("doesn't register a function of an Erlang module under the async key", () => {
      Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "my_fun_a", 2);

      assert.isFalse("my_fun_a@async/2" in globalThis.Erlang_Aaa_Bbb);
    });
  });

  describe("definePausableFunction()", () => {
    const entry = () => null;

    const frame = {
      module: "aaa_bbb",
      moduleIsAtom: true,
      function: "my_fun_a",
      arityOrArgs: 2,
      file: null,
      line: null,
      errorInfo: null,
      hidden: false,
      site: 0,
    };

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("puts an exported function on the module proxy and returns it", () => {
      const fun = Interpreter.definePausableFunction(
        "aaa_bbb",
        "my_fun_a",
        2,
        entry,
      );

      assert.strictEqual(globalThis.Erlang_Aaa_Bbb["my_fun_a/2"], fun);

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb.__exports__,
        new Set(["my_fun_a/2"]),
      );
    });

    it("appends to the module global var if it is already initiated", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_b", 0, () =>
        Type.atom("expr_b"),
      );

      Interpreter.definePausableFunction("aaa_bbb", "my_fun_a", 2, entry);

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb["my_fun_b/0"](),
        Type.atom("expr_b"),
      );

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb.__exports__,
        new Set(["my_fun_b/0", "my_fun_a/2"]),
      );
    });

    it("returns a local function without putting it on the module proxy", () => {
      const fun = Interpreter.definePausableFunction(
        "aaa_bbb",
        "my_fun_a",
        2,
        entry,
        false,
      );

      assert.strictEqual(fun.entry, entry);

      assert.isFalse("my_fun_a/2" in globalThis.Erlang_Aaa_Bbb);
      assert.deepStrictEqual(globalThis.Erlang_Aaa_Bbb.__exports__, new Set());
    });

    it("makes the function's code its entry block with client stacktraces off", () => {
      const fun = Interpreter.definePausableFunction(
        "aaa_bbb",
        "my_fun_a",
        2,
        entry,
      );

      assert.strictEqual(fun.entry, entry);
    });

    it("gives the function an entry block that pushes its frame with client stacktraces on", () => {
      const code = sinon.spy(() => null);
      const stack = [];
      let fun;

      ERTS.scheduler = Scheduler;
      globalThis.Hologram.config.stacktraces = true;

      try {
        fun = Interpreter.definePausableFunction(
          "aaa_bbb",
          "my_fun_a",
          2,
          code,
        );
      } finally {
        ERTS.scheduler = null;
        globalThis.Hologram.config.stacktraces = false;
      }

      globalThis.Hologram.config.stacktraces = true;

      try {
        fun.entry(stack);

        assert.deepStrictEqual(CallStack.snapshot(), [frame]);
        assert.strictEqual(stack.length, 1);
        sinon.assert.calledOnceWithExactly(code, stack);
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }
    });

    it("marks the code as catching errors only when told to", () => {
      const define = (code, ...opts) =>
        Interpreter.definePausableFunction(
          "aaa_bbb",
          "my_fun_a",
          2,
          code,
          ...opts,
        );

      const plain = () => null;
      const catching = () => null;

      define(plain, true);
      define(catching, true, true);

      assert.isUndefined(plain.catches);
      assert.isTrue(catching.catches);
    });

    describe("called by JS code", () => {
      // Returns a tuple of its two args.
      const pair = (stack) => {
        const x = Scheduler.state.x;
        x[0] = Type.tuple([x[0], x[1]]);

        return stack.pop();
      };

      const define = (code, arity = 2) =>
        Interpreter.definePausableFunction("aaa_bbb", "my_fun_a", arity, code);

      beforeEach(() => {
        ERTS.scheduler = Scheduler;
      });

      afterEach(() => {
        ERTS.scheduler = null;
        Scheduler.reset();
      });

      it("runs the function with the args and returns the result", () => {
        const fun = define(pair);

        assert.deepStrictEqual(
          fun(Type.integer(1), Type.integer(2)),
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );
      });

      it("throws the function's error", () => {
        const error = new HologramBoxedError(Type.atom("my_reason"));

        const fun = define(() => {
          throw error;
        });

        let thrown = null;

        try {
          fun(Type.integer(1), Type.integer(2));
        } catch (caught) {
          thrown = caught;
        }

        assert.strictEqual(thrown, error);
      });

      it("works as the lambda of a fun with env values", () => {
        const fun = Type.compiledFunction(
          Type.atom("aaa_bbb"),
          "my_fun_a",
          1,
          0,
          0,
          [Type.atom("env")],
          define(pair),
        );

        assert.deepStrictEqual(
          Interpreter.callAnonymousFunctionSync(fun, [Type.integer(1)]),
          Type.tuple([Type.integer(1), Type.atom("env")]),
        );
      });

      it("has its frame on the call stack during the call with client stacktraces on", () => {
        let frames = null;

        globalThis.Hologram.config.stacktraces = true;

        try {
          const fun = define((stack) => {
            frames = CallStack.snapshot();

            return pair(stack);
          });

          assert.deepStrictEqual(
            fun(Type.integer(1), Type.integer(2)),
            Type.tuple([Type.integer(1), Type.integer(2)]),
          );

          assert.deepStrictEqual(frames, [frame]);
          assert.deepStrictEqual(CallStack.snapshot(), []);
        } finally {
          globalThis.Hologram.config.stacktraces = false;
          CallStack.reset();
        }
      });
    });

    describe("waiting copy defined in a script", () => {
      const defineCopy = () =>
        Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun_a", 2, () =>
          Type.atom("copy"),
        );

      afterEach(() => {
        Interpreter.definingScriptDigest = null;
      });

      for (const isExported of [true, false]) {
        it(`is dropped once its script is released, ${isExported ? "exported" : "local"} function`, () => {
          const digest = `pausable_page_a_${isExported}_digest`;

          Interpreter.definingScriptDigest = digest;
          defineCopy();

          Interpreter.releaseScriptCopies(digest);

          Interpreter.definingScriptDigest = `pausable_page_b_${isExported}_digest`;

          Interpreter.definePausableFunction(
            "aaa_bbb",
            "my_fun_a",
            2,
            entry,
            isExported,
          );

          assert.isFalse("my_fun_a@async/2" in globalThis.Erlang_Aaa_Bbb);
        });
      }

      it("is kept while its script isn't released", () => {
        Interpreter.definingScriptDigest = "pausable_page_c_digest";
        defineCopy();

        Interpreter.definingScriptDigest = "pausable_page_d_digest";
        Interpreter.definePausableFunction("aaa_bbb", "my_fun_a", 2, entry);

        assert.deepStrictEqual(
          globalThis.Erlang_Aaa_Bbb["my_fun_a@async/2"](),
          Type.atom("copy"),
        );
      });
    });

    describe("function of an Elixir module", () => {
      afterEach(() => {
        Interpreter.definingScriptDigest = null;
        delete globalThis.Elixir_Aaa_Bbb;
      });

      it("is registered under the async key, which isn't exported", () => {
        Interpreter.definePausableFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          entry,
          true,
        );

        assert.isDefined(globalThis.Elixir_Aaa_Bbb["my_fun_a/2"]);

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );

        assert.deepStrictEqual(
          globalThis.Elixir_Aaa_Bbb.__exports__,
          new Set(["my_fun_a/2"]),
        );
      });

      it("doesn't register a local function under the async key", () => {
        Interpreter.definePausableFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          entry,
          false,
        );

        assert.isFalse("my_fun_a@async/2" in globalThis.Elixir_Aaa_Bbb);
      });

      it("doesn't replace a waiting copy whose script isn't released", () => {
        Interpreter.definingScriptDigest = "compiled_pausable_page_a_digest";

        const copy = Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.definingScriptDigest = "compiled_pausable_page_b_digest";
        Interpreter.definePausableFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          entry,
          true,
        );

        assert.strictEqual(globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"], copy);
      });

      it("replaces a waiting copy whose script is released", () => {
        Interpreter.definingScriptDigest = "compiled_pausable_page_c_digest";

        Interpreter.defineErlangFunctionCopy(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          () => Type.atom("copy"),
        );

        Interpreter.releaseScriptCopies("compiled_pausable_page_c_digest");

        Interpreter.definingScriptDigest = "compiled_pausable_page_d_digest";
        Interpreter.definePausableFunction(
          "Elixir.Aaa.Bbb",
          "my_fun_a",
          2,
          entry,
          true,
        );

        assert.strictEqual(
          globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"],
          globalThis.Elixir_Aaa_Bbb["my_fun_a/2"],
        );
      });
    });

    it("doesn't register a function of an Erlang module under the async key", () => {
      Interpreter.definePausableFunction("aaa_bbb", "my_fun_a", 2, entry, true);

      assert.isFalse("my_fun_a@async/2" in globalThis.Erlang_Aaa_Bbb);
    });
  });

  describe("defineUndefinedFunctionHandler()", () => {
    const module = Type.atom("aaa_bbb");
    const a = Type.integer(1);
    const b = Type.integer(2);

    const handled = (functionName, args) =>
      Type.tuple([
        Type.atom("handled"),
        Type.atom(functionName),
        Type.list(args),
      ]);

    const defineHandler = () =>
      Interpreter.defineErlangFunction(
        "aaa_bbb",
        "$handle_undefined_function",
        2,
        (name, args) => Type.tuple([Type.atom("handled"), name, args]),
      );

    const register = () =>
      Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
        "$handle_undefined_function/2",
        "my_fun/1",
        "not_bundled/1",
      ]);

    const assertUndefined = (call, functionName, arity) =>
      assertBoxedError(
        call,
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(module, functionName, arity),
      );

    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, (x) => x);

      // The stub is on the module proxy, also for a private function.
      Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "priv", 1);
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      delete globalThis.Elixir_Aaa_Bbb;
    });

    it("initializes the module proxy if it hasn't been initialized", () => {
      Interpreter.defineUndefinedFunctionHandler("Elixir.Aaa.Bbb", []);

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__exModule__,
        Type.alias("Aaa.Bbb"),
      );
    });

    it("keeps the module's functions and exports, also when called again", () => {
      defineHandler();
      register();
      register();

      const moduleProxy = globalThis.Erlang_Aaa_Bbb;

      assert.deepStrictEqual(moduleProxy["my_fun/1"](a), a);

      assert.deepStrictEqual(
        moduleProxy.__exports__,
        new Set(["my_fun/1", "$handle_undefined_function/2"]),
      );
    });

    describe("function read from the module proxy", () => {
      it("runs the handler for a missing function", () => {
        defineHandler();
        register();

        const moduleProxy = globalThis.Erlang_Aaa_Bbb;

        assert.deepStrictEqual(
          moduleProxy["missing/2"](a, b),
          handled("missing", [a, b]),
        );

        assert.deepStrictEqual(
          moduleProxy["missing/0"](),
          handled("missing", []),
        );
      });

      it("runs the handler for a missing arity and for a name with a slash", () => {
        defineHandler();
        register();

        const moduleProxy = globalThis.Erlang_Aaa_Bbb;

        assert.deepStrictEqual(
          moduleProxy["my_fun/2"](a, b),
          handled("my_fun", [a, b]),
        );

        assert.deepStrictEqual(moduleProxy["..///1"](a), handled("..//", [a]));
      });

      it("runs the handler for a function read as a waiting call does", () => {
        defineHandler();
        register();

        const moduleProxy = globalThis.Erlang_Aaa_Bbb;

        assert.deepStrictEqual(
          moduleProxy["missing@async/1"](a),
          handled("missing", [a]),
        );

        assertUndefined(
          () => moduleProxy["not_bundled@async/1"](a),
          "not_bundled",
          1,
        );
      });

      it("looks for the handler when the function is called, not when it's read", () => {
        const fun = globalThis.Erlang_Aaa_Bbb["missing/1"];

        assertUndefined(() => fun(a), "missing", 1);

        defineHandler();
        register();

        assert.deepStrictEqual(fun(a), handled("missing", [a]));
      });

      it("raises undef for a function that is exported but not on the page", () => {
        defineHandler();
        register();

        assertUndefined(
          () => globalThis.Erlang_Aaa_Bbb["not_bundled/1"](a),
          "not_bundled",
          1,
        );
      });

      it("raises undef when the exports aren't registered", () => {
        defineHandler();

        assertUndefined(
          () => globalThis.Erlang_Aaa_Bbb["missing/1"](a),
          "missing",
          1,
        );
      });

      it("raises undef when the handler isn't on the page", () => {
        register();

        assertUndefined(
          () => globalThis.Erlang_Aaa_Bbb["missing/1"](a),
          "missing",
          1,
        );
      });

      it("leaves only the handler's frame in the stack trace", () => {
        Interpreter.defineErlangFunction(
          "aaa_bbb",
          "$handle_undefined_function",
          2,
          () => {
            throw new HologramBoxedError(Type.atom("my_reason"));
          },
        );

        register();

        globalThis.Hologram.config.stacktraces = true;

        try {
          let error = null;

          try {
            globalThis.Erlang_Aaa_Bbb["missing/1"](a);
          } catch (thrown) {
            error = thrown;
          }

          assert.deepStrictEqual(
            error.stacktrace.map((frame) => frame.function),
            ["$handle_undefined_function"],
          );
        } finally {
          globalThis.Hologram.config.stacktraces = false;
          CallStack.reset();
        }
      });
    });

    describe("entry block of a function read from the module proxy", () => {
      const x = Scheduler.state.x;

      beforeEach(() => {
        Scheduler.reset();
        ERTS.scheduler = Scheduler;
      });

      afterEach(() => {
        ERTS.scheduler = null;
        Scheduler.state.stack = null;
        Scheduler.reset();
      });

      it("enters a handler that can pause, with the name and the args in the registers", () => {
        const entry = () => null;

        Interpreter.definePausableFunction(
          "aaa_bbb",
          "$handle_undefined_function",
          2,
          entry,
        );

        register();

        // The last register is one the caller used for something else.
        x.push(a, b, Type.integer(3));

        assert.strictEqual(
          globalThis.Erlang_Aaa_Bbb["missing/2"].entry(),
          entry,
        );

        assert.deepStrictEqual(x.slice(0, 2), [
          Type.atom("missing"),
          Type.list([a, b]),
        ]);
      });

      it("calls a handler that can't pause and returns the continuation", () => {
        const continuation = () => null;

        defineHandler();
        register();

        x.push(a);
        Scheduler.state.stack = [continuation];

        assert.strictEqual(
          globalThis.Erlang_Aaa_Bbb["missing/1"].entry(),
          continuation,
        );

        assert.deepStrictEqual(x[0], handled("missing", [a]));
      });

      it("raises undef for a function that is exported but not on the page", () => {
        defineHandler();
        register();
        x.push(a);

        assertUndefined(
          globalThis.Erlang_Aaa_Bbb["not_bundled/1"].entry,
          "not_bundled",
          1,
        );
      });
    });

    // Each case calls the function by its name with the args, from outside the module.
    for (const [name, call] of [
      [
        "callNamedFunction()",
        (functionName, args) =>
          Interpreter.callNamedFunction(
            module,
            Type.atom(functionName),
            Type.list(args),
            Interpreter.buildContext(),
          ),
      ],
      [
        "asyncCallNamedFunction()",
        (functionName, args) =>
          Interpreter.asyncCallNamedFunction(
            module,
            Type.atom(functionName),
            Type.list(args),
            Interpreter.buildContext(),
          ),
      ],
      [
        "namedFunction()",
        (functionName, args) =>
          Interpreter.namedFunction(
            module,
            functionName,
            args,
            Interpreter.buildContext(),
          )(...args),
      ],
      [
        "applySync()",
        (functionName, args) =>
          Interpreter.applySync(
            module,
            Type.atom(functionName),
            Type.list(args),
          ),
      ],
      [
        "a call of a capture",
        (functionName, args) =>
          Interpreter.callAnonymousFunction(
            Interpreter.buildFunctionCapture(
              module,
              Type.atom(functionName),
              args.length,
            ),
            args,
          ),
      ],
    ]) {
      describe(name, () => {
        it("runs the handler for a missing function", () => {
          defineHandler();
          register();

          assert.deepStrictEqual(
            call("missing", [a, b]),
            handled("missing", [a, b]),
          );

          assert.deepStrictEqual(call("missing", []), handled("missing", []));
        });

        it("runs the handler for a private function", () => {
          defineHandler();
          register();

          assert.deepStrictEqual(call("priv", [a]), handled("priv", [a]));
        });

        it("calls an exported function", () => {
          defineHandler();
          register();

          assert.deepStrictEqual(call("my_fun", [a]), a);
        });

        it("raises undef for a function that is exported but not on the page", () => {
          defineHandler();
          register();

          assertUndefined(() => call("not_bundled", [a]), "not_bundled", 1);
        });

        it("raises undef when the exports aren't registered", () => {
          defineHandler();

          assertUndefined(() => call("missing", [a]), "missing", 1);
          assertUndefined(() => call("priv", [a]), "priv", 1);
        });
      });
    }

    it("namedFunction() gives a missing function an entry block", () => {
      const entry = () => null;

      Interpreter.definePausableFunction(
        "aaa_bbb",
        "$handle_undefined_function",
        2,
        entry,
      );

      register();
      ERTS.scheduler = Scheduler;

      try {
        Scheduler.state.x.push(a);

        const fun = Interpreter.namedFunction(
          module,
          "priv",
          [a],
          Interpreter.buildContext(),
        );

        assert.strictEqual(fun.entry(), entry);

        assert.deepStrictEqual(Scheduler.state.x, [
          Type.atom("priv"),
          Type.list([a]),
        ]);
      } finally {
        ERTS.scheduler = null;
        Scheduler.reset();
      }
    });

    it("lets the module's own code call its private function", () => {
      const alias = Type.alias("Aaa.Bbb");

      Interpreter.defineManuallyPortedFunction(
        "Aaa.Bbb",
        "priv/1",
        "private",
        (x) => x,
      );

      Interpreter.defineManuallyPortedFunction(
        "Aaa.Bbb",
        "$handle_undefined_function/2",
        "public",
        (name, args) => Type.tuple([Type.atom("handled"), name, args]),
      );

      Interpreter.defineUndefinedFunctionHandler("Elixir.Aaa.Bbb", [
        "$handle_undefined_function/2",
      ]);

      const call = (context) =>
        Interpreter.callNamedFunction(
          alias,
          Type.atom("priv"),
          Type.list([a]),
          context,
        );

      assert.deepStrictEqual(
        call(Interpreter.buildContext({module: alias})),
        a,
      );

      assert.deepStrictEqual(
        call(Interpreter.buildContext()),
        handled("priv", [a]),
      );
    });

    it("dotOperator() runs the handler for a missing function", () => {
      defineHandler();
      register();

      assert.deepStrictEqual(
        Interpreter.dotOperator(module, Type.atom("missing")),
        handled("missing", []),
      );
    });

    it("leaves the missing function unexported", () => {
      defineHandler();
      register();

      for (const functionName of ["missing", "not_bundled", "priv"]) {
        assert.deepStrictEqual(
          Erlang["function_exported/3"](
            module,
            Type.atom(functionName),
            Type.integer(1),
          ),
          Type.boolean(false),
        );
      }
    });
  });

  describe("error handler of the current process", () => {
    const module = Type.atom("aaa_bbb");
    const missingModule = Type.atom("aaa_missing");
    const a = Type.integer(1);
    const b = Type.integer(2);

    const x = Scheduler.state.x;

    const answer = (tag, args) => Type.tuple([Type.atom(tag), ...args]);

    const handled = (calledModule, functionName, args) =>
      answer("undefined_function", [
        calledModule,
        Type.atom(functionName),
        Type.list(args),
      ]);

    const defineErrorHandler = () => {
      for (const functionName of ["undefined_function", "undefined_lambda"]) {
        Interpreter.defineErlangFunction(
          "aaa_handler",
          functionName,
          3,
          (...args) => answer(functionName, args),
        );
      }
    };

    const hintFor = (functionArityStr) =>
      `The process's error handler, :aaa_handler, has no ${functionArityStr} on the page. It is bundled only when client code names the module directly in the call that sets it, such as Process.flag(:error_handler, :aaa_handler).`;

    // The module's own handler for the functions it doesn't export.
    const defineModuleHandler = () => {
      Interpreter.defineErlangFunction(
        "aaa_bbb",
        "$handle_undefined_function",
        2,
        (...args) => answer("module_handler", args),
      );

      Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
        "$handle_undefined_function/2",
        "my_fun/1",
        "not_bundled/1",
      ]);
    };

    const setErrorHandler = (name) =>
      Erlang["process_flag/2"](Type.atom("error_handler"), Type.atom(name));

    const buildPendingFun = (funModule = "aaa_no_code") =>
      Type.compiledFunction(
        Type.atom(funModule),
        null,
        1,
        0,
        123,
        [b],
        Interpreter.PENDING_LAMBDA,
      );

    const caught = (call) => {
      try {
        call();
      } catch (error) {
        return error;
      }

      assert.fail("nothing was raised");
    };

    const assertUndefined = (call, calledModule, functionName, arity) =>
      assertBoxedError(
        call,
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(calledModule, functionName, arity),
      );

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;

      Interpreter.defineErlangFunction("aaa_bbb", "my_fun", 1, (arg) => arg);

      // The stub is on the module proxy, also for a private function.
      Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "priv", 1);
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Handler;
      ERTS.scheduler = null;
      Scheduler.state.stack = null;
      Scheduler.reset();
    });

    // Each case calls the module's function by its name with the args, from outside the module.
    for (const [name, call] of [
      [
        "a function read from the module proxy",
        (calledModule, functionName, args) =>
          (Interpreter.moduleProxy(calledModule) ??
            Interpreter.missingModule(Type.atomToString(calledModule)))[
            `${functionName}/${args.length}`
          ](...args),
      ],
      [
        "callNamedFunction()",
        (calledModule, functionName, args) =>
          Interpreter.callNamedFunction(
            calledModule,
            Type.atom(functionName),
            Type.list(args),
            Interpreter.buildContext(),
          ),
      ],
      [
        "asyncCallNamedFunction()",
        (calledModule, functionName, args) =>
          Interpreter.asyncCallNamedFunction(
            calledModule,
            Type.atom(functionName),
            Type.list(args),
            Interpreter.buildContext(),
          ),
      ],
      [
        "namedFunction()",
        (calledModule, functionName, args) =>
          Interpreter.namedFunction(
            calledModule,
            functionName,
            args,
            Interpreter.buildContext(),
          )(...args),
      ],
      [
        "applySync()",
        (calledModule, functionName, args) =>
          Interpreter.applySync(
            calledModule,
            Type.atom(functionName),
            Type.list(args),
          ),
      ],
      [
        "a call of a capture",
        (calledModule, functionName, args) =>
          Interpreter.callAnonymousFunction(
            Interpreter.buildFunctionCapture(
              calledModule,
              Type.atom(functionName),
              args.length,
            ),
            args,
          ),
      ],
    ]) {
      describe(name, () => {
        it("runs undefined_function/3 for a missing function", () => {
          defineErrorHandler();
          setErrorHandler("aaa_handler");

          assert.deepStrictEqual(
            call(module, "missing", [a, b]),
            handled(module, "missing", [a, b]),
          );

          assert.deepStrictEqual(
            call(module, "missing", []),
            handled(module, "missing", []),
          );
        });

        it("runs undefined_function/3 for a missing module", () => {
          defineErrorHandler();
          setErrorHandler("aaa_handler");

          assert.deepStrictEqual(
            call(missingModule, "my_fun", [a]),
            handled(missingModule, "my_fun", [a]),
          );
        });

        it("runs undefined_function/3 rather than the module's own handler", () => {
          defineErrorHandler();
          defineModuleHandler();
          setErrorHandler("aaa_handler");

          assert.deepStrictEqual(
            call(module, "missing", [a]),
            handled(module, "missing", [a]),
          );
        });

        it("runs undefined_function/3 for a function that isn't on the page", () => {
          defineErrorHandler();
          defineModuleHandler();
          setErrorHandler("aaa_handler");

          assert.deepStrictEqual(
            call(module, "not_bundled", [a]),
            handled(module, "not_bundled", [a]),
          );
        });

        it("calls an exported function", () => {
          defineErrorHandler();
          setErrorHandler("aaa_handler");

          assert.deepStrictEqual(call(module, "my_fun", [a]), a);
        });

        it("raises undef, with a hint, when the error handler has no undefined_function/3", () => {
          Interpreter.defineErlangFunction("aaa_handler", "other", 0, () => a);
          defineModuleHandler();
          setErrorHandler("aaa_handler");

          assertBoxedError(
            () => call(module, "missing", [a]),
            "UndefinedFunctionError",
            `${buildUndefinedFunctionErrorMsg(module, "missing", 1)}. ${hintFor("undefined_function/3")}`,
          );
        });

        it("raises undef for the original call, with a hint, when the error handler isn't on the page", () => {
          setErrorHandler("aaa_handler");

          const error = caught(() => call(missingModule, "my_fun", [a]));

          assert.include(
            boxedErrorMessage(error),
            hintFor("undefined_function/3"),
          );

          assert.deepStrictEqual(
            Type.listToArray(Interpreter.boxStacktrace(error))[0],
            Type.tuple([
              missingModule,
              Type.atom("my_fun"),
              Type.list([a]),
              Type.list(),
            ]),
          );
        });

        it("asks the module's own handler again once the flag is set back", () => {
          defineErrorHandler();
          defineModuleHandler();
          setErrorHandler("aaa_handler");
          setErrorHandler("error_handler");

          assert.deepStrictEqual(
            call(module, "missing", [a]),
            answer("module_handler", [Type.atom("missing"), Type.list([a])]),
          );

          assertBoxedError(
            () => call(missingModule, "my_fun", [a]),
            "UndefinedFunctionError",
            "function :aaa_missing.my_fun/1 is undefined (module :aaa_missing is not available)",
          );
        });
      });
    }

    it("runs undefined_function/3 for a private function called by name", () => {
      defineErrorHandler();
      setErrorHandler("aaa_handler");

      assert.deepStrictEqual(
        Interpreter.applySync(module, Type.atom("priv"), Type.list([a])),
        handled(module, "priv", [a]),
      );
    });

    it("keeps the error of a function that isn't ported yet, called directly", () => {
      defineErrorHandler();
      setErrorHandler("aaa_handler");

      const error = caught(() => globalThis.Erlang_Aaa_Bbb["priv/1"](a));

      assert.instanceOf(error, HologramInterpreterError);
      assert.include(error.message, "is not yet ported");
    });

    it("keeps the hint when the flag is set back and the error is raised again before it's read", () => {
      const previous = HologramBoxedError.deferring;

      setErrorHandler("aaa_handler");
      HologramBoxedError.deferring = true;

      try {
        // Without args, as all empty lists are the same term.
        const error = caught(() => globalThis.Erlang_Aaa_Bbb["missing/0"]());

        setErrorHandler("error_handler");

        const raisedAgain = caught(() =>
          Erlang["raise/3"](
            Type.atom("error"),
            Type.atom("undef"),
            Interpreter.boxStacktrace(error),
          ),
        );

        for (const raised of [error, raisedAgain]) {
          assert.include(
            boxedErrorMessage(raised),
            hintFor("undefined_function/3"),
          );
        }
      } finally {
        HologramBoxedError.deferring = previous;
      }
    });

    it("gives no hint for an undef that wasn't raised by a call", () => {
      setErrorHandler("aaa_handler");

      const error = caught(() => Erlang["error/1"](Type.atom("undef")));

      assert.notInclude(boxedErrorMessage(error), "error handler");
    });

    it("isn't asked in a build without the scheduler", () => {
      defineErrorHandler();
      setErrorHandler("aaa_handler");
      ERTS.scheduler = null;

      assertUndefined(
        () => globalThis.Erlang_Aaa_Bbb["missing/1"](a),
        module,
        "missing",
        1,
      );
    });

    it("leaves only the error handler's frame in the stack trace", () => {
      Interpreter.defineErlangFunction(
        "aaa_handler",
        "undefined_function",
        3,
        () => {
          throw new HologramBoxedError(Type.atom("my_reason"));
        },
      );

      setErrorHandler("aaa_handler");
      globalThis.Hologram.config.stacktraces = true;

      try {
        const error = caught(() => globalThis.Erlang_Aaa_Bbb["missing/1"](a));

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["undefined_function"],
        );
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }
    });

    it("is entered through the entry block of a missing function", () => {
      const entry = () => null;

      Interpreter.definePausableFunction(
        "aaa_handler",
        "undefined_function",
        3,
        entry,
      );

      setErrorHandler("aaa_handler");

      for (const proxy of [
        globalThis.Erlang_Aaa_Bbb,
        Interpreter.missingModule("aaa_missing"),
      ]) {
        // The last register is one the caller used for something else.
        x.splice(0, x.length, a, b, Type.integer(3), Type.integer(4));

        assert.strictEqual(proxy["missing/2"].entry(), entry);

        assert.deepStrictEqual(x, [
          proxy.__exModule__,
          Type.atom("missing"),
          Type.list([a, b]),
          Type.integer(4),
        ]);
      }
    });

    describe("fun whose code isn't on the page", () => {
      for (const [name, call] of [
        ["callAnonymousFunction()", Interpreter.callAnonymousFunction],
        [
          "asyncCallAnonymousFunction()",
          Interpreter.asyncCallAnonymousFunction,
        ],
        ["callFun()", Interpreter.callFun],
        ["callFunLast()", Interpreter.callFunLast],
      ]) {
        it(`${name} runs undefined_lambda/3`, () => {
          defineErrorHandler();
          setErrorHandler("aaa_handler");

          const fun = buildPendingFun();

          assert.deepStrictEqual(
            call(fun, [a]),
            answer("undefined_lambda", [
              Type.atom("aaa_no_code"),
              fun,
              Type.list([a]),
            ]),
          );
        });
      }

      describe("when the error handler has no undefined_lambda/3", () => {
        const stackOf = (functionNames) =>
          functionNames.map((name) => ({
            module: name === "apply" ? "erlang" : "aaa_bbb",
            moduleIsAtom: true,
            function: name,
            arityOrArgs: 0,
            file: null,
            line: null,
            errorInfo: null,
          }));

        // Runs the call in the given functions, the outermost one first.
        const traceOf = (functionNames, call) => {
          const previousFrames = CallStack.swap(stackOf(functionNames));

          try {
            const error = caught(call);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(error.value, Type.atom("undef"));

            assert.include(
              boxedErrorMessage(error),
              hintFor("undefined_lambda/3"),
            );

            return Interpreter.boxStacktrace(error);
          } finally {
            CallStack.swap(previousFrames);
          }
        };

        const boxedStackOf = (functionNames) =>
          Type.list(stackOf(functionNames).map(CallStack.boxFrame));

        beforeEach(() => {
          Interpreter.defineErlangFunction("aaa_handler", "other", 0, () => a);
          setErrorHandler("aaa_handler");
        });

        it("raises undef with the caller on top", () => {
          assert.deepStrictEqual(
            traceOf(["outer", "inner"], () =>
              Interpreter.callFun(buildPendingFun(), [a]),
            ),
            boxedStackOf(["inner", "outer"]),
          );
        });

        it("raises undef with the caller on top after a tail call", () => {
          assert.deepStrictEqual(
            traceOf(["outer", "inner"], () =>
              Interpreter.callFunLast(buildPendingFun(), [a]),
            ),
            boxedStackOf(["inner", "outer"]),
          );
        });

        it("raises undef with the caller of apply/2 on top after a tail call", () => {
          assert.deepStrictEqual(
            traceOf(["outer", "inner"], () => {
              Interpreter.markTailCall();
              CallStack.push(stackOf(["apply"])[0]);

              Erlang["apply/2"](buildPendingFun(), Type.list([a]));
            }),
            boxedStackOf(["inner", "outer"]),
          );
        });

        it("leaves the hint off the caller's own frame", () => {
          const frames = stackOf(["inner"]);
          const previousFrames = CallStack.swap(frames);

          try {
            caught(() => Interpreter.callFun(buildPendingFun(), [a]));
          } finally {
            CallStack.swap(previousFrames);
          }

          assert.notProperty(frames[0], "hint");
        });

        // As with client stacktraces off. traceOf() checks that the message still has the hint.
        it("raises undef with an empty stacktrace when there's no frame", () => {
          const trace = traceOf([], () =>
            Interpreter.callFun(buildPendingFun(), [a]),
          );

          assert.deepStrictEqual(trace, Type.list());
        });

        it("gives the hint to the rescued struct when there's no frame", () => {
          const previousFrames = CallStack.swap([]);

          try {
            const {struct} = caught(() =>
              Interpreter.callFun(buildPendingFun(), [a]),
            );

            assert.include(
              Interpreter.resolveErrorMessage(struct),
              hintFor("undefined_lambda/3"),
            );
          } finally {
            CallStack.swap(previousFrames);
          }
        });
      });

      it("raises undef with the fun on top when the process has the default error handler", () => {
        const fun = buildPendingFun();
        const error = caught(() => Interpreter.callFun(fun, [a]));

        assert.deepStrictEqual(
          Type.listToArray(Interpreter.boxStacktrace(error))[0],
          Type.tuple([fun, Type.list([a]), Type.list()]),
        );

        assert.notInclude(boxedErrorMessage(error), "error handler");
      });

      it("raises undef with a hint when the error handler isn't on the page", () => {
        setErrorHandler("aaa_handler");

        const error = caught(() => Interpreter.callFun(buildPendingFun(), [a]));

        assert.include(boxedErrorMessage(error), hintFor("undefined_lambda/3"));
      });

      it("still raises badarity and badfun", () => {
        defineErrorHandler();
        setErrorHandler("aaa_handler");

        // Another version of the fun's module.
        Interpreter.defineCompiledLambda(
          "aaa_other_version",
          "-my_fun/0-fun-0-",
          2,
          0,
          456,
          () => a,
        );

        const badArity = caught(() =>
          Interpreter.callFun(buildPendingFun(), []),
        );

        const badFun = caught(() =>
          Interpreter.callFun(buildPendingFun("aaa_other_version"), [a]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(badArity.type, "BadArityError");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(badFun.type, "BadFunctionError");
      });
    });
  });

  describe("defineWaitingPort()", () => {
    const term = Type.atom("my_term");
    let port;

    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
      port = sinon.spy(async () => term);
    });

    afterEach(() => {
      ERTS.scheduler = null;
      Scheduler.reset();
      delete globalThis.Elixir_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Bbb;
    });

    async function runInProcess(entry, args) {
      const process = Scheduler.spawn(entry, args);
      Scheduler.run();
      await new Promise((resolve) => setTimeout(resolve, 0));

      return process;
    }

    it("puts an exported function on the module proxy and returns it", () => {
      const fun = Interpreter.defineWaitingPort("aaa_bbb", "my_fun_a", 2, port);

      assert.strictEqual(globalThis.Erlang_Aaa_Bbb["my_fun_a/2"], fun);

      assert.deepStrictEqual(
        globalThis.Erlang_Aaa_Bbb.__exports__,
        new Set(["my_fun_a/2"]),
      );
    });

    it("gives the function an entry block that waits for the port's promise", async () => {
      const args = [Type.integer(1), Type.integer(2)];
      const fun = Interpreter.defineWaitingPort("aaa_bbb", "my_fun_a", 2, port);
      const process = await runInProcess(fun.entry, args);

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, term);
      sinon.assert.calledOnceWithExactly(port, ...args);
    });

    it("gives apply and an external capture the entry block", () => {
      const module = Type.atom("aaa_bbb");
      const name = Type.atom("my_fun_a");
      const args = [Type.integer(1)];
      const fun = Interpreter.defineWaitingPort("aaa_bbb", "my_fun_a", 1, port);
      const capture = Interpreter.buildFunctionCapture(module, name, 1);

      assert.strictEqual(Scheduler.funEntry(capture, args), fun.entry);

      assert.strictEqual(
        Scheduler.applyEntry(module, name, Type.list(args)),
        fun.entry,
      );
    });

    it("has its frame on the call stack while it runs with client stacktraces on", async () => {
      globalThis.Hologram.config.stacktraces = true;

      try {
        let frames = null;

        const fun = Interpreter.defineWaitingPort(
          "aaa_bbb",
          "my_fun_a",
          0,
          async () => {
            frames = CallStack.snapshot();
            return term;
          },
        );

        const process = await runInProcess(fun.entry, []);

        assert.strictEqual(process.result, term);

        assert.deepStrictEqual(
          frames.map((frame) => frame.function),
          ["my_fun_a"],
        );
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }
    });

    it("pops the frame of an async function that the port calls from the frames of its process", async () => {
      globalThis.Hologram.config.stacktraces = true;

      const functionNames = (frames) => frames.map((frame) => frame.function);

      try {
        Interpreter.defineErlangFunction("aaa_bbb", "_helper", 0, async () => {
          await Promise.resolve();
          return term;
        });

        const fun = Interpreter.defineWaitingPort(
          "aaa_bbb",
          "my_fun_a",
          0,
          () => globalThis.Erlang_Aaa_Bbb["_helper/0"](),
        );

        let framesAfterWait = null;

        const entry = (stack) => {
          stack.push((stack) => {
            framesAfterWait = CallStack.snapshot();
            return stack.pop();
          });

          return fun.entry;
        };

        CallStack.push({function: "root_fun", hidden: false});

        const process = await runInProcess(entry, []);

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(functionNames(framesAfterWait), []);

        assert.deepStrictEqual(functionNames(CallStack.snapshot()), [
          "root_fun",
        ]);
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }
    });

    it("registers a function of an Elixir module under the async key too, which isn't exported", () => {
      const fun = Interpreter.defineWaitingPort(
        "Elixir.Aaa.Bbb",
        "my_fun_a",
        2,
        port,
      );

      assert.strictEqual(globalThis.Elixir_Aaa_Bbb["my_fun_a/2"], fun);
      assert.strictEqual(globalThis.Elixir_Aaa_Bbb["my_fun_a@async/2"], fun);

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__exports__,
        new Set(["my_fun_a/2"]),
      );
    });

    it("names a function of an Elixir module in the error like Elixir does", () => {
      const fun = Interpreter.defineWaitingPort(
        "Elixir.Aaa.Bbb",
        "my fun",
        0,
        port,
      );

      assertBoxedError(
        () => fun(),
        "Hologram.MisuseError",
        buildCantWaitHereErrorMsg('wait for Aaa.Bbb."my fun"/0'),
      );
    });

    for (const isSchedulerOn of [true, false]) {
      it(`raises when it's called in the root process, without calling the port, scheduler ${isSchedulerOn ? "on" : "off"}`, () => {
        ERTS.scheduler = isSchedulerOn ? Scheduler : null;

        const fun = Interpreter.defineWaitingPort(
          "aaa_bbb",
          "my_fun_a",
          1,
          port,
        );

        assertBoxedError(
          () => fun(Type.integer(1)),
          "Hologram.MisuseError",
          buildCantWaitHereErrorMsg("wait for :aaa_bbb.my_fun_a/1"),
        );

        sinon.assert.notCalled(port);
      });
    }
  });

  describe("dotOperator()", () => {
    it("handles remote function call", () => {
      // setup
      globalThis.Elixir_MyModule = {
        "my_fun/0": () => {
          return Type.integer(123);
        },
      };

      const left = Type.alias("MyModule");
      const right = Type.atom("my_fun");
      const result = Interpreter.dotOperator(left, right);

      assert.deepStrictEqual(result, Type.integer(123));

      // cleanup
      delete globalThis.Elixir_MyModule;
    });

    it("handles map key access", () => {
      const key = Type.atom("b");
      const value = Type.integer(2);

      const left = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [key, value],
      ]);

      const result = Interpreter.dotOperator(left, key);

      assert.deepStrictEqual(result, value);
    });

    it("raises undef for a module the client doesn't have", () => {
      let error;

      try {
        Interpreter.dotOperator(Type.atom("nomod"), Type.atom("my_fun"));
      } catch (thrown) {
        error = thrown;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("undef"));

      assert.deepStrictEqual(
        Erlang["hd/1"](Interpreter.boxStacktrace(error)),
        Type.tuple([
          Type.atom("nomod"),
          Type.atom("my_fun"),
          Type.list(),
          Type.list(),
        ]),
      );
    });

    it("raises BadMapError for nil", () => {
      assertBoxedError(
        () => Interpreter.dotOperator(Type.nil(), Type.atom("my_fun")),
        "BadMapError",
        "expected a map, got:\n\n    nil\n",
      );
    });

    it("raises BadMapError for a boolean", () => {
      assertBoxedError(
        () => Interpreter.dotOperator(Type.boolean(true), Type.atom("my_fun")),
        "BadMapError",
        "expected a map, got:\n\n    true\n",
      );
    });
  });

  describe("evaluateJavaScriptCode()", () => {
    const context = Interpreter.buildContext();

    it("single statement with semicolon", () => {
      const code = "return 123;";
      const result = Interpreter.evaluateJavaScriptCode(code, context);

      assert.equal(result, 123);
    });

    it("single statement without semicolon", () => {
      const code = "return 123";
      const result = Interpreter.evaluateJavaScriptCode(code, context);

      assert.equal(result, 123);
    });

    it("multiple statements with semicolons", () => {
      const code = `
        const a = 1;
        const b = 2;
        return a + b;
      `;

      const result = Interpreter.evaluateJavaScriptCode(code, context);

      assert.equal(result, 3);
    });

    it("multiple statements without semicolons", () => {
      const code = `
        const a = 1
        const b = 2
        return a + b
      `;

      const result = Interpreter.evaluateJavaScriptCode(code, context);

      assert.equal(result, 3);
    });

    it("using context, Type and Interpreter", () => {
      // %{a: 1, b: 2}.a
      const code =
        'return Interpreter.dotOperator(Type.map([[Type.atom("a"), Type.integer(1n)], [Type.atom("b"), context.vars.x]]), Type.atom("a"))';

      const result = Interpreter.evaluateJavaScriptCode(code, context);

      assert.deepStrictEqual(result, Type.integer(1));
    });
  });

  describe("formatBoxedError()", () => {
    beforeEach(() => {
      CallStack.reset();
    });

    it("renders the banner and the stacktrace", () => {
      CallStack.push({
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      });

      const error = new HologramBoxedError(
        Type.errorStruct("MyError", "my message"),
      );

      assert.equal(
        Interpreter.formatBoxedError(error),
        "** (MyError) my message\n    lib/my_module.ex:11: MyModule.my_fun/1\n",
      );
    });

    it("renders the banner and an already boxed stacktrace", () => {
      const error = new HologramBoxedError(
        Type.errorStruct("MyError", "my message"),
      );

      error.stacktrace = Type.list([
        Type.tuple([
          Type.alias("MyModule"),
          Type.atom("my_fun"),
          Type.integer(1),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("lib/my_module.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(11)]),
          ]),
        ]),
      ]);

      assert.equal(
        Interpreter.formatBoxedError(error),
        "** (MyError) my message\n    lib/my_module.ex:11: MyModule.my_fun/1\n",
      );
    });

    describe("frame with no module and function", () => {
      const namelessFrame = {
        module: null,
        moduleIsAtom: false,
        function: null,
        arityOrArgs: 0,
        file: null,
        line: null,
        errorInfo: null,
        site: 0,
      };

      const myFunFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const format = (stacktrace) => {
        const error = new HologramBoxedError(
          Type.errorStruct("MyError", "my message"),
        );

        error.stacktrace = stacktrace;

        return Interpreter.formatBoxedError(error);
      };

      it("renders the banner alone for an error raised with no function running", () => {
        let caught;

        try {
          Erlang["error/1"](Type.errorStruct("MyError", "my message"));
        } catch (error) {
          caught = error;
        }

        assert.deepStrictEqual(caught.stacktrace, [namelessFrame]);

        assert.equal(
          Interpreter.formatBoxedError(caught),
          "** (MyError) my message",
        );
      });

      it("leaves it out before other frames", () => {
        assert.equal(
          format([namelessFrame, myFunFrame]),
          "** (MyError) my message\n    lib/my_module.ex:11: MyModule.my_fun/1\n",
        );
      });

      it("keeps the line of a fun", () => {
        const fun = Type.functionCapture("MyModule", "my_fun", 1, []);

        assert.equal(
          format([{...namelessFrame, fun, arityOrArgs: 1}]),
          "** (MyError) my message\n    &MyModule.my_fun/1/1\n",
        );
      });

      it("keeps it in an already boxed stacktrace", () => {
        assert.equal(
          format(Type.list([CallStack.boxFrame(namelessFrame)])),
          "** (MyError) my message\n    nil.nil/0\n",
        );
      });
    });

    it("renders the banner alone when the error has no frames", () => {
      const error = new HologramBoxedError(
        Type.errorStruct("MyError", "my message"),
      );

      assert.equal(
        Interpreter.formatBoxedError(error),
        "** (MyError) my message",
      );
    });

    it("renders the banner alone when the already boxed stacktrace is empty", () => {
      const error = new HologramBoxedError(
        Type.errorStruct("MyError", "my message"),
      );

      error.stacktrace = Type.list();

      assert.equal(
        Interpreter.formatBoxedError(error),
        "** (MyError) my message",
      );
    });
  });

  it("getErrorType()", () => {
    const errorStruct = Type.errorStruct("MyError", "my message");
    const jsError = new HologramBoxedError(errorStruct);
    const result = Interpreter.getErrorType(jsError);

    assert.equal(result, "MyError");
  });

  describe("getNativeRecordField()", () => {
    const getNativeRecordField = Interpreter.getNativeRecordField;

    const unexported = nativeRecordFixture(undefined, {isExported: false});
    const tuple = Type.tuple([Type.atom("point"), Type.integer(1)]);

    describe("local", () => {
      it("record with the name", () => {
        const result = getNativeRecordField(
          unexported,
          null,
          "point",
          "y",
          true,
        );

        assertBoxedStrictEqual(result, Type.integer(2));
      });

      it("record of another module with the name", () => {
        const record = nativeRecordFixture(undefined, {
          module: "other",
          isExported: false,
        });

        const result = getNativeRecordField(record, null, "point", "x", true);

        assertBoxedStrictEqual(result, Type.integer(1));
      });

      it("record with another name raises badrecord", () => {
        assertBoxedError(
          () => getNativeRecordField(unexported, null, "other", "x", true),
          "ErlangError",
          "Erlang error: {:badrecord, #nr:point{x = 1,y = 2}}",
        );
      });

      it("record with another name returns undefined when not raising", () => {
        assert.isUndefined(
          getNativeRecordField(unexported, null, "other", "x", false),
        );
      });
    });

    describe("anonymous", () => {
      it("any record", () => {
        const result = getNativeRecordField(unexported, null, null, "x", true);
        assertBoxedStrictEqual(result, Type.integer(1));
      });

      it("non-record raises badrecord", () => {
        assertBoxedError(
          () => getNativeRecordField(tuple, null, null, "x", true),
          "ErlangError",
          "Erlang error: {:badrecord, {:point, 1}}",
        );
      });

      it("non-record returns undefined when not raising", () => {
        assert.isUndefined(getNativeRecordField(tuple, null, null, "x", false));
      });
    });

    describe("external", () => {
      it("exported record with the module and name", () => {
        const result = getNativeRecordField(
          nativeRecordFixture(),
          "nr",
          "point",
          "x",
          true,
        );

        assertBoxedStrictEqual(result, Type.integer(1));
      });

      it("unexported record raises badrecord", () => {
        assertBoxedError(
          () => getNativeRecordField(unexported, "nr", "point", "x", true),
          "ErlangError",
          "Erlang error: {:badrecord, #nr:point{x = 1,y = 2}}",
        );
      });

      it("record of another module raises badrecord", () => {
        assertBoxedError(
          () =>
            getNativeRecordField(
              nativeRecordFixture(),
              "other",
              "point",
              "x",
              true,
            ),
          "ErlangError",
          "Erlang error: {:badrecord, #nr:point{x = 1,y = 2}}",
        );
      });

      it("unexported record returns undefined when not raising", () => {
        assert.isUndefined(
          getNativeRecordField(unexported, "nr", "point", "x", false),
        );
      });
    });

    it("missing field raises badfield with the record's module and name", () => {
      assertBoxedError(
        () => getNativeRecordField(unexported, null, null, "z", true),
        "ErlangError",
        "Erlang error: {:badfield, {{:nr, :point}, :z}}",
      );
    });

    it("missing field returns undefined when not raising", () => {
      assert.isUndefined(
        getNativeRecordField(unexported, null, null, "z", false),
      );
    });
  });

  describe("getStructuralComparisonTypeOrder()", () => {
    it("float", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(
        Type.float(123.0),
      );

      assert.equal(result, 1);
    });

    it("integer", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(
        Type.integer(123),
      );

      assert.equal(result, 1);
    });

    it("non-number", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(
        Type.atom("abc"),
      );

      assert.equal(result, 2);
    });

    it("tuple", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(Type.tuple());

      assert.equal(result, 7);
    });

    it("native record", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(
        nativeRecordFixture(),
      );

      assert.equal(result, 8);
    });

    it("map", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(Type.map());

      assert.equal(result, 9);
    });

    it("list", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(Type.list());

      assert.equal(result, 10);
    });

    it("bitstring", () => {
      const result = Interpreter.getStructuralComparisonTypeOrder(
        Type.bitstring(""),
      );

      assert.equal(result, 11);
    });
  });

  describe("hasTooManyArgs()", () => {
    const a = Type.atom("a");

    it("returns false for a list with as many items as the limit", () => {
      assert.isFalse(Interpreter.hasTooManyArgs(Type.list([a, a]), 2));
    });

    it("returns true for a list with more items than the limit", () => {
      assert.isTrue(Interpreter.hasTooManyArgs(Type.list([a, a, a]), 2));
    });

    it("counts the tail of an improper list", () => {
      assert.isFalse(Interpreter.hasTooManyArgs(Type.improperList([a, a]), 2));

      assert.isTrue(
        Interpreter.hasTooManyArgs(Type.improperList([a, a, a]), 2),
      );
    });

    it("returns false for a term that isn't a list", () => {
      assert.isFalse(Interpreter.hasTooManyArgs(Type.tuple([a, a, a]), 2));
    });
  });

  // Keep Elixir consistency tests in sync: test/elixir/hologram/ex_js_consistency/interpreter_test.exs ("inspect" section).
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

      // Case not possible on the client - function captures are always encoded as remote function captures.
      // it("local function capture")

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

        // Client-only, Elixir can't build a string holding a lone surrogate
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
          Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ]),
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
          const term = Type.list(
            [7, 8, 9, 10, 11, 12, 13, 27].map(Type.integer),
          );

          assert.equal(
            Interpreter.inspect(term),
            '~c"\\a\\b\\t\\n\\v\\f\\r\\e"',
          );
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
          const term = Type.keywordList([
            [Type.boolean(true), Type.integer(1)],
          ]);

          assert.equal(Interpreter.inspect(term), "[true: 1]");
        });

        it("false key", () => {
          const term = Type.keywordList([
            [Type.boolean(false), Type.integer(1)],
          ]);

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
            const term = Type.mapDelete(
              Type.range(1, 10, 1),
              Type.atom("step"),
            );

            assert.equal(
              Interpreter.inspect(term),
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
              Interpreter.inspect(term),
              "%{__struct__: Range, first: 1, last: 10, step: 1, extra: 2}",
            );
          });
        });

        // The keys are sorted, as their order on the server depends on the VM
        const sortedMaps = Type.keywordList([
          [
            Type.atom("custom_options"),
            Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
          ],
        ]);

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
          const term = Type.struct("MyApp.NotLoaded", [
            [atom("a"), integer(1)],
          ]);

          assert.equal(
            Interpreter.inspect(term, sortedMaps),
            "%{__struct__: MyApp.NotLoaded, a: 1}",
          );
        });

        // Client-only, as the test above.
        it("struct whose implementation is loaded without inspect/2", () => {
          const term = Type.struct("MyApp.NotLoaded", [
            [atom("a"), integer(1)],
          ]);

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
          // The keys are sorted, as their order on the server depends on the VM
          const sortedMaps = Type.keywordList([
            [
              Type.atom("custom_options"),
              Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
            ],
          ]);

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
      it("client node", () => {
        const term = Type.pid(NodeTable.CLIENT_NODE, [
          11,
          222,
          NodeTable.clientCreation,
        ]);
        const result = Interpreter.inspect(term);

        assert.equal(result, "#PID<0.11.222>");
      });

      it("server node", () => {
        resetNodeTable();

        const term = Type.pid("my_node@my_host", [11, 222, 3]);
        const result = Interpreter.inspect(term);

        assert.equal(result, "#PID<1.11.222>");
      });
    });

    describe("port", () => {
      it("client node", () => {
        const term = Type.port(NodeTable.CLIENT_NODE, [
          11,
          NodeTable.clientCreation,
        ]);
        const result = Interpreter.inspect(term);

        assert.equal(result, "#Port<0.11>");
      });

      it("server node", () => {
        resetNodeTable();

        const term = Type.port("my_node@my_host", [11, 3]);
        const result = Interpreter.inspect(term);

        assert.equal(result, "#Port<1.11>");
      });
    });

    // The expected strings are what Elixir 1.20 on OTP 29 prints for the same terms.
    describe("native record", () => {
      it("on its own", () => {
        const term = nativeRecordFixture([
          Type.integer(1),
          Type.bitstring("a"),
        ]);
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

        const result = Interpreter.inspect(
          Type.list([record, Type.integer(1)]),
        );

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
      it("client node", () => {
        const term = Type.reference(
          NodeTable.CLIENT_NODE,
          NodeTable.clientCreation,
          [3, 2, 1],
        );
        const result = Interpreter.inspect(term);

        assert.equal(result, "#Reference<0.1.2.3>");
      });

      it("server node", () => {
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
        aliasKeyList: {
          after: "}]",
          before: "[{Aaa, ",
          wrap: (term) => Type.keywordList([[Type.alias("Aaa"), term]]),
        },
        improperList: {
          after: " | 1]",
          before: "[",
          wrap: (term) => Type.improperList([term, Type.integer(1)]),
        },
        // The tuple keeps the tail from being the rest of the list
        improperListTail: {
          after: "}]",
          before: "[1 | {",
          wrap: (term) =>
            Type.improperList([Type.integer(1), Type.tuple([term])]),
        },
        keywordList: {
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
        mapKey: {
          after: " => 1}",
          before: "%{",
          wrap: (term) => Type.map([[term, Type.integer(1)]]),
        },
        mapValue: {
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
            const {term, expected} = build(
              wrappers,
              depth,
              Type.integer(5),
              "5",
            );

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
          [nativeRecordFixture(), "#nr:point{x = 1,y = 2}"],
          [
            Type.functionCapture("MyModule", "my_fun", 2, contextFixture()),
            "&MyModule.my_fun/2",
          ],
          [{entity: "MyApp.Task"}, '{"entity":"MyApp.Task"}'],
        ];

        for (const [leaf, leafText] of leaves) {
          for (const depth of [99, 100, 101, 200]) {
            const {term, expected} = build(
              [shapes.tuple],
              depth,
              leaf,
              leafText,
            );

            assert.equal(Interpreter.inspect(term, noLimit), expected);
          }
        }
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

      const integers = (...values) =>
        values.map((value) => Type.integer(value));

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
          inspectWithLimit(
            Type.improperList(integers(1, 2, 3)),
            Type.integer(1),
          ),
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
        assert.equal(
          inspectWithLimit(term, Type.integer(2)),
          "<<200, 1, ...>>",
        );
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

        assert.equal(
          inspectWithLimit(term, Type.integer(2)),
          "<<200, 1, ...>>",
        );

        assert.equal(
          inspectWithLimit(term, Type.integer(3)),
          "<<200, 1, 3::size(2)>>",
        );

        assert.equal(
          inspectWithLimit(
            Type.list([term, ...integers(1, 2)]),
            Type.integer(5),
          ),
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

        assert.equal(
          inspectWithLimit(term, Type.integer(2)),
          '["abc", 1, ...]',
        );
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
          inspectWithLimit(
            Type.list(integers(...values)),
            Type.atom("infinity"),
          ),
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

      const integers = (...values) =>
        values.map((value) => Type.integer(value));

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

      const integers = (...values) =>
        values.map((value) => Type.integer(value));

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
          assert.equal(
            inspectWithBinaries(term, binaries),
            "<<97, 3::size(2)>>",
          );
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
          inspectWithCharLists(
            Type.charlist("abc"),
            Type.atom("as_char_lists"),
            {charlists: Type.atom("as_lists")},
          ),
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

        assert.equal(
          inspectWithLimit(Type.bitstring("#{#{a"), 3),
          '"\\#{\\#{a"',
        );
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
        const keywordList = Type.keywordList([
          [Type.atom("a"), Type.integer(1)],
        ]);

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

      // On the client only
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

      // On the client only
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

    // On the client only: the server has every function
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

        assert.isUndefined(
          ERTS.processDictionary.get(Type.atom("inspect_trap")),
        );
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

    // On the client only: the server doesn't run out of the stack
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
            Erlang["raise/3"](
              Type.atom(kind),
              nestedStructs(5_000),
              Type.list(),
            ),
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

        assert.equal(
          Interpreter.inspect(nestedStructs(1), opts),
          "#Module4<1>",
        );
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

        const caught = catchThrown(() =>
          inspectWithDeepReason("error", options),
        );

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
          if (isStructOf(term, "Hologram.Query"))
            return Type.bitstring("query");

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
          assert.equal(
            inspectWith(term, protocolFun),
            "[1, :inspect_fun_test]",
          );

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

      // On the client only, as on the server the function would break the tests that run at the same time.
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

      // On the client only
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

      // On the client only
      it("doesn't get a value that isn't a term", () => {
        const callback = sinon.fake.returns(null);

        assert.equal(
          inspectWith(Type.list([{a: 1}]), buildFun(callback)),
          '[{"a":1}]',
        );

        sinon.assert.calledOnce(callback);
      });

      // On the client only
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

      // On the client only: the server has the implementation of every struct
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

      // On the client only: the server doesn't run out of the stack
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
              globalThis[
                Interpreter.moduleJsName(`Elixir.Inspect.${MODULE_5}`)
              ],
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
            Object.entries(opts).map(([name, value]) => [
              Type.atom(name),
              value,
            ]),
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
          () =>
            inspectWith(list, {limit: Type.atom("abc"), pretty: Type.nil()}),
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
            buildFunctionClauseErrorMsg("Inspect.Algebra.format/2", [
              doc,
              width,
            ]),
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
                buildFunctionClauseErrorMsg("String.printable?/2", [
                  term,
                  limit,
                ]),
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
        assert.equal(
          inspectWith(Type.bitstring([1, 1]), opts),
          "<<3::size(2)>>",
        );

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
          Type.tuple([
            Type.atom("sort_maps"),
            Type.integer(1),
            Type.integer(2),
          ]),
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

  describe("isAtLeast()", () => {
    it("small integers", () => {
      assert.isTrue(Interpreter.isAtLeast(Type.integer(2), Type.integer(1)));
      assert.isTrue(Interpreter.isAtLeast(Type.integer(1), Type.integer(1)));
      assert.isFalse(Interpreter.isAtLeast(Type.integer(1), Type.integer(2)));
    });

    it("an integer and a float", () => {
      assert.isTrue(Interpreter.isAtLeast(Type.integer(1), Type.float(1.0)));
      assert.isFalse(Interpreter.isAtLeast(Type.integer(1), Type.float(1.5)));
    });

    it("gives what compareTerms() gives for all pairs of terms", () => {
      for (const left of orderingTermsFixture()) {
        for (const right of orderingTermsFixture()) {
          assert.strictEqual(
            Interpreter.isAtLeast(left, right),
            Interpreter.compareTerms(left, right) >= 0,
            `${Interpreter.inspect(left)} >= ${Interpreter.inspect(right)}`,
          );
        }
      }
    });
  });

  describe("isEqual()", () => {
    // non-number == non-number
    it("returns true for a boxed non-number equal to another boxed non-number", () => {
      const left = Type.boolean(true);
      const right = Type.boolean(true);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // non-number != non-number
    it("returns false for a boxed non-number not equal to another boxed non-number", () => {
      const left = Type.boolean(true);
      const right = Type.bitstring("abc");
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    it("returns true for references that differ only by trailing zero ID words", () => {
      const ref = Type.reference("my_node", 0, [5]);

      for (const idWords of [
        [5, 0],
        [5, 0, 0, 0, 0],
      ]) {
        const other = Type.reference("my_node", 0, idWords);

        assert.isTrue(Interpreter.isEqual(ref, other));
        assert.isTrue(Interpreter.isEqual(other, ref));
      }
    });

    it("returns false for references that differ by a non-zero ID word", () => {
      const ref = Type.reference("my_node", 0, [5]);

      for (const idWords of [
        [0, 5],
        [5, 1],
      ]) {
        const other = Type.reference("my_node", 0, idWords);

        assert.isFalse(Interpreter.isEqual(ref, other));
        assert.isFalse(Interpreter.isEqual(other, ref));
      }
    });

    // integer == integer
    it("returns true for a boxed integer equal to another boxed integer", () => {
      const left = Type.integer(1);
      const right = Type.integer(1);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // integer != integer
    it("returns false for a boxed integer not equal to another boxed integer", () => {
      const left = Type.integer(1);
      const right = Type.integer(2);
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // integer == float
    it("returns true for a boxed integer equal to a boxed float", () => {
      const left = Type.integer(1);
      const right = Type.float(1.0);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // integer != float
    it("returns false for a boxed integer not equal to a boxed float", () => {
      const left = Type.integer(1);
      const right = Type.float(2.0);
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // integer != non-number
    it("returns false when a boxed integer is compared to a boxed value of non-number type", () => {
      const left = Type.integer(1);
      const right = Type.bitstring("1");
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // float == float
    it("returns true for a boxed float equal to another boxed float", () => {
      const left = Type.float(1.0);
      const right = Type.float(1.0);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // float != float
    it("returns false for a boxed float not equal to another boxed float", () => {
      const left = Type.float(1.0);
      const right = Type.float(2.0);
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // -0.0 == 0.0
    it("returns true for a boxed negative zero float compared to a boxed positive zero float", () => {
      const left = Type.float(-0.0);
      const right = Type.float(0.0);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // float == integer
    it("returns true for a boxed float equal to a boxed integer", () => {
      const left = Type.float(1.0);
      const right = Type.integer(1);
      const result = Interpreter.isEqual(left, right);

      assert.isTrue(result);
    });

    // float != integer
    it("returns false for a boxed float not equal to a boxed integer", () => {
      const left = Type.float(1.0);
      const right = Type.integer(2);
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // float != non-number
    it("returns false when a boxed float is compared to a boxed value of non-number type", () => {
      const left = Type.float(1.0);
      const right = Type.bitstring("1.0");
      const result = Interpreter.isEqual(left, right);

      assert.isFalse(result);
    });

    // [1] == [1.0]
    it("returns true for a boxed list holding an integer equal to a list holding a float", () => {
      const left = Type.list([Type.integer(1)]);
      const right = Type.list([Type.float(1.0)]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // [1] == [2.0]
    it("returns false for a boxed list holding an integer not equal to a list holding a float", () => {
      const left = Type.list([Type.integer(1)]);
      const right = Type.list([Type.float(2.0)]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    // [[1]] == [[1.0]]
    it("returns true for nested boxed lists holding an integer and a float of the same value", () => {
      const left = Type.list([Type.list([Type.integer(1)])]);
      const right = Type.list([Type.list([Type.float(1.0)])]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // [1 | 2] == [1 | 2.0]
    it("returns true for boxed improper lists whose tails are an integer and a float of the same value", () => {
      const left = Type.improperList([Type.integer(1), Type.integer(2)]);
      const right = Type.improperList([Type.integer(1), Type.float(2.0)]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // [1 | 2] == [1, 2]
    it("returns false for a boxed improper list compared to a proper list with the same items", () => {
      const left = Type.improperList([Type.integer(1), Type.integer(2)]);
      const right = Type.list([Type.integer(1), Type.integer(2)]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    // [1] == [1.0, 2]
    it("returns false for boxed lists of different lengths", () => {
      const left = Type.list([Type.integer(1)]);
      const right = Type.list([Type.float(1.0), Type.integer(2)]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    // {1} == {1.0}
    it("returns true for a boxed tuple holding an integer equal to a tuple holding a float", () => {
      const left = Type.tuple([Type.integer(1)]);
      const right = Type.tuple([Type.float(1.0)]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // %{a: 1} == %{a: 1.0}
    it("returns true for a boxed map whose value is an integer equal to a map whose value is a float", () => {
      const left = Type.map([[Type.atom("a"), Type.integer(1)]]);
      const right = Type.map([[Type.atom("a"), Type.float(1.0)]]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // %{a: 1} == %{a: 1, b: 2}
    it("returns false for a boxed map compared to a map holding it plus another key", () => {
      const left = Type.map([[Type.atom("a"), Type.integer(1)]]);

      const right = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    // %{1 => :x} == %{1.0 => :x}
    it("returns false for boxed maps whose keys are an integer and a float of the same value", () => {
      const left = Type.map([[Type.integer(1), Type.atom("x")]]);
      const right = Type.map([[Type.float(1.0), Type.atom("x")]]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    // [1] == {1}
    it("returns false for a boxed list compared to a boxed tuple with the same items", () => {
      const left = Type.list([Type.integer(1)]);
      const right = Type.tuple([Type.integer(1)]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    it("returns true for native records whose values are an integer and a float of the same value", () => {
      const left = nativeRecordFixture([Type.integer(1), Type.integer(2)]);
      const right = nativeRecordFixture([Type.float(1.0), Type.integer(2)]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // fun == fun
    it("returns true for a boxed local function compared to itself", () => {
      const fun = clauseFunFixture(0, [], contextFixture());

      assert.isTrue(Interpreter.isEqual(fun, fun));
    });

    // {fun} == {fun}
    it("returns true for boxed tuples holding the same local function", () => {
      const fun = clauseFunFixture(0, [], contextFixture());
      const left = Type.tuple([fun]);
      const right = Type.tuple([fun]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    // %{a: fun} == %{a: fun}
    it("returns true for boxed maps whose value is the same local function", () => {
      const fun = clauseFunFixture(0, [], contextFixture());
      const left = Type.map([[Type.atom("a"), fun]]);
      const right = Type.map([[Type.atom("a"), fun]]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    it("returns true for native records sharing a definition", () => {
      const left = nativeRecordFixture();

      const right = Type.nativeRecord(Type.nativeRecordDefinitionOf(left), [
        Type.float(1.0),
        Type.integer(2),
      ]);

      assert.isTrue(Interpreter.isEqual(left, right));
    });

    it("returns false for native records with different values", () => {
      const left = nativeRecordFixture([Type.integer(1), Type.integer(2)]);
      const right = nativeRecordFixture([Type.integer(1), Type.integer(3)]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    it("returns false for native records with the same values but different definitions", () => {
      const left = nativeRecordFixture();
      const right = nativeRecordFixture(undefined, {isExported: false});

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    it("returns false for a native record compared to a tuple", () => {
      const left = nativeRecordFixture();

      const right = Type.tuple([
        Type.atom("point"),
        Type.integer(1),
        Type.integer(2),
      ]);

      assert.isFalse(Interpreter.isEqual(left, right));
    });

    describe("compiled functions", () => {
      it("equal when made from the same definition with an equal env", () => {
        assert.isTrue(
          Interpreter.isEqual(compiledFunFixture(), compiledFunFixture()),
        );
      });

      it("equal when env items are equal but not strictly equal", () => {
        assert.isTrue(
          Interpreter.isEqual(
            compiledFunFixture([Type.integer(1)]),
            compiledFunFixture([Type.float(1.0)]),
          ),
        );
      });

      it("not equal when env items are not equal", () => {
        assert.isFalse(
          Interpreter.isEqual(
            compiledFunFixture([Type.integer(1)]),
            compiledFunFixture([Type.integer(2)]),
          ),
        );
      });

      it("equal when only the new uniqs differ", () => {
        const fun1 = compiledFunFixture();
        fun1.newUniq = Type.bitstring("is_equal_test_n1");

        const fun2 = compiledFunFixture();
        fun2.newUniq = Type.bitstring("is_equal_test_n2");

        assert.isTrue(Interpreter.isEqual(fun1, fun2));
      });
    });

    describe("deeply nested terms", () => {
      defineDeepEqualityTests(Interpreter.isEqual);

      it("compares numbers by value", () => {
        const term1 = deepTermFixture("tuple", {leaf: Type.integer(1)});
        const term2 = deepTermFixture("tuple", {leaf: Type.float(1.0)});

        assert.isTrue(Interpreter.isEqual(term1, term2));
      });
    });
  });

  describe("isLess()", () => {
    it("small integers", () => {
      assert.isTrue(Interpreter.isLess(Type.integer(1), Type.integer(2)));
      assert.isFalse(Interpreter.isLess(Type.integer(1), Type.integer(1)));
      assert.isFalse(Interpreter.isLess(Type.integer(2), Type.integer(1)));
    });

    it("an integer and a float", () => {
      assert.isTrue(Interpreter.isLess(Type.integer(1), Type.float(1.5)));
      assert.isFalse(Interpreter.isLess(Type.integer(1), Type.float(1.0)));
    });

    it("gives what compareTerms() gives for all pairs of terms", () => {
      for (const left of orderingTermsFixture()) {
        for (const right of orderingTermsFixture()) {
          assert.strictEqual(
            Interpreter.isLess(left, right),
            Interpreter.compareTerms(left, right) < 0,
            `${Interpreter.inspect(left)} < ${Interpreter.inspect(right)}`,
          );
        }
      }
    });
  });

  describe("isMatched()", () => {
    let context;

    beforeEach(() => {
      context = contextFixture();
    });

    it("is matched", () => {
      assert.isTrue(
        Interpreter.isMatched(Type.integer(1), Type.integer(1), context),
      );
    });

    it("is not matched", () => {
      assert.isFalse(
        Interpreter.isMatched(Type.integer(1), Type.integer(2), context),
      );
    });

    it("adds matched vars to __matched__ field", () => {
      const result = Interpreter.isMatched(
        Type.variablePattern("x"),
        Type.integer(9),
        context,
      );

      assert.isTrue(result);
      assert.deepStrictEqual(context.vars, {__matched__: {x: Type.integer(9)}});
    });

    // case <<1, 2>> do
    //   <<y, y>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated variable that gets different values", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(2), {type: "integer"}),
      ]);

      assert.isFalse(Interpreter.isMatched(left, right, context));
    });

    // case <<1, 1>> do
    //   <<y, y>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated variable that gets the same value", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
        Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
      ]);

      assert.isTrue(Interpreter.isMatched(left, right, context));
      assert.deepStrictEqual(context.vars.__matched__, {y: Type.integer(1)});
    });

    // case <<1.0::float-size(32), 2.0::float-size(32)>> do
    //   <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
    //   _fallback -> :no_match
    // end
    it("bitstring pattern with a repeated float variable that gets different values", () => {
      const left = Type.bitstringPattern([
        Type.bitstringSegment(Type.variablePattern("y"), {
          type: "float",
          size: Type.integer(32),
        }),
        Type.bitstringSegment(Type.variablePattern("y"), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      const right = Type.bitstring([
        Type.bitstringSegment(Type.float(1.0), {
          type: "float",
          size: Type.integer(32),
        }),
        Type.bitstringSegment(Type.float(2.0), {
          type: "float",
          size: Type.integer(32),
        }),
      ]);

      assert.isFalse(Interpreter.isMatched(left, right, context));
    });
  });

  describe("isMissingLambda()", () => {
    const args = Type.list([Type.integer(1)]);

    it("is true for a compiled fun whose code isn't on the page", () => {
      const fun = pendingFunFixture("is_missing_lambda_test_pending");

      assert.isTrue(Interpreter.isMissingLambda(fun, args));
    });

    it("is false for a fun whose code is there", () => {
      assert.isFalse(Interpreter.isMissingLambda(compiledFunFixture(), args));
    });

    it("is false for a fun whose code was registered after the fun was made", () => {
      const fun = pendingFunFixture("is_missing_lambda_test_registered");
      defineLambdaFixture("is_missing_lambda_test_registered", 0, 12345);

      assert.isFalse(Interpreter.isMissingLambda(fun, args));
    });

    it("is false for what can't be called with the args", () => {
      const fun = pendingFunFixture("is_missing_lambda_test_bad_call");

      for (const [term, badArgs] of [
        [Type.atom("a"), args],
        [fun, Type.list()],
        [fun, Type.atom("a")],
        [fun, Type.improperList([Type.integer(1), Type.integer(2)])],
      ]) {
        assert.isFalse(Interpreter.isMissingLambda(term, badArgs));
      }
    });
  });

  describe("isNativeRecordAccessible()", () => {
    const isNativeRecordAccessible = Interpreter.isNativeRecordAccessible;

    it("exported record, no module", () => {
      assert.isTrue(isNativeRecordAccessible(nativeRecordFixture(), null));
    });

    it("exported record of another module", () => {
      assert.isTrue(isNativeRecordAccessible(nativeRecordFixture(), "other"));
    });

    it("unexported record, no module", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assert.isFalse(isNativeRecordAccessible(record, null));
    });

    it("unexported record of the given module", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assert.isTrue(isNativeRecordAccessible(record, "nr"));
    });

    it("unexported record of another module", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assert.isFalse(isNativeRecordAccessible(record, "other"));
    });

    it("tuple", () => {
      const tuple = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assert.isFalse(isNativeRecordAccessible(tuple, null));
    });
  });

  describe("isNativeRecordOf()", () => {
    const isNativeRecordOf = Interpreter.isNativeRecordOf;

    it("matching module and name", () => {
      assert.isTrue(isNativeRecordOf(nativeRecordFixture(), "nr", "point"));
    });

    it("unexported record with matching module and name", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assert.isTrue(isNativeRecordOf(record, "nr", "point"));
    });

    it("another module", () => {
      assert.isFalse(isNativeRecordOf(nativeRecordFixture(), "other", "point"));
    });

    it("another name", () => {
      assert.isFalse(isNativeRecordOf(nativeRecordFixture(), "nr", "other"));
    });

    it("tuple", () => {
      const tuple = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assert.isFalse(isNativeRecordOf(tuple, "nr", "point"));
    });
  });

  describe("isProcessExit()", () => {
    it("returns true for a process exit", () => {
      const error = new ProcessExit(Type.atom("my_reason"));

      assert.isTrue(Interpreter.isProcessExit(error));
    });

    it("returns false for any other thrown value", () => {
      assert.isFalse(
        Interpreter.isProcessExit(new HologramBoxedError(Type.atom("badarg"))),
      );

      assert.isFalse(Interpreter.isProcessExit(null));
    });
  });

  describe("isStrictlyEqual()", () => {
    const isStrictlyEqual = Interpreter.isStrictlyEqual;

    describe("atoms", () => {
      it("equal", () => {
        const atom1 = Type.atom("abc");
        const atom2 = Type.atom("abc");

        assert.isTrue(isStrictlyEqual(atom1, atom2));
      });

      it("not equal", () => {
        const atom1 = Type.atom("abc");
        const atom2 = Type.atom("xyz");

        assert.isFalse(isStrictlyEqual(atom1, atom2));
      });
    });

    describe("bitstrings", () => {
      describe("equal", () => {
        it("both have text field", () => {
          const left = Type.bitstring("abc");
          const right = Type.bitstring("abc");

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("both have bytes field", () => {
          const left = Bitstring.fromBytes([97, 98, 99]);
          const right = Bitstring.fromBytes([97, 98, 99]);

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has text field, right has bytes field", () => {
          const left = Type.bitstring("abc");
          const right = Bitstring.fromBytes([97, 98, 99]);

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has bytes field, right has text field", () => {
          const left = Bitstring.fromBytes([97, 98, 99]);
          const right = Type.bitstring("abc");

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("both decoded as not text", () => {
          const left = Bitstring.fromBytes([0xff]);
          Bitstring.maybeSetTextFromBytes(left);

          const right = Bitstring.fromBytes([0xff]);
          Bitstring.maybeSetTextFromBytes(right);

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("lone surrogate and U+FFFD", () => {
          const left = Type.bitstring("a\uD800");
          const right = Type.bitstring("a\uFFFD");

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("U+FFFD and lone surrogate", () => {
          const left = Type.bitstring("a\uFFFD");
          const right = Type.bitstring("a\uD800");

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });

        it("different lone surrogates", () => {
          const left = Type.bitstring("a\uD800");
          const right = Type.bitstring("a\uDC00");

          assert.isTrue(Interpreter.isStrictlyEqual(left, right));
        });
      });

      describe("not equal - different length", () => {
        it("both have text field", () => {
          const left = Type.bitstring("abc");
          const right = Type.bitstring("ab");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));

          // Still the same as fresh terms, so neither holds bytes
          assert.deepStrictEqual(left, Type.bitstring("abc"));
          assert.deepStrictEqual(right, Type.bitstring("ab"));
        });

        it("both have bytes field", () => {
          const left = Bitstring.fromBytes([97, 98, 99]);
          const right = Bitstring.fromBytes([97, 98]);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has text field, right has bytes field", () => {
          const left = Type.bitstring("abc");
          const right = Bitstring.fromBytes([97, 98]);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has bytes field, right has text field", () => {
          const left = Bitstring.fromBytes([97, 98]);
          const right = Type.bitstring("abc");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("both decoded as not text", () => {
          const left = Bitstring.fromBytes([0xff]);
          Bitstring.maybeSetTextFromBytes(left);

          const right = Bitstring.fromBytes([0xff, 0x00, 0xff, 0x00]);
          Bitstring.maybeSetTextFromBytes(right);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("lone byte order mark read as text", () => {
          const left = Bitstring.fromBytes([0xef, 0xbb, 0xbf]);
          Bitstring.toText(left);

          const right = Type.bitstring("");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });
      });

      describe("not equal - different content", () => {
        it("both have text field", () => {
          const left = Type.bitstring("abc");
          const right = Type.bitstring("xyz");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));

          // Still the same as fresh terms, so neither holds bytes
          assert.deepStrictEqual(left, Type.bitstring("abc"));
          assert.deepStrictEqual(right, Type.bitstring("xyz"));
        });

        it("both have bytes field", () => {
          const left = Bitstring.fromBytes([97, 98, 99]);
          const right = Bitstring.fromBytes([97, 98, 100]);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has text field, right has bytes field", () => {
          const left = Type.bitstring("abc");
          const right = Bitstring.fromBytes([97, 98, 100]);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("left has bytes field, right has text field", () => {
          const left = Bitstring.fromBytes([97, 98, 100]);
          const right = Type.bitstring("abc");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("both decoded as not text", () => {
          const left = Bitstring.fromBytes([0xff]);
          Bitstring.maybeSetTextFromBytes(left);

          const right = Bitstring.fromBytes([0xfe]);
          Bitstring.maybeSetTextFromBytes(right);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("leading byte order mark read as text", () => {
          const left = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x61]);
          Bitstring.toText(left);

          const right = Type.bitstring("a");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("lone surrogate in one of the texts", () => {
          const left = Type.bitstring("a\uD800");
          const right = Type.bitstring("b\uFFFD");

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });

        it("leftover bits count is different", () => {
          const left = Bitstring.fromBytes([97, 98, 99], 2);
          const right = Bitstring.fromBytes([97, 98, 99], 3);

          assert.isFalse(Interpreter.isStrictlyEqual(left, right));
        });
      });
    });

    describe("floats", () => {
      it("equal", () => {
        const float1 = Type.float(1.23);
        const float2 = Type.float(1.23);

        assert.isTrue(isStrictlyEqual(float1, float2));
      });

      it("not equal", () => {
        const float1 = Type.float(1.23);
        const float2 = Type.float(2.34);

        assert.isFalse(isStrictlyEqual(float1, float2));
      });

      it("negative zero vs positive zero", () => {
        assert.isFalse(isStrictlyEqual(Type.float(-0.0), Type.float(0.0)));
      });

      it("positive zero vs negative zero", () => {
        assert.isFalse(isStrictlyEqual(Type.float(0.0), Type.float(-0.0)));
      });

      it("negative zero vs negative zero", () => {
        assert.isTrue(isStrictlyEqual(Type.float(-0.0), Type.float(-0.0)));
      });
    });

    describe("functions", () => {
      const dummyClauses = ["clause_dummy_1", "clause_dummy_2"];
      const context = contextFixture({});

      describe("captures", () => {
        it("equal", () => {
          const function1 = Type.functionCapture(
            "MyModule",
            "my_function",
            3,
            context,
          );

          const function2 = Type.functionCapture(
            "MyModule",
            "my_function",
            3,
            context,
          );

          assert.isTrue(isStrictlyEqual(function1, function2));
        });

        describe("not equal", () => {
          it("different module", () => {
            const function1 = Type.functionCapture(
              "MyModule1",
              "my_function",
              3,
              context,
            );

            const function2 = Type.functionCapture(
              "MyModule2",
              "my_function",
              3,
              context,
            );

            assert.isFalse(isStrictlyEqual(function1, function2));
          });

          it("different function", () => {
            const function1 = Type.functionCapture(
              "MyModule",
              "my_function_1",
              3,
              context,
            );

            const function2 = Type.functionCapture(
              "MyModule",
              "my_function_2",
              3,
              context,
            );

            assert.isFalse(isStrictlyEqual(function1, function2));
          });

          it("different arity", () => {
            const function1 = Type.functionCapture(
              "MyModule",
              "my_function",
              3,
              context,
            );

            const function2 = Type.functionCapture(
              "MyModule",
              "my_function",
              4,
              context,
            );

            assert.isFalse(isStrictlyEqual(function1, function2));
          });
        });
      });

      describe("compiled functions", () => {
        const buildFun = ({
          module = "my_module",
          index = 0,
          oldUniq = 12345,
          env = [Type.atom("a")],
          newUniq = null,
        } = {}) =>
          Type.compiledFunction(
            Type.atom(module),
            "-my_fun/0-fun-0-",
            1,
            index,
            oldUniq,
            env,
            (...args) => Type.tuple(args),
            newUniq,
          );

        it("equal when made from the same definition with the same env", () => {
          assert.isTrue(isStrictlyEqual(buildFun(), buildFun()));
        });

        it("equal when the new uniqs are equal", () => {
          assert.isTrue(
            isStrictlyEqual(
              buildFun({newUniq: Type.bitstring("strict_equal_nu1")}),
              buildFun({newUniq: Type.bitstring("strict_equal_nu1")}),
            ),
          );
        });

        it("equal to itself", () => {
          const fun = buildFun();

          assert.isTrue(isStrictlyEqual(fun, fun));
        });

        describe("not equal", () => {
          it("different env", () => {
            assert.isFalse(
              isStrictlyEqual(buildFun(), buildFun({env: [Type.atom("b")]})),
            );
          });

          it("env items equal but not strictly equal", () => {
            assert.isFalse(
              isStrictlyEqual(
                buildFun({env: [Type.integer(1)]}),
                buildFun({env: [Type.float(1.0)]}),
              ),
            );
          });

          it("different env length", () => {
            assert.isFalse(
              isStrictlyEqual(
                buildFun(),
                buildFun({env: [Type.atom("a"), Type.atom("a")]}),
              ),
            );
          });

          it("different index", () => {
            assert.isFalse(isStrictlyEqual(buildFun(), buildFun({index: 1})));
          });

          it("same index with a different oldUniq", () => {
            assert.isFalse(
              isStrictlyEqual(buildFun(), buildFun({oldUniq: 54321})),
            );
          });

          it("only one has a new uniq", () => {
            assert.isFalse(
              isStrictlyEqual(
                buildFun({newUniq: Type.bitstring("strict_equal_nu1")}),
                buildFun(),
              ),
            );
          });

          it("different new uniq", () => {
            assert.isFalse(
              isStrictlyEqual(
                buildFun({newUniq: Type.bitstring("strict_equal_nu1")}),
                buildFun({newUniq: Type.bitstring("strict_equal_nu2")}),
              ),
            );
          });

          it("different module", () => {
            assert.isFalse(
              isStrictlyEqual(buildFun(), buildFun({module: "other_module"})),
            );
          });

          it("compiled function vs capture", () => {
            const capture = Type.functionCapture(
              "my_module",
              "my_fun",
              1,
              context,
            );

            assert.isFalse(isStrictlyEqual(buildFun(), capture));
            assert.isFalse(isStrictlyEqual(capture, buildFun()));
          });
        });
      });

      it("the same local function", () => {
        const fun = clauseFunFixture(3, dummyClauses, context);

        assert.isTrue(isStrictlyEqual(fun, fun));
      });

      it("the same local function inside a tuple", () => {
        const fun = clauseFunFixture(3, dummyClauses, context);

        assert.isTrue(isStrictlyEqual(Type.tuple([fun]), Type.tuple([fun])));
      });

      it("the same local function as a map value", () => {
        const fun = clauseFunFixture(3, dummyClauses, context);
        const map1 = Type.map([[Type.atom("a"), fun]]);
        const map2 = Type.map([[Type.atom("a"), fun]]);

        assert.isTrue(isStrictlyEqual(map1, map2));
      });
    });

    describe("integers", () => {
      it("equal", () => {
        const integer1 = Type.integer(123);
        const integer2 = Type.integer(123);

        assert.isTrue(isStrictlyEqual(integer1, integer2));
      });

      it("not equal", () => {
        const integer1 = Type.integer(123);
        const integer2 = Type.integer(234);

        assert.isFalse(isStrictlyEqual(integer1, integer2));
      });

      it("equal, past 2^53", () => {
        const integer1 = Type.integer(2n ** 60n);
        const integer2 = Type.integer(2n ** 60n);

        assert.isTrue(isStrictlyEqual(integer1, integer2));
      });

      it("not equal, past 2^53", () => {
        const integer1 = Type.integer(2n ** 60n);
        const integer2 = Type.integer(2n ** 60n + 1n);

        assert.isFalse(isStrictlyEqual(integer1, integer2));
      });

      it("not equal, number and BigInt on both sides of 2^53", () => {
        const integer1 = Type.integer(2 ** 53 - 1);
        const integer2 = Type.integer(2n ** 53n);

        assert.isFalse(isStrictlyEqual(integer1, integer2));
        assert.isFalse(isStrictlyEqual(integer2, integer1));
      });

      it("integer and float of the same value", () => {
        assert.isFalse(isStrictlyEqual(Type.integer(1), Type.float(1.0)));
      });
    });

    describe("lists", () => {
      it("equal", () => {
        const list1 = Type.list([Type.integer(1), Type.float(2.34)]);
        const list2 = Type.list([Type.integer(1), Type.float(2.34)]);

        assert.isTrue(isStrictlyEqual(list1, list2));
      });

      it("not equal", () => {
        const list1 = Type.list([Type.integer(1), Type.float(2.34)]);
        const list2 = Type.list([Type.integer(1), Type.float(3.45)]);

        assert.isFalse(isStrictlyEqual(list1, list2));
      });

      it("different lengths", () => {
        const list1 = Type.list([Type.integer(1)]);
        const list2 = Type.list([Type.integer(1), Type.integer(2)]);

        assert.isFalse(isStrictlyEqual(list1, list2));
      });

      it("proper and improper with the same items", () => {
        const list1 = Type.list([Type.integer(1), Type.integer(2)]);
        const list2 = Type.improperList([Type.integer(1), Type.integer(2)]);

        assert.isFalse(isStrictlyEqual(list1, list2));
      });

      it("equal improper", () => {
        const list1 = Type.improperList([Type.integer(1), Type.integer(2)]);
        const list2 = Type.improperList([Type.integer(1), Type.integer(2)]);

        assert.isTrue(isStrictlyEqual(list1, list2));
      });
    });

    describe("maps", () => {
      it("equal", () => {
        const map1 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.float(2.34)],
        ]);

        const map2 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.float(2.34)],
        ]);

        assert.isTrue(isStrictlyEqual(map1, map2));
      });

      it("not equal", () => {
        const map1 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.float(2.34)],
        ]);

        const map2 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.float(3.45)],
        ]);

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("left map is a subset of the right map", () => {
        const map1 = Type.map([[Type.atom("a"), Type.integer(1)]]);

        const map2 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]);

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("right map is a subset of the left map", () => {
        const map1 = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]);

        const map2 = Type.map([[Type.atom("a"), Type.integer(1)]]);

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("same size, different keys", () => {
        const map1 = Type.map([[Type.atom("a"), Type.integer(1)]]);
        const map2 = Type.map([[Type.atom("b"), Type.integer(1)]]);

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("left map is empty, right map is not", () => {
        const map1 = Type.map();
        const map2 = Type.map([[Type.atom("a"), Type.integer(1)]]);

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("right map is empty, left map is not", () => {
        const map1 = Type.map([[Type.atom("a"), Type.integer(1)]]);
        const map2 = Type.map();

        assert.isFalse(isStrictlyEqual(map1, map2));
      });

      it("both maps are empty", () => {
        assert.isTrue(isStrictlyEqual(Type.map(), Type.map()));
      });
    });

    describe("native records", () => {
      const rec = nativeRecordFixture;

      it("equal, sharing a definition", () => {
        const record1 = rec();

        const record2 = Type.nativeRecord(
          Type.nativeRecordDefinitionOf(record1),
          [Type.integer(1), Type.integer(2)],
        );

        assert.isTrue(isStrictlyEqual(record1, record2));
      });

      it("equal, built from separate definitions", () => {
        assert.isTrue(isStrictlyEqual(rec(), rec()));
      });

      it("integer and float of the same value inside", () => {
        const record1 = rec([Type.integer(1), Type.integer(2)]);
        const record2 = rec([Type.float(1.0), Type.integer(2)]);

        assert.isFalse(isStrictlyEqual(record1, record2));
      });

      describe("not equal", () => {
        it("different module", () => {
          assert.isFalse(isStrictlyEqual(rec(), rec(undefined, {module: "a"})));
        });

        it("different name", () => {
          assert.isFalse(isStrictlyEqual(rec(), rec(undefined, {name: "a"})));
        });

        it("different export", () => {
          const record = rec(undefined, {isExported: false});
          assert.isFalse(isStrictlyEqual(rec(), record));
        });

        it("different field order", () => {
          const record = rec(undefined, {fieldNames: ["y", "x"]});
          assert.isFalse(isStrictlyEqual(rec(), record));
        });

        it("different field count", () => {
          const record = rec([Type.integer(1)], {fieldNames: ["x"]});
          assert.isFalse(isStrictlyEqual(rec(), record));
        });

        it("different values", () => {
          const record = rec([Type.integer(1), Type.integer(3)]);
          assert.isFalse(isStrictlyEqual(rec(), record));
        });
      });
    });

    describe("PIDs", () => {
      it("equal", () => {
        const pid1 = Type.pid("my_node", [11, 222, 3]);
        const pid2 = Type.pid("my_node", [11, 222, 3]);

        assert.isTrue(isStrictlyEqual(pid1, pid2));
      });

      describe("not equal", () => {
        it("different node", () => {
          const pid1 = Type.pid("my_node_1", [11, 222, 3]);
          const pid2 = Type.pid("my_node_2", [11, 222, 3]);

          assert.isFalse(isStrictlyEqual(pid1, pid2));
        });

        it("different id", () => {
          const pid1 = Type.pid("my_node", [11, 222, 3]);
          const pid2 = Type.pid("my_node", [12, 222, 3]);

          assert.isFalse(isStrictlyEqual(pid1, pid2));
        });

        it("different serial", () => {
          const pid1 = Type.pid("my_node", [11, 222, 3]);
          const pid2 = Type.pid("my_node", [11, 333, 3]);

          assert.isFalse(isStrictlyEqual(pid1, pid2));
        });

        it("different creation", () => {
          const pid1 = Type.pid("my_node", [11, 222, 3]);
          const pid2 = Type.pid("my_node", [11, 222, 4]);

          assert.isFalse(isStrictlyEqual(pid1, pid2));
        });
      });
    });

    describe("ports", () => {
      it("equal", () => {
        const port1 = Type.port("my_node", [11, 3]);
        const port2 = Type.port("my_node", [11, 3]);

        assert.isTrue(isStrictlyEqual(port1, port2));
      });

      describe("not equal", () => {
        it("different node", () => {
          const port1 = Type.port("my_node_1", [11, 3]);
          const port2 = Type.port("my_node_2", [11, 3]);

          assert.isFalse(isStrictlyEqual(port1, port2));
        });

        it("different id", () => {
          const port1 = Type.port("my_node", [11, 3]);
          const port2 = Type.port("my_node", [22, 3]);

          assert.isFalse(isStrictlyEqual(port1, port2));
        });

        it("different creation", () => {
          const port1 = Type.port("my_node", [11, 3]);
          const port2 = Type.port("my_node", [11, 4]);

          assert.isFalse(isStrictlyEqual(port1, port2));
        });
      });
    });

    describe("references", () => {
      it("equal", () => {
        const ref1 = Type.reference("my_node", 0, [3, 2, 1]);
        const ref2 = Type.reference("my_node", 0, [3, 2, 1]);

        assert.isTrue(isStrictlyEqual(ref1, ref2));
      });

      it("equal, different numbers of trailing zero ID words", () => {
        const ref = Type.reference("my_node", 0, [5]);

        for (const idWords of [
          [5, 0],
          [5, 0, 0, 0, 0],
        ]) {
          const other = Type.reference("my_node", 0, idWords);

          assert.isTrue(isStrictlyEqual(ref, other));
          assert.isTrue(isStrictlyEqual(other, ref));
        }
      });

      describe("not equal", () => {
        it("different node", () => {
          const ref1 = Type.reference("my_node_1", 0, [3, 2, 1]);
          const ref2 = Type.reference("my_node_2", 0, [3, 2, 1]);

          assert.isFalse(isStrictlyEqual(ref1, ref2));
        });

        it("different creation number", () => {
          const ref1 = Type.reference("my_node", 0, [3, 2, 1]);
          const ref2 = Type.reference("my_node", 4, [3, 2, 1]);

          assert.isFalse(isStrictlyEqual(ref1, ref2));
        });

        it("different ID word 1", () => {
          const ref1 = Type.reference("my_node", 0, [3, 2, 1]);
          const ref2 = Type.reference("my_node", 0, [4, 2, 1]);

          assert.isFalse(isStrictlyEqual(ref1, ref2));
        });

        it("different ID word 2", () => {
          const ref1 = Type.reference("my_node", 0, [3, 2, 1]);
          const ref2 = Type.reference("my_node", 0, [3, 4, 1]);

          assert.isFalse(isStrictlyEqual(ref1, ref2));
        });

        it("different ID word 3", () => {
          const ref1 = Type.reference("my_node", 0, [3, 2, 1]);
          const ref2 = Type.reference("my_node", 0, [3, 2, 4]);

          assert.isFalse(isStrictlyEqual(ref1, ref2));
        });

        it("different number of ID words, the extra one not zero", () => {
          const ref = Type.reference("my_node", 0, [5]);

          for (const idWords of [
            [0, 5],
            [5, 1],
          ]) {
            const other = Type.reference("my_node", 0, idWords);

            assert.isFalse(isStrictlyEqual(ref, other));
            assert.isFalse(isStrictlyEqual(other, ref));
          }
        });
      });
    });

    describe("tuples", () => {
      it("equal", () => {
        const tuple1 = Type.tuple([Type.integer(1), Type.float(2.34)]);
        const tuple2 = Type.tuple([Type.integer(1), Type.float(2.34)]);

        assert.isTrue(isStrictlyEqual(tuple1, tuple2));
      });

      it("not equal", () => {
        const tuple1 = Type.tuple([Type.integer(1), Type.float(2.34)]);
        const tuple2 = Type.tuple([Type.integer(1), Type.float(3.45)]);

        assert.isFalse(isStrictlyEqual(tuple1, tuple2));
      });

      it("negative zero float item vs positive zero float item", () => {
        const tuple1 = Type.tuple([Type.float(-0.0)]);
        const tuple2 = Type.tuple([Type.float(0.0)]);

        assert.isFalse(isStrictlyEqual(tuple1, tuple2));
      });
    });

    it("equal but not strictly equal", () => {
      assert.isFalse(isStrictlyEqual(Type.integer(1), Type.float(1.0)));
    });

    describe("deeply nested terms", () => {
      defineDeepEqualityTests(isStrictlyEqual);

      it("compares numbers exactly", () => {
        const term1 = deepTermFixture("tuple", {leaf: Type.integer(1)});
        const term2 = deepTermFixture("tuple", {leaf: Type.float(1.0)});

        assert.isFalse(isStrictlyEqual(term1, term2));
      });
    });
  });

  describe("isUnexported()", () => {
    it("tells whether the proxy's list of exports lacks the function", () => {
      const moduleProxy = {__exports__: new Set(["my_fun/1"])};

      assert.isFalse(Interpreter.isUnexported(moduleProxy, "my_fun/1"));
      assert.isTrue(Interpreter.isUnexported(moduleProxy, "my_fun/2"));
    });

    it("is false for a proxy without a list of exports", () => {
      assert.isFalse(Interpreter.isUnexported({}, "my_fun/1"));
    });
  });

  describe("keywordDeleteKey()", () => {
    const key = Type.atom("b");
    const pairA = Type.tuple([Type.atom("a"), Type.integer(1)]);
    const pairB = Type.tuple([key, Type.integer(2)]);
    const pairC = Type.tuple([Type.integer(3), Type.integer(4)]);

    it("returns the keywords without any pair with the key", () => {
      assert.deepStrictEqual(
        Interpreter.keywordDeleteKey(
          Type.list([pairB, pairA, pairB, pairC]),
          key,
          null,
        ),
        Type.list([pairA, pairC]),
      );
    });

    it("returns an empty list for an empty list", () => {
      assert.deepStrictEqual(
        Interpreter.keywordDeleteKey(Type.list(), key, null),
        Type.list(),
      );
    });

    it("raises FunctionClauseError with the rest from the first item that isn't a pair", () => {
      const triple = Type.tuple([key, Type.integer(1), Type.integer(2)]);

      for (const [keywords, rest] of [
        [Type.list([pairA, key, pairB]), Type.list([key, pairB])],
        [Type.list([pairB, triple]), Type.list([triple])],
        [Type.improperList([pairA, key]), key],
      ]) {
        assertBoxedError(
          () => Interpreter.keywordDeleteKey(keywords, key, null),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Keyword.delete_key/2", [rest, key]),
        );
      }
    });
  });

  describe("keywordGet()", () => {
    const key = Type.atom("b");
    const defaultValue = Type.atom("my_default_value");

    const keywordGet = (keywords, givenKey = key) =>
      Interpreter.keywordGet(keywords, givenKey, defaultValue);

    it("returns the value of the first pair with the key", () => {
      const keywords = Type.keywordList([
        [Type.atom("a"), Type.integer(1)],
        [key, Type.integer(2)],
        [key, Type.integer(3)],
      ]);

      assert.deepStrictEqual(keywordGet(keywords), Type.integer(2));
    });

    it("returns a nil value as it is", () => {
      const keywords = Type.keywordList([[key, Type.nil()]]);

      assert.deepStrictEqual(keywordGet(keywords), Type.nil());
    });

    it("returns the default value when there is no pair with the key", () => {
      assert.strictEqual(keywordGet(Type.list()), defaultValue);

      assert.strictEqual(
        keywordGet(Type.keywordList([[Type.atom("a"), Type.integer(1)]])),
        defaultValue,
      );
    });

    it("raises FunctionClauseError for keywords that aren't a list", () => {
      const keywords = Type.atom("abc");

      assertBoxedError(
        () => keywordGet(keywords),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Keyword.get/3", [
          keywords,
          key,
          defaultValue,
        ]),
      );
    });

    it("raises FunctionClauseError for a key that isn't an atom", () => {
      const integerKey = Type.integer(1);

      assertBoxedError(
        () => keywordGet(Type.list(), integerKey),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Keyword.get/3", [
          Type.list(),
          integerKey,
          defaultValue,
        ]),
      );
    });

    it("raises CaseClauseError when the tuple with the key isn't a pair", () => {
      for (const tuple of [
        Type.tuple([key]),
        Type.tuple([key, Type.integer(1), Type.integer(2)]),
      ]) {
        assertBoxedError(
          () => keywordGet(Type.list([tuple])),
          "CaseClauseError",
          buildCaseClauseErrorMsg(tuple),
        );
      }
    });
  });

  describe("literalSet()", () => {
    it("returns a set that finds the literals the function returns", () => {
      const set = Interpreter.literalSet(() => [
        Type.atom("a"),
        Type.integer(1),
      ]);

      assert.isTrue(set.has(Type.atom("a")));
      assert.isTrue(set.has(Type.integer(1)));
      assert.isFalse(set.has(Type.atom("b")));
    });

    it("runs the function on the first lookup, not before", () => {
      let buildCount = 0;

      const set = Interpreter.literalSet(() => {
        ++buildCount;
        return [Type.atom("a")];
      });

      assert.equal(buildCount, 0);

      set.has(Type.atom("a"));

      assert.equal(buildCount, 1);
    });
  });

  describe("markTailCall()", () => {
    const buildFrame = () => ({
      module: "my_module",
      function: "my_fun",
      arityOrArgs: 1,
      file: null,
      line: null,
      errorInfo: null,
      hidden: false,
    });

    beforeEach(() => {
      CallStack.reset();
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("records the location of the tail call and hides the frame", () => {
      const frame = buildFrame();
      CallStack.push(frame);

      Interpreter.markTailCall("my_module.erl", 22);

      assert.deepStrictEqual(frame, {
        ...buildFrame(),
        file: "my_module.erl",
        line: 22,
        hidden: true,
        site: 0,
      });

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });

    it("records the site of the tail call, which is 0 when none is given", () => {
      const frame = buildFrame();
      CallStack.push(frame);

      Interpreter.markTailCall("my_module.erl", 22, 3);
      assert.equal(frame.site, 3);

      Interpreter.markTailCall("my_module.erl", 22);
      assert.equal(frame.site, 0);
    });

    it("clears the file and line for a tail call without a line", () => {
      const frame = {...buildFrame(), file: "my_module.erl", line: 7};
      CallStack.push(frame);

      Interpreter.markTailCall(null, null, 3);

      assert.deepStrictEqual(frame, {...buildFrame(), hidden: true, site: 3});
    });

    it("only hides the frame when no location is given", () => {
      const frame = {
        ...buildFrame(),
        file: "my_module.erl",
        line: 7,
        site: 3,
      };

      CallStack.push(frame);

      Interpreter.markTailCall();

      assert.deepStrictEqual(frame, {
        ...buildFrame(),
        file: "my_module.erl",
        line: 7,
        hidden: true,
        site: 3,
      });
    });

    it("does nothing when no frame is being tracked", () => {
      Interpreter.markTailCall("my_module.erl", 22);

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("loadedModuleNames()", () => {
    afterEach(() => {
      delete globalThis.Erlang_Loaded_Names_Test;
      delete globalThis.loadedNamesTest;
    });

    it("gives the names of the modules whose proxies are globals", () => {
      globalThis.Erlang_Loaded_Names_Test = {
        __exModule__: Type.atom("loaded_names_test"),
      };

      assert.includeMembers(Interpreter.loadedModuleNames(), [
        "erlang",
        "lists",
        "Elixir.String.Chars",
        "loaded_names_test",
      ]);
    });

    it("leaves out a global named like a module that isn't one", () => {
      const names = Interpreter.loadedModuleNames();
      globalThis.Erlang_Loaded_Names_Test = {};

      assert.deepStrictEqual(Interpreter.loadedModuleNames(), names);
    });

    it("doesn't read the globals that aren't named like a module", () => {
      let isRead = false;

      Object.defineProperty(globalThis, "loadedNamesTest", {
        configurable: true,
        enumerable: true,
        get: () => {
          isRead = true;
          return null;
        },
      });

      Interpreter.loadedModuleNames();

      assert.isFalse(isRead);
    });
  });

  // IMPORTANT!
  // Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/match_operator_test.exs
  // Always update both together.
  // A failed match returns false here, and raises MatchError in the Elixir test.
  //
  // left and right args are not stored in temporary variables but used directly in matchOperator() call,
  // to make the test as close as possible to real behaviour in which the matchOperator() call is encoded as a whole.
  describe("matchOperator()", () => {
    const varsWithEmptyMatchedValues = {a: Type.integer(9), __matched__: {}};

    let context;

    beforeEach(() => {
      context = contextFixture({vars: {a: Type.integer(9)}});
    });

    describe("atom type", () => {
      // :abc = :abc
      it("left atom == right atom", () => {
        const result = Interpreter.matchOperator(
          Type.atom("abc"),
          Type.atom("abc"),
          context,
        );

        assert.deepStrictEqual(result, Type.atom("abc"));
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      // :abc = :xyz
      it("left atom != right atom", () => {
        const myAtom = Type.atom("xyz");

        const result = Interpreter.matchOperator(
          myAtom,
          Type.atom("abc"),
          context,
        );

        assert.isFalse(result);
      });

      // :abc = 2
      it("left atom != right non-atom", () => {
        const myInteger = Type.integer(2);

        const result = Interpreter.matchOperator(
          myInteger,
          Type.atom("abc"),
          context,
        );

        assert.isFalse(result);
      });
    });

    describe("bitstring type", () => {
      const emptyBitstringPattern = Type.bitstringPattern([]);
      const emptyBitstringValue = Type.bitstring([]);

      const multiSegmentBitstringValue = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        Type.bitstringSegment(Type.integer(2), {type: "integer"}),
      ]);

      // <<>> = <<>>
      it("left empty bitstring == right empty bitstring", () => {
        const result = Interpreter.matchOperator(
          emptyBitstringValue,
          emptyBitstringPattern,
          context,
        );

        assertBoxedStrictEqual(result, emptyBitstringValue);
      });

      // <<>> = <<1::1, 0::1>>
      it("left empty bitstring != right non-empty bitstring", () => {
        const myBitstring = Type.bitstring([1, 0]);

        const result = Interpreter.matchOperator(
          myBitstring,
          emptyBitstringPattern,
          context,
        );

        assert.isFalse(result);
      });

      // <<>> = :abc
      it("left empty bitstring != right non-bitstring", () => {
        const myAtom = Type.atom("abc");

        const result = Interpreter.matchOperator(
          myAtom,
          emptyBitstringPattern,
          context,
        );

        assert.isFalse(result);
      });

      it("left literal single-segment bitstring == right literal single-segment bitstring", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      it("left literal single-segment bitstring != right literal single-segment bitstring", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      it("left literal single-segment bitstring != right non-bitstring", () => {
        const myAtom = Type.atom("abc");

        const result = Interpreter.matchOperator(
          myAtom,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      it("multiple literal bitstring segments", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.integer(0), {
              type: "integer",
              size: Type.integer(1),
            }),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.integer(0), {
              type: "integer",
              size: Type.integer(1),
            }),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(1),
          }),
          Type.bitstringSegment(Type.integer(0), {
            type: "integer",
            size: Type.integer(1),
          }),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      it("multiple literal float segments", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.float(1.0), {type: "float"}),
            Type.bitstringSegment(Type.float(2.0), {type: "float"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(1.0), {type: "float"}),
            Type.bitstringSegment(Type.float(2.0), {type: "float"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
          Type.bitstringSegment(Type.float(2.0), {type: "float"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      // <<1.1::float-size(32)>> = <<1.1::float-size(32)>>
      it("float segment with a literal value that doesn't fit 32 bits", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.float(1.1), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(1.1), {
              type: "float",
              size: Type.integer(32),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<1.1::float-size(16)>> = <<1.1::float-size(16)>>
      it("float segment with a literal value that doesn't fit 16 bits", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.float(1.1), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(1.1), {
              type: "float",
              size: Type.integer(16),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<-0.0::float-size(16)>> = <<0::16>>
      it("literal negative zero float segment against positive zero", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(0), {
            type: "integer",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(-0.0), {
              type: "float",
              size: Type.integer(16),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<1::float>> = <<1.0::float>>
      // (the compiler turns the integer literal into a float)
      it("literal integer float segment", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.float(1.0), {type: "float"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(1.0), {type: "float"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.float(1.0), {type: "float"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      // <<-1::float>> = <<-1.0::float>>
      // (the compiler turns the integer literal into a float)
      it("literal negative integer float segment", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.float(-1.0), {type: "float"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      // x = 0; <<^x::float>> = <<0.0::float>>
      it("pinned integer float segment", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.float(0.0), {type: "float"}),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(0), {type: "float"}),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      describe("integer segment wider than the BEAM's integers", () => {
        const matchValue = (right, signedness) => {
          const left = Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("value"), {
              type: "integer",
              size: Type.integer(4_194_241),
              signedness,
            }),
          ]);

          return Interpreter.matchOperator(right, left, context);
        };

        // <<value::size(4_194_241)>> = <<0::1, -1::size(4_194_240)>>
        it("value that fits", () => {
          const bytes = new Uint8Array(524_281).fill(0xff);
          bytes[0] = 0x7f;

          const right = Bitstring.fromBytes(bytes, 1);

          assert.isTrue(matchValue(right, "unsigned") === right);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          const matched = Type.integerToBigInt(context.vars.__matched__.value);

          // isTrue keeps the huge integer out of the failure message.
          assert.isTrue(matched === (1n << 4_194_240n) - 1n);
        });

        // <<value::size(4_194_241)>> = <<-1::size(4_194_241)>>
        it("unsigned value past the limit", () => {
          const right = Bitstring.fromBytes(
            new Uint8Array(524_281).fill(0xff),
            1,
          );

          assert.isTrue(matchValue(right, "unsigned") === false);
        });

        // <<value::signed-size(4_194_241)>> = <<1::1, 0::size(4_194_240)>>
        it("signed value past the limit", () => {
          const bytes = new Uint8Array(524_281);
          bytes[0] = 0x80;

          const right = Bitstring.fromBytes(bytes, 1);

          assert.isTrue(matchValue(right, "signed") === false);
        });

        const matchBeforeRest = (value) => {
          const bytes = new Uint8Array(524_283).fill(0xff);
          bytes[524_281] = 1;
          bytes[524_282] = 2;

          const right = Bitstring.fromBytes(bytes);

          const left = Type.bitstringPattern([
            Type.bitstringSegment(value, {
              type: "integer",
              size: Type.integer(4_194_248),
            }),
            Type.bitstringSegment(Type.variablePattern("r"), {type: "binary"}),
          ]);

          return Interpreter.matchOperator(right, left, context);
        };

        // <<_h::size(4_194_248), r::binary>> = <<-1::size(4_194_248), 1, 2>>
        it("value past the limit, read variable with a leading underscore", () => {
          const result = matchBeforeRest(Type.variablePattern("_h"));

          assert.isTrue(result === false);
        });

        // <<_::size(4_194_248), r::binary>> = <<0::size(4_194_248), 1, 2>>
        it("value that fits, match placeholder", () => {
          const bytes = new Uint8Array(524_283);
          bytes[524_281] = 1;
          bytes[524_282] = 2;

          const right = Bitstring.fromBytes(bytes);

          const left = Type.bitstringPattern([
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "integer",
              size: Type.integer(4_194_248),
            }),
            Type.bitstringSegment(Type.variablePattern("r"), {type: "binary"}),
          ]);

          const result = Interpreter.matchOperator(right, left, context);

          assert.isTrue(result === right);

          assert.deepStrictEqual(
            Bitstring.toBytes(context.vars.__matched__.r),
            new Uint8Array([1, 2]),
          );
        });

        // <<_::size(4_194_248), r::binary>> = <<-1::size(4_194_248), 1, 2>>
        it("value past the limit, match placeholder", () => {
          const result = matchBeforeRest(Type.matchPlaceholder());

          assert.isTrue(result === false);
        });
      });

      // <<_value::float-size(64)>> = <<0x7FF0000000000000::64>>
      it("float segment with infinity bits at 64 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7ff0000000000000n), {
            type: "integer",
            size: Type.integer(64),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(64),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_value::float-size(32)>> = <<0x7F800000::32>>
      it("float segment with infinity bits at 32 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7f800000), {
            type: "integer",
            size: Type.integer(32),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_value::float-size(16)>> = <<0x7C00::16>>
      it("float segment with infinity bits at 16 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7c00), {
            type: "integer",
            size: Type.integer(16),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_value::float-size(16)>> = <<0xFC00::16>>
      it("float segment with negative infinity bits at 16 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0xfc00), {
            type: "integer",
            size: Type.integer(16),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_value::float-size(32)>> = <<0x7FC00000::32>>
      it("float segment with NaN bits at 32 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7fc00000), {
            type: "integer",
            size: Type.integer(32),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_value::float-size(16)>> = <<0x7E00::16>>
      it("float segment with NaN bits at 16 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7e00), {
            type: "integer",
            size: Type.integer(16),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_::float-size(32)>> = <<0x7F800000::32>>
      it("match placeholder float segment with infinity bits at 32 bits", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7f800000), {
            type: "integer",
            size: Type.integer(32),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<value::float-size(16)>> = <<0x7BFF::16>>
      it("16-bit float segment with the largest finite float", () => {
        const right = Type.bitstring([
          Type.bitstringSegment(Type.integer(0x7bff), {
            type: "integer",
            size: Type.integer(16),
          }),
        ]);

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(65504.0)},
        });
      });

      // <<value::float-size(0)>> = <<>>
      it("float segment of size 0", () => {
        const right = Type.bitstring("");

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(0),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(+0.0)},
        });

        assert.isFalse(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Object.is(Type.floatToNumber(context.vars.__matched__.value), -0),
        );
      });

      // <<+0.0::float-size(0)>> = <<>>
      it("literal +0.0 float segment of size 0", () => {
        const right = Type.bitstring("");

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.float(+0.0), {
            type: "float",
            size: Type.integer(0),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);
      });

      // <<1.5::float-size(0)>> = <<>>
      it("literal 1.5 float segment of size 0", () => {
        const right = Type.bitstring("");

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.float(1.5), {
            type: "float",
            size: Type.integer(0),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<_::float-size(0)>> = <<>>
      it("match placeholder float segment of size 0", () => {
        const right = Type.bitstring("");

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.matchPlaceholder(), {
            type: "float",
            size: Type.integer(0),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);
      });

      // <<value::float-size(0), rest::binary>> = "ab"
      it("float segment of size 0 followed by another segment", () => {
        const right = Type.bitstring("ab");

        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(0),
          }),
          Type.bitstringSegment(Type.variablePattern("rest"), {
            type: "binary",
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          context.vars.__matched__.value,
          Type.float(+0.0),
        );

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ab"),
        );
      });

      it("multiple literal integer segments", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {type: "integer"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {type: "integer"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
          Type.bitstringSegment(Type.integer(2), {type: "integer"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      it("multiple literal string segments", () => {
        const result = Interpreter.matchOperator(
          Type.bitstring([
            Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
            Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
          ]),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
            Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
          ]),
          context,
        );

        const expected = Type.bitstring([
          Type.bitstringSegment(Type.string("aaa"), {type: "binary"}),
          Type.bitstringSegment(Type.string("bbb"), {type: "binary"}),
        ]);

        assertBoxedStrictEqual(result, expected);
      });

      // <<x::integer>> = <<1>>
      it("left single-segment bitstring with variable pattern == right bitstring", () => {
        const myBitstring = Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {type: "integer"}),
        ]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"}),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
          },
        });
      });

      // <<x::integer, y::integer>> = <<1, 2>>
      it("left multiple-segment bitstring with variable patterns == right bitstring", () => {
        const result = Interpreter.matchOperator(
          multiSegmentBitstringValue,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"}),
            Type.bitstringSegment(Type.variablePattern("y"), {type: "integer"}),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, multiSegmentBitstringValue);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(2),
          },
        });
      });

      const repeatedVarPattern = Type.tuple([
        Type.variablePattern("x"),
        Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("x"), {type: "float"}),
        ]),
      ]);

      const buildRepeatedVarTerm = (first, second) =>
        Type.tuple([
          Type.float(first),
          Type.bitstring([
            Type.bitstringSegment(Type.float(second), {type: "float"}),
          ]),
        ]);

      // {x, <<x::float>>}, matched against {1.0, <<1.0::float>>} without raising
      it("variable repeated in a segment, same value", () => {
        const term = buildRepeatedVarTerm(1.0, 1.0);
        const result = Interpreter.matchOperator(
          term,
          repeatedVarPattern,
          context,
        );

        assertBoxedStrictEqual(result, term);
      });

      // {x, <<x::float>>}, matched against {1.0, <<2.0::float>>} without raising
      it("variable repeated in a segment, different value", () => {
        const result = Interpreter.matchOperator(
          buildRepeatedVarTerm(1.0, 2.0),
          repeatedVarPattern,
          context,
        );

        assert.isFalse(result);
      });

      // {x, <<x::float>>}, matched against {0.0, <<-0.0::float>>} without raising
      it("variable repeated in a segment, float zeros of different signs", () => {
        const result = Interpreter.matchOperator(
          buildRepeatedVarTerm(0.0, -0.0),
          repeatedVarPattern,
          context,
        );

        assert.isFalse(result);
      });

      describe("literal integer segment", () => {
        const matchLiteral = (right, value, opts) =>
          Interpreter.matchOperator(
            right,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(value), {
                type: "integer",
                ...opts,
              }),
            ]),
            context,
          );

        // <<5::2>> = <<1::2>>
        it("value that doesn't fit the segment", () => {
          const result = matchLiteral(Type.bitstring([0, 1]), 5, {
            size: Type.integer(2),
          });

          assert.isFalse(result);
        });

        // <<-1::8>> = <<255>>
        it("negative value in an unsigned segment", () => {
          const result = matchLiteral(Bitstring.fromBytes([255]), -1, {});

          assert.isFalse(result);
        });

        // <<-1::signed-8>> = <<255>>
        it("negative value in a signed segment", () => {
          const right = Bitstring.fromBytes([255]);
          const result = matchLiteral(right, -1, {signedness: "signed"});

          assertBoxedStrictEqual(result, right);
        });

        // <<255::signed-8>> = <<255>>
        it("value past the largest one of a signed segment", () => {
          const result = matchLiteral(Bitstring.fromBytes([255]), 255, {
            signedness: "signed",
          });

          assert.isFalse(result);
        });

        // <<1::little-16>> = <<1, 0>>
        it("little-endian segment", () => {
          const right = Bitstring.fromBytes([1, 0]);

          const result = matchLiteral(right, 1, {
            size: Type.integer(16),
            endianness: "little",
          });

          assertBoxedStrictEqual(result, right);
        });

        // <<0::size(4_194_241)>> = <<-1::size(4_194_241)>>
        it("chunk whose integer is too big for the BEAM", () => {
          const right = Bitstring.fromBytes(
            new Uint8Array(524_281).fill(0xff),
            1,
          );

          const result = matchLiteral(right, 0, {
            size: Type.integer(4_194_241),
          });

          assert.isTrue(result === false);
        });
      });

      describe("pinned value the BEAM can't build into the segment", () => {
        const matchPinned = (right, segmentValue, opts) =>
          Interpreter.matchOperator(
            right,
            Type.bitstringPattern([Type.bitstringSegment(segmentValue, opts)]),
            context,
          );

        // x = 1.5; <<^x::integer>>, matched against <<1>> without raising
        it("float value in an integer segment", () => {
          const result = matchPinned(
            Bitstring.fromBytes([1]),
            Type.float(1.5),
            {
              type: "integer",
            },
          );

          assert.isFalse(result);
        });

        // x = "abc"; <<^x::float>>, matched against <<0::64>> without raising
        it("binary value in a float segment", () => {
          const result = matchPinned(
            Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0]),
            Type.bitstring("abc"),
            {type: "float"},
          );

          assert.isFalse(result);
        });

        // x = :a; <<^x::utf8>>, matched against "a" without raising
        it("atom value in a utf8 segment", () => {
          const result = matchPinned(Type.bitstring("a"), Type.atom("a"), {
            type: "utf8",
          });

          assert.isFalse(result);
        });

        // x = 2 ** 1100; <<^x::float>>, matched against <<0::64>> without raising
        it("integer too big for a double in a float segment", () => {
          const result = matchPinned(
            Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0]),
            Type.integer(2n ** 1100n),
            {type: "float"},
          );

          assert.isFalse(result);
        });

        // n = -1; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
        it("negative size", () => {
          const result = matchPinned(
            Bitstring.fromBytes([1]),
            Type.integer(1),
            {
              type: "integer",
              size: Type.integer(-1),
            },
          );

          assert.isFalse(result);
        });

        // n = 2 ** 60; <<^x::integer-size(^n)>> with x = 1, matched against <<1>> without raising
        it("size too large to build", () => {
          const result = matchPinned(
            Bitstring.fromBytes([1]),
            Type.integer(1),
            {
              type: "integer",
              size: Type.integer(2n ** 60n),
            },
          );

          assert.isFalse(result);
        });
      });

      // <<3, y::integer>> = <<1, 2>>
      it("first segment in left multi-segment bitstring doesn't match", () => {
        const result = Interpreter.matchOperator(
          multiSegmentBitstringValue,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(3), {type: "integer"}),
            Type.bitstringSegment(Type.variablePattern("y"), {
              type: "integer",
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<1, 2::size(7)>> = <<1, 2>>
      it("last segment in left multi-segment bitstring doesn't match, because there are too few bits", () => {
        const result = Interpreter.matchOperator(
          multiSegmentBitstringValue,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {
              type: "integer",
              size: Type.integer(7),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // <<1, 2::size(9)>> = <<1, 2>>
      it("last segment in left multi-segment bitstring doesn't match, because there are too many bits", () => {
        const result = Interpreter.matchOperator(
          multiSegmentBitstringValue,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {
              type: "integer",
              size: Type.integer(9),
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      // No Elixir code builds this segment (a pinned binary gets size(byte_size(x))), so it's built by hand
      it("binary segment without size before the last segment, value that isn't valid UTF-8, text already read", () => {
        const segmentValue = Bitstring.fromBytes([255, 254]);
        Bitstring.maybeSetTextFromBytes(segmentValue);
        assert.isFalse(Bitstring.toText(segmentValue));

        const myBitstring = Bitstring.fromBytes([255, 254, 1]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(segmentValue, {type: "binary"}),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Bitstring.fromBytes([1]),
        );
      });

      // <<"ab"::binary-size(2), rest::binary>> = "abc"
      // s = -1
      // <<x::size(^s), rest::bits>> = <<1, 2>>
      it("segment with a negative size doesn't match", () => {
        const myBitstring = Bitstring.fromBytes([1, 2]);

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("x"), {
              type: "integer",
              size: Type.integer(-1),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "bitstring",
            }),
          ]),
          context,
        );

        assert.isFalse(result);
      });

      it("sized binary segment takes its size in bytes", () => {
        const myBitstring = Type.bitstring("abc");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.bitstring("ab"), {
              type: "binary",
              size: Type.integer(2),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("c"),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });

      describe("last segment matching", () => {
        // <<prefix::size(8), rest::binary>> = "hello"
        it("last binary segment without size consumes all remaining bits", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("ello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(8), rest::bitstring>> = "hello"
        it("last bitstring segment without size consumes all remaining bits", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("ello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(12), rest::bitstring>> = <<1, 2, 3>>
        it("last bitstring segment without size consumes remaining bits even when not byte-aligned", () => {
          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {type: "integer"}),
            Type.bitstringSegment(Type.integer(3), {type: "integer"}),
          ]);

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(12),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring([
              Type.bitstringSegment(Type.integer(32), {type: "integer"}),
              Type.bitstringSegment(Type.integer(3), {
                type: "integer",
                size: Type.integer(4),
              }),
            ]),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(16),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(8), rest::binary>> = "h"
        it("last binary segment without size handles empty remaining bits", () => {
          const myBitstring = Type.bitstring("h");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring(""),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(8), rest::bitstring>> = "h"
        it("last bitstring segment without size handles empty remaining bits", () => {
          const myBitstring = Type.bitstring("h");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring(""),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<rest::binary>> = "hello"
        it("single last binary segment without size consumes entire bitstring", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("hello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<rest::bitstring>> = "hello"
        it("single last bitstring segment without size consumes entire bitstring", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("hello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<rest::bitstring>> = <<1::1, 0::1, 1::1>>
        it("single last bitstring segment without size consumes entire non-byte-aligned bitstring", () => {
          const myBitstring = Type.bitstring([1, 0, 1]);

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(context.vars.__matched__.rest, myBitstring);

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<rest::binary>> = ""
        it("single last binary segment without size consumes empty bitstring", () => {
          const myBitstring = Type.bitstring("");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring(""),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<rest::bitstring>> = ""
        it("single last bitstring segment without size consumes empty bitstring", () => {
          const myBitstring = Type.bitstring("");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring(""),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              rest: context.vars.__matched__.rest,
            },
          });
        });

        describe("rest that isn't a whole number of units", () => {
          const matchRest = (right, opts) =>
            Interpreter.matchOperator(
              right,
              Type.bitstringPattern([
                Type.bitstringSegment(Type.matchPlaceholder(), {
                  type: "integer",
                }),
                Type.bitstringSegment(Type.variablePattern("rest"), opts),
              ]),
              context,
            );

          // <<1, 2, 1::1>>
          const offByte = Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {type: "integer"}),
            Type.bitstringSegment(Type.integer(2), {type: "integer"}),
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
          ]);

          // <<_, rest::binary>> = <<1, 2, 1::1>>
          it("binary", () => {
            assert.isFalse(matchRest(offByte, {type: "binary"}));
          });

          // <<_, rest::binary-unit(16)>> = <<1, 2>>
          it("binary with a unit of 16", () => {
            const result = matchRest(Bitstring.fromBytes([1, 2]), {
              type: "binary",
              unit: 16n,
            });

            assert.isFalse(result);
          });

          // <<_, rest::binary-unit(16)>> = <<1, 2, 3>>
          it("binary with a unit of 16, whole number of units", () => {
            const right = Bitstring.fromBytes([1, 2, 3]);
            const result = matchRest(right, {type: "binary", unit: 16n});

            assertBoxedStrictEqual(result, right);

            assertBoxedStrictEqual(
              context.vars.__matched__.rest,
              Bitstring.fromBytes([2, 3]),
            );
          });

          // <<_, rest::bitstring>> = <<1, 2, 1::1>>
          it("bitstring", () => {
            const result = matchRest(offByte, {type: "bitstring"});

            assertBoxedStrictEqual(result, offByte);
            assert.equal(
              Bitstring.calculateBitCount(context.vars.__matched__.rest),
              9,
            );
          });
        });

        // This won't compile
        // <<first::binary, second::size(8)>> = "hello"
        // it("non-last binary segment without size fails normally")

        // This won't compile
        // <<first::bitstring, second::size(8)>> = "hello"
        // it("non-last bitstring segment without size fails normally")

        // <<prefix::size(8), rest::binary-size(4)>> = "hello"
        it("last binary segment with explicit size uses normal size calculation", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
                size: Type.integer(4),
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("ello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(8), rest::bitstring-size(4 * 8)>> = "hello"
        it("last bitstring segment with explicit size uses normal size calculation", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
                size: Type.integer(4 * 8),
              }),
            ]),
            context,
          );

          assertBoxedStrictEqual(result, myBitstring);

          assertBoxedStrictEqual(
            context.vars.__matched__.rest,
            Type.bitstring("ello"),
          );

          assert.deepStrictEqual(context.vars, {
            a: Type.integer(9),
            __matched__: {
              prefix: Type.integer(104),
              rest: context.vars.__matched__.rest,
            },
          });
        });

        // <<prefix::size(8), rest::binary-size(40)>> = "hello"
        it("last binary segment with size larger than remaining bits fails", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
                size: Type.integer(40),
              }),
            ]),
            context,
          );

          assert.isFalse(result);
        });

        // <<prefix::size(8), rest::bitstring-size(40)>> = "hello"
        it("last bitstring segment with size larger than remaining bits fails", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "bitstring",
                size: Type.integer(40),
              }),
            ]),
            context,
          );

          assert.isFalse(result);
        });

        // <<prefix::size(8), rest::integer>> = "hello"
        it("last integer segment without size uses normal size calculation and fails due to leftover bits", () => {
          const myBitstring = Type.bitstring("hello");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("prefix"), {
                type: "integer",
                size: Type.integer(8),
              }),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "integer",
              }),
            ]),
            context,
          );

          assert.isFalse(result);
        });
      });

      // Matches <<value::modifiers, rest::binary>> with the given bytes and returns the bound variables,
      // or false when they don't match.
      const matchCodePoint = (bytes, value, modifiers) => {
        const context = contextFixture();

        const result = Interpreter.matchOperator(
          Bitstring.fromBytes(bytes),
          Type.bitstringPattern([
            Type.bitstringSegment(value, modifiers),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        if (result === false) {
          return false;
        }

        Interpreter.updateVarsToMatchedValues(context);

        return context.vars;
      };

      const assertNoCodePointMatch = (bytes, value, modifiers) => {
        assert.isFalse(matchCodePoint(bytes, value, modifiers));
      };

      // IMPORTANT!
      // Each test here has a related Elixir consistency test in
      // test/elixir/hologram/ex_js_consistency/match_operator_test.exs ("utf8 type modifier" section).
      describe("utf8 type modifier", () => {
        const matchUtf8 = (value) =>
          Interpreter.matchOperator(
            value,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            contextFixture(),
          );

        // <<x::utf8, rest::binary>> = "abc"
        it("one-byte code point", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("abc"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(97));
          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("bc"));
        });

        // <<x::utf8, rest::binary>> = "élo"
        it("two-byte code point", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("élo"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(233));
          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("lo"));
        });

        // <<x::utf8, rest::binary>> = "日本"
        it("three-byte code point", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("日本"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(26085));
          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("本"));
        });

        // <<x::utf8, rest::binary>> = "😀a"
        it("four-byte code point", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("😀a"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(128512));
          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("a"));
        });

        // <<x::utf8, y::utf8, rest::binary>> = "héllo"
        it("multiple utf8 segments", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("héllo"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("y"), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(104));
          assert.deepStrictEqual(context.vars.y, Type.integer(233));
          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("llo"));
        });

        // <<?a::utf8, rest::binary>> = "abc"
        it("literal code point that matches", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring("abc"),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(97), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assertBoxedStrictEqual(context.vars.rest, Type.bitstring("bc"));
        });

        // <<x::utf8, _rest::bitstring>> = <<1::1, "a">>
        it("a sequence needs no byte alignment", () => {
          const context = contextFixture();

          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(1), {
              type: "integer",
              size: Type.integer(1),
            }),
            Type.bitstringSegment(Type.bitstring("a"), {type: "binary"}),
          ]);

          Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(1), {
                type: "integer",
                size: Type.integer(1),
              }),
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
              Type.bitstringSegment(Type.matchPlaceholder(), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(97));
        });

        // <<?a::utf8, x::utf8>> = <<"a", 0xEF, 0xBB, 0xBF>>
        it("byte order mark after a byte", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Bitstring.fromBytes([0x61, 0xef, 0xbb, 0xbf]),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(97), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf8"}),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(65279));
        });

        // <<?z::utf8, rest::binary>> = "abc"
        it("literal code point that doesn't match", () => {
          const myBitstring = Type.bitstring("abc");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(122), {type: "utf8"}),
              Type.bitstringSegment(Type.variablePattern("rest"), {
                type: "binary",
              }),
            ]),
            contextFixture(),
          );

          assert.isFalse(result);
        });

        // <<x::utf8, rest::binary>> = <<0xFF, 0xFE>>
        it("invalid utf8 bytes", () => {
          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(0xff), {type: "integer"}),
            Type.bitstringSegment(Type.integer(0xfe), {type: "integer"}),
          ]);

          assert.isFalse(matchUtf8(myBitstring));
        });

        // <<x::utf8, rest::binary>> = ""
        it("empty bitstring", () => {
          const myBitstring = Type.bitstring("");

          assert.isFalse(matchUtf8(myBitstring));
        });

        // <<x::utf8, rest::binary>> = <<0xC3>>
        it("truncated sequence", () => {
          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(0xc3), {type: "integer"}),
          ]);

          assert.isFalse(matchUtf8(myBitstring));
        });

        // <<x::utf8, rest::binary>> = <<0xED, 0xA0, 0x80>>
        it("surrogate is invalid", () => {
          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(0xed), {type: "integer"}),
            Type.bitstringSegment(Type.integer(0xa0), {type: "integer"}),
            Type.bitstringSegment(Type.integer(0x80), {type: "integer"}),
          ]);

          assert.isFalse(matchUtf8(myBitstring));
        });

        // <<x::utf8, rest::binary>> = <<0xC0, 0xAF>>
        it("overlong encoding is invalid", () => {
          const myBitstring = Type.bitstring([
            Type.bitstringSegment(Type.integer(0xc0), {type: "integer"}),
            Type.bitstringSegment(Type.integer(0xaf), {type: "integer"}),
          ]);

          assert.isFalse(matchUtf8(myBitstring));
        });

        // <<x::utf8>> = "ab"
        it("leftover bits after the sequence", () => {
          const myBitstring = Type.bitstring("ab");

          const result = Interpreter.matchOperator(
            myBitstring,
            Type.bitstringPattern([
              Type.bitstringSegment(Type.variablePattern("x"), {
                type: "utf8",
              }),
            ]),
            contextFixture(),
          );

          assert.isFalse(result);
        });
      });

      describe("utf16 type modifier", () => {
        // <<x::utf16, rest::binary>> = <<0, 97, 1>>
        it("variable", () => {
          const vars = matchCodePoint(
            [0x00, 0x61, 0x01],
            Type.variablePattern("x"),
            {type: "utf16"},
          );

          assert.deepStrictEqual(vars.x, Type.integer(97));
          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<?a::utf16, rest::binary>> = <<0, 97, 1>>
        it("literal code point that matches", () => {
          const vars = matchCodePoint([0x00, 0x61, 0x01], Type.integer(97), {
            type: "utf16",
          });

          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<?z::utf16, rest::binary>> = <<0, 97, 1>>
        it("literal code point that doesn't match", () => {
          assertNoCodePointMatch([0x00, 0x61, 0x01], Type.integer(122), {
            type: "utf16",
          });
        });

        // <<x::utf16-little, rest::binary>> = <<97, 0, 1>>
        it("little-endian", () => {
          const vars = matchCodePoint(
            [0x61, 0x00, 0x01],
            Type.variablePattern("x"),
            {type: "utf16", endianness: "little"},
          );

          assert.deepStrictEqual(vars.x, Type.integer(97));
          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<x::utf16, rest::binary>> = <<0xD8, 0x3D, 0xDE, 0x00, 1>>
        it("surrogate pair", () => {
          const vars = matchCodePoint(
            [0xd8, 0x3d, 0xde, 0x00, 0x01],
            Type.variablePattern("x"),
            {type: "utf16"},
          );

          assert.deepStrictEqual(vars.x, Type.integer(0x1f600));
          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<x::utf16, rest::binary>> = <<0xD8, 0x3D, 0, 97>>
        it("lone surrogate", () => {
          assertNoCodePointMatch(
            [0xd8, 0x3d, 0x00, 0x61],
            Type.variablePattern("x"),
            {type: "utf16"},
          );
        });

        // <<x::utf16, rest::binary>> = <<0>>
        it("too few bits", () => {
          assertNoCodePointMatch([0x00], Type.variablePattern("x"), {
            type: "utf16",
          });
        });

        // <<1::1, x::utf16, _::bitstring>> = <<1::1, 0, 97>>
        it("a code point needs no byte alignment", () => {
          const context = contextFixture();

          Interpreter.matchOperator(
            Type.bitstring([
              Type.bitstringSegment(Type.integer(1), {
                type: "integer",
                size: Type.integer(1),
              }),
              Type.bitstringSegment(Type.integer(0), {type: "integer"}),
              Type.bitstringSegment(Type.integer(97), {type: "integer"}),
            ]),
            Type.bitstringPattern([
              Type.bitstringSegment(Type.integer(1), {
                type: "integer",
                size: Type.integer(1),
              }),
              Type.bitstringSegment(Type.variablePattern("x"), {type: "utf16"}),
              Type.bitstringSegment(Type.matchPlaceholder(), {
                type: "bitstring",
              }),
            ]),
            context,
          );

          Interpreter.updateVarsToMatchedValues(context);

          assert.deepStrictEqual(context.vars.x, Type.integer(97));
        });

        // <<_::utf16, rest::binary>> = <<0, 97, 1>>
        it("placeholder", () => {
          const vars = matchCodePoint(
            [0x00, 0x61, 0x01],
            Type.matchPlaceholder(),
            {type: "utf16"},
          );

          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });
      });

      describe("utf32 type modifier", () => {
        // <<x::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
        it("variable", () => {
          const vars = matchCodePoint(
            [0x00, 0x00, 0x00, 0x61, 0x01],
            Type.variablePattern("x"),
            {type: "utf32"},
          );

          assert.deepStrictEqual(vars.x, Type.integer(97));
          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<?a::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
        it("literal code point that matches", () => {
          const vars = matchCodePoint(
            [0x00, 0x00, 0x00, 0x61, 0x01],
            Type.integer(97),
            {type: "utf32"},
          );

          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<?z::utf32, rest::binary>> = <<0, 0, 0, 97, 1>>
        it("literal code point that doesn't match", () => {
          assertNoCodePointMatch(
            [0x00, 0x00, 0x00, 0x61, 0x01],
            Type.integer(122),
            {type: "utf32"},
          );
        });

        // <<x::utf32-little, rest::binary>> = <<97, 0, 0, 0, 1>>
        it("little-endian", () => {
          const vars = matchCodePoint(
            [0x61, 0x00, 0x00, 0x00, 0x01],
            Type.variablePattern("x"),
            {type: "utf32", endianness: "little"},
          );

          assert.deepStrictEqual(vars.x, Type.integer(97));
          assertBoxedStrictEqual(vars.rest, Bitstring.fromBytes([0x01]));
        });

        // <<x::utf32, rest::binary>> = <<0, 0x11, 0, 0>>
        it("code point past 0x10FFFF", () => {
          assertNoCodePointMatch(
            [0x00, 0x11, 0x00, 0x00],
            Type.variablePattern("x"),
            {type: "utf32"},
          );
        });

        // <<x::utf32, rest::binary>> = <<0, 0, 97>>
        it("too few bits", () => {
          assertNoCodePointMatch(
            [0x00, 0x00, 0x61],
            Type.variablePattern("x"),
            {type: "utf32"},
          );
        });
      });
    });

    describe("bitstring pattern, computed segment size", () => {
      const matchComputedSize = (bytes, valueName, modifiers, context) =>
        Interpreter.matchOperator(
          Bitstring.fromBytes(bytes),
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("n"), {type: "integer"}),
            Type.bitstringSegment(Type.variablePattern(valueName), modifiers),
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "bitstring",
            }),
          ]),
          context,
        );

      const readN = (context) => context.vars.n;

      // <<n, x::binary-size(n), _::bitstring>> = <<2, 3, 4, 5>>
      it("variable of the same pattern, binary segment", () => {
        const modifiers = {type: "binary", size: readN};
        matchComputedSize([2, 3, 4, 5], "x", modifiers, context);

        assertBoxedStrictEqual(
          context.vars.__matched__.x,
          Bitstring.fromBytes([3, 4]),
        );
      });

      // <<n, x::size(n)-unit(8), _::bitstring>> = <<2, 1, 2, 5>>
      it("variable of the same pattern, integer segment with a unit", () => {
        const modifiers = {type: "integer", size: readN, unit: 8n};
        matchComputedSize([2, 1, 2, 5], "x", modifiers, context);

        assert.deepStrictEqual(context.vars.__matched__.x, Type.integer(258));
      });

      // <<n, x::float-size(n), _::bitstring>> = <<32, 1.0::float-32>>
      it("variable of the same pattern, float segment", () => {
        const modifiers = {type: "float", size: readN};
        matchComputedSize([32, 0x3f, 0x80, 0, 0], "x", modifiers, context);

        assert.deepStrictEqual(context.vars.__matched__.x, Type.float(1.0));
      });

      // <<n, x::binary-size(n + 1), _::bitstring>> = <<1, 3, 4, 5>>
      it("expression", () => {
        const size = (context) =>
          Erlang["+/2"](context.vars.n, Type.integer(1));

        matchComputedSize([1, 3, 4, 5], "x", {type: "binary", size}, context);

        assertBoxedStrictEqual(
          context.vars.__matched__.x,
          Bitstring.fromBytes([3, 4]),
        );
      });

      it("fails the match when the size can't be used", () => {
        const sizes = {
          raises: (context) => Erlang["div/2"](context.vars.n, Type.integer(0)),
          negative: (_context) => Type.integer(-1),
          "not an integer": (_context) => Type.float(1.0),
          "past the end": (_context) => Type.integer(4),
        };

        for (const [name, size] of Object.entries(sizes)) {
          assert.isFalse(
            matchComputedSize(
              [1, 3, 4, 5],
              "x",
              {type: "binary", size},
              contextFixture(),
            ),
            name,
          );
        }
      });

      // JavaScript only, there's no related Elixir test.
      it("doesn't change the pattern", () => {
        // <<n, x::binary-size(n)>>
        const pattern = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("n"), {type: "integer"}),
          Type.bitstringSegment(Type.variablePattern("x"), {
            type: "binary",
            size: readN,
          }),
        ]);

        for (const bytes of [
          [1, 3],
          [2, 3, 4],
        ]) {
          const right = Bitstring.fromBytes(bytes);

          assertBoxedStrictEqual(
            Interpreter.matchOperator(right, pattern, contextFixture()),
            right,
          );
        }

        assert.equal(pattern.segments[1].size, readN);
      });
    });

    describe("bitstring segment decoding, signed modifier", () => {
      // <<value::signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      // The test would be the same as "integer type modifier", because the compiler always specifies the segment's type.
      // it("no type modifier")

      // <<value::binary-signed>> won't compile
      // it("binary type modifier")

      // <<value::bitstring-signed>> won't compile
      // it("bitstring type modifier")

      // <<value::float-size(64)-signed>> = <<123.45::size(64)>>
      it("float type modifier, 64-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(64),
            signedness: "signed",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(64),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.45)},
        });
      });

      // <<value::float-size(32)-signed>> = <<123.45::size(32)>>
      it("float type modifier, 32-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(32),
            signedness: "signed",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.44999694824219)},
        });
      });

      // <<value::float-size(16)-signed>> = <<123.45::size(16)>>
      it("float type modifier, 16-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
            signedness: "signed",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.4375)},
        });
      });

      // <<_value::float-size(size)-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      it("float type modifier, unsupported size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(8),
            signedness: "signed",
          }),
        ]);

        // 170 == 0b10101010
        const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<value::integer-signed>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      it("integer type modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "integer",
            signedness: "signed",
          }),
        ]);

        // 170 == 0b10101010
        const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.integer(-86)},
        });
      });

      // <value::utf8-signed>> won't compile
      // it("utf8 type modifier")

      // <value::utf16-signed>> won't compile
      // it("utf16 type modifier")

      // <value::utf32-signed>> won't compile
      // it("utf32 type modifier")
    });

    describe("bitstring segment decoding, unsigned modifier", () => {
      // <<value::unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      // The test would be the same as "integer type modifier", because the compiler always specifies the segment's type.
      // it("no type modifier")

      // <<value::binary-unsigned>> won't compile
      // it("binary type modifier")

      // <<value::bitstring-unsigned>> won't compile
      // it("bitstring type modifier")

      // <<value::float-size(64)-unsigned>> = <<123.45::size(64)>>
      it("float type modifier, 64-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(64),
            signedness: "unsigned",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(64),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.45)},
        });
      });

      // <<value::float-size(32)-unsigned>> = <<123.45::size(32)>>
      it("float type modifier, 32-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(32),
            signedness: "unsigned",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(32),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.44999694824219)},
        });
      });

      // <<value::float-size(16)-unsigned>> = <<123.45::size(16)>>
      it("float type modifier, 16-bit size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(16),
            signedness: "unsigned",
          }),
        ]);

        const right = Type.bitstring([
          Type.bitstringSegment(Type.float(123.45), {
            type: "float",
            size: Type.integer(16),
          }),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.float(123.4375)},
        });
      });

      // <<_value::float-size(size)-unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      it("float type modifier, unsupported size modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "float",
            size: Type.integer(8),
            signedness: "unsigned",
          }),
        ]);

        // 170 == 0b10101010
        const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // <<value::integer-unsigned>> = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      it("integer type modifier", () => {
        const left = Type.bitstringPattern([
          Type.bitstringSegment(Type.variablePattern("value"), {
            type: "integer",
            signedness: "unsigned",
          }),
        ]);

        // 170 == 0b10101010
        const right = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0]);

        const result = Interpreter.matchOperator(right, left, context);

        assertBoxedStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {value: Type.integer(170)},
        });
      });

      // <value::utf8-unsigned>> won't compile
      // it("utf8 type modifier")

      // <value::utf16-unsigned>> won't compile
      // it("utf16 type modifier")

      // <value::utf32-unsigned>> won't compile
      // it("utf32 type modifier")
    });

    // TODO: finish overhaul, remember about Elixir consistency tests
    // describe("cons pattern", () => {
    //   describe("[h | t]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.variablePattern("t"),
    //       );
    //     });
    //     it("[h | t] = 1", () => {
    //       const right = Type.integer(1);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | t] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | t] = [1]", () => {
    //       const right = Type.list([Type.integer(1)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //         t: Type.list(),
    //       });
    //     });
    //     it("[h | t] = [1, 2]", () => {
    //       const right = Type.list([Type.integer(1), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //         t: Type.list([Type.integer(2)]),
    //       });
    //     });
    //     it("[h | t] = [1 | 2]", () => {
    //       const right = Type.improperList([Type.integer(1), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //         t: Type.integer(2),
    //       });
    //     });
    //     it("[h | t] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //         t: Type.list([Type.integer(2), Type.integer(3)]),
    //       });
    //     });
    //     it("[h | t] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //         t: Type.improperList([Type.integer(2), Type.integer(3)]),
    //       });
    //     });
    //   });
    //   describe("[1 | t]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(Type.integer(1), Type.variablePattern("t"));
    //     });
    //     it("[1 | t] = 1", () => {
    //       const right = Type.integer(1);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = [1]", () => {
    //       const right = Type.list([Type.integer(1)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         t: Type.list(),
    //       });
    //     });
    //     it("[1 | t] = [5]", () => {
    //       const right = Type.list([Type.integer(5)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = [1, 2]", () => {
    //       const right = Type.list([Type.integer(1), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         t: Type.list([Type.integer(2)]),
    //       });
    //     });
    //     it("[1 | t] = [5, 2]", () => {
    //       const right = Type.list([Type.integer(5), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = [1 | 2]", () => {
    //       const right = Type.improperList([Type.integer(1), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         t: Type.integer(2),
    //       });
    //     });
    //     it("[1 | t] = [5 | 2]", () => {
    //       const right = Type.improperList([Type.integer(5), Type.integer(2)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         t: Type.list([Type.integer(2), Type.integer(3)]),
    //       });
    //     });
    //     it("[1 | t] = [5, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(5),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | t] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         t: Type.improperList([Type.integer(2), Type.integer(3)]),
    //       });
    //     });
    //     it("[1 | t] = [5, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(5),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | 3]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(Type.variablePattern("h"), Type.integer(3));
    //     });
    //     it("[h | 3] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | 3] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | 3] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | 3] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | 3] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(2),
    //       });
    //     });
    //     it("[h | 3] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | 3] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | []]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(Type.variablePattern("h"), Type.list());
    //     });
    //     it("[h | []] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | []] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | []] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(3),
    //       });
    //     });
    //     it("[h | []] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | []] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | []] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | []] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | [3]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.list([Type.integer(3)]),
    //       );
    //     });
    //     it("[h | [3]] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [3]] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [3]] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [3]] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(2),
    //       });
    //     });
    //     it("[h | [3]] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [3]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [3]] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | [2, 3]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.list([Type.integer(2), Type.integer(3)]),
    //       );
    //     });
    //     it("[h | [2, 3]] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2, 3]] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2, 3]] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2, 3]] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2, 3]] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2, 3]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //       });
    //     });
    //     it("[h | [2, 3]] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | [2 | 3]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.consPattern(Type.integer(2), Type.integer(3)),
    //       );
    //     });
    //     it("[h | [2 | 3]] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [2 | 3]] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {
    //         a: Type.integer(9),
    //         h: Type.integer(1),
    //       });
    //     });
    //   });
    //   describe("[h | [1, 2, 3]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
    //       );
    //     });
    //     it("[h | [1, 2, 3]] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2, 3]] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[h | [1, 2 | 3]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.variablePattern("h"),
    //         Type.consPattern(
    //           Type.integer(1),
    //           Type.consPattern(Type.integer(2), Type.integer(3)),
    //         ),
    //       );
    //     });
    //     it("[h | [1, 2 | 3]] = 3", () => {
    //       const right = Type.integer(3);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = []", () => {
    //       const right = Type.list();
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = [3]", () => {
    //       const right = Type.list([Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = [2, 3]", () => {
    //       const right = Type.list([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = [2 | 3]", () => {
    //       const right = Type.improperList([Type.integer(2), Type.integer(3)]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[h | [1, 2 | 3]] = [1, 2 | 3]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[1 | [2 | [3 | []]]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.integer(1),
    //         Type.consPattern(
    //           Type.integer(2),
    //           Type.consPattern(Type.integer(3), Type.list()),
    //         ),
    //       );
    //     });
    //     it("[1 | [2 | [3 | []]]] = [1, 2, 3, 4]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | [2 | [3 | []]]] = [1, 2, 3 | 4]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | [2 | [3 | []]]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //     });
    //   });
    //   describe("[1 | [2 | [3 | 4]]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.integer(1),
    //         Type.consPattern(
    //           Type.integer(2),
    //           Type.consPattern(Type.integer(3), Type.integer(4)),
    //         ),
    //       );
    //     });
    //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3, 4]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3 | 4]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //     });
    //     it("[1 | [2 | [3 | 4]]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    //   describe("[1 | [2 | [3 | [4]]]]", () => {
    //     let left;
    //     beforeEach(() => {
    //       left = Type.consPattern(
    //         Type.integer(1),
    //         Type.consPattern(
    //           Type.integer(2),
    //           Type.consPattern(Type.integer(3), Type.list([Type.integer(4)])),
    //         ),
    //       );
    //     });
    //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3, 4]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.deepStrictEqual(result, right);
    //       assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //     });
    //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3 | 4]", () => {
    //       const right = Type.improperList([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //         Type.integer(4),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //     it("[1 | [2 | [3 | [4]]]] = [1, 2, 3]", () => {
    //       const right = Type.list([
    //         Type.integer(1),
    //         Type.integer(2),
    //         Type.integer(3),
    //       ]);
    //       const result = Interpreter.matchOperator(right, left, vars);
    //       assert.isFalse(result);
    //     });
    //   });
    // });

    describe("float and integer literals", () => {
      // 1 = 1.0
      it("left integer != right float with the same value", () => {
        const myFloat = Type.float(1.0);

        const result = Interpreter.matchOperator(
          myFloat,
          Type.integer(1),
          context,
        );

        assert.isFalse(result);
      });

      // 1.0 = 1
      it("left float != right integer with the same value", () => {
        const myInteger = Type.integer(1);

        const result = Interpreter.matchOperator(
          myInteger,
          Type.float(1.0),
          context,
        );

        assert.isFalse(result);
      });
    });

    describe("float zero", () => {
      // -0.0 = -0.0
      it("left negative zero float == right negative zero float", () => {
        const result = Interpreter.matchOperator(
          Type.float(-0.0),
          Type.float(-0.0),
          context,
        );

        assertBoxedStrictEqual(result, Type.float(-0.0));
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      // -0.0 = 0.0
      it("left negative zero float != right positive zero float", () => {
        const myFloat = Type.float(0.0);

        const result = Interpreter.matchOperator(
          myFloat,
          Type.float(-0.0),
          context,
        );

        assert.isFalse(result);
      });

      // +0.0 = -0.0
      it("left positive zero float != right negative zero float", () => {
        const myFloat = Type.float(-0.0);

        const result = Interpreter.matchOperator(
          myFloat,
          Type.float(0.0),
          context,
        );

        assert.isFalse(result);
      });
    });

    // TODO: finish overhaul, remember about Elixir consistency tests
    // describe("float type", () => {
    //   it("left float == right float", () => {
    //     // 2.0 = 2.0
    //     const result = Interpreter.matchOperator(
    //       Type.float(2.0),
    //       Type.float(2.0),
    //       vars,
    //     );
    //     assert.deepStrictEqual(result, Type.float(2.0));
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("left float != right float", () => {
    //     const myFloat = Type.float(3.0);
    //     // 2.0 = 3.0
    //     const result = Interpreter.matchOperator(myFloat, Type.float(2.0), vars);
    //     assert.isFalse(result);
    //   });
    //   it("left float != right non-float", () => {
    //     const myAtom = Type.atom("abc");
    //     // 2.0 = :abc
    //     const result = Interpreter.matchOperator(myAtom, Type.float(2.0), vars);
    //     assert.isFalse(result);
    //   });
    // });

    // TODO: finish overhaul, remember about Elixir consistency tests
    // describe("integer type", () => {
    //   it("left integer == right integer", () => {
    //     // 2 = 2
    //     const result = Interpreter.matchOperator(
    //       Type.integer(2),
    //       Type.integer(2),
    //       vars,
    //     );
    //     assert.deepStrictEqual(result, Type.integer(2));
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("left integer != right integer", () => {
    //     const myInteger = Type.integer(3);
    //     // 2 = 3
    //     const result = Interpreter.matchOperator(myInteger, Type.integer(2), vars);
    //     assert.isFalse(result);
    //   });
    //   it("left integer != right non-integer", () => {
    //     const myAtom = Type.atom("abc");
    //     // 2 = :abc
    //     const result = Interpreter.matchOperator(myAtom, Type.integer(2), vars);
    //     assert.isFalse(result);
    //   });
    // });

    // TODO: finish overhaul, remember about Elixir consistency tests
    // describe("list type", () => {
    //   let list1;
    //   beforeEach(() => {
    //     list1 = Type.list([Type.integer(1), Type.integer(2)]);
    //   });
    //   it("[1, 2] = [1, 2]", () => {
    //     const result = Interpreter.matchOperator(list1, list1, vars);
    //     assert.deepStrictEqual(result, list1);
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("[1, 2] = [1, 3]", () => {
    //     const list2 = Type.list([Type.integer(1), Type.integer(3)]);
    //     const result = Interpreter.matchOperator(list2, list1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("[1, 2] = [1 | 2]", () => {
    //     const list2 = Type.improperList([Type.integer(1), Type.integer(2)]);
    //     const result = Interpreter.matchOperator(list2, list1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("[1, 2] = :abc", () => {
    //     const myAtom = Type.atom("abc");
    //     const result = Interpreter.matchOperator(myAtom, list1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("[] = [1, 2]", () => {
    //     const result = Interpreter.matchOperator(list1, Type.list(), vars);
    //     assert.isFalse(result);
    //   });
    //   it("[1, 2] = []", () => {
    //     const emptyList = Type.list();
    //     const result = Interpreter.matchOperator(emptyList, list1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("[] = []", () => {
    //     const emptyList = Type.list();
    //     const result = Interpreter.matchOperator(emptyList, emptyList, vars);
    //     assert.deepStrictEqual(result, emptyList);
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("[x, 2, y] = [1, 2, 3]", () => {
    //     const left = Type.list([
    //       Type.variablePattern("x"),
    //       Type.integer(2),
    //       Type.variablePattern("y"),
    //     ]);
    //     const right = Type.list([
    //       Type.integer(1),
    //       Type.integer(2),
    //       Type.integer(3),
    //     ]);
    //     const result = Interpreter.matchOperator(right, left, vars);
    //     assert.deepStrictEqual(result, right);
    //     const expectedVars = {
    //       a: Type.integer(9),
    //       x: Type.integer(1),
    //       y: Type.integer(3),
    //     };
    //     assert.deepStrictEqual(vars, expectedVars);
    //   });
    // });

    describe("list and tuple shapes", () => {
      const x = Type.variablePattern("x");
      const y = Type.variablePattern("y");

      const integer1 = Type.integer(1);
      const integer2 = Type.integer(2);
      const integer3 = Type.integer(3);

      // [x, y] = [1, 2]
      it("list with the same shape", () => {
        const right = Type.list([integer1, integer2]);

        const result = Interpreter.matchOperator(
          right,
          Type.list([x, y]),
          context,
        );

        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars.__matched__, {
          x: integer1,
          y: integer2,
        });
      });

      // [x, y] = [1, 2, 3]
      it("list length mismatch", () => {
        const result = Interpreter.matchOperator(
          Type.list([integer1, integer2, integer3]),
          Type.list([x, y]),
          context,
        );

        assert.isFalse(result);
        assert.deepStrictEqual(context.vars.__matched__, {});
      });

      // [x | y] = [1, 2]
      it("improper list pattern against a proper list with the same items", () => {
        const result = Interpreter.matchOperator(
          Type.list([integer1, integer2]),
          Type.improperList([x, y]),
          context,
        );

        assert.isFalse(result);
        assert.deepStrictEqual(context.vars.__matched__, {});
      });

      // [x, y] = [1 | 2]
      it("proper list pattern against an improper list with the same items", () => {
        const result = Interpreter.matchOperator(
          Type.improperList([integer1, integer2]),
          Type.list([x, y]),
          context,
        );

        assert.isFalse(result);
        assert.deepStrictEqual(context.vars.__matched__, {});
      });

      // [x, 2] = [1, 3]
      it("list element mismatch", () => {
        const result = Interpreter.matchOperator(
          Type.list([integer1, integer3]),
          Type.list([x, integer2]),
          context,
        );

        assert.isFalse(result);
      });

      // {x, y} = {1, 2}
      it("tuple with the same shape", () => {
        const right = Type.tuple([integer1, integer2]);

        const result = Interpreter.matchOperator(
          right,
          Type.tuple([x, y]),
          context,
        );

        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars.__matched__, {
          x: integer1,
          y: integer2,
        });
      });

      // {x, y} = {1, 2, 3}
      it("tuple size mismatch", () => {
        const result = Interpreter.matchOperator(
          Type.tuple([integer1, integer2, integer3]),
          Type.tuple([x, y]),
          context,
        );

        assert.isFalse(result);
        assert.deepStrictEqual(context.vars.__matched__, {});
      });

      // {x, 2} = {1, 3}
      it("tuple element mismatch", () => {
        const result = Interpreter.matchOperator(
          Type.tuple([integer1, integer3]),
          Type.tuple([x, integer2]),
          context,
        );

        assert.isFalse(result);
      });
    });

    describe("map type", () => {
      const map = Type.map([
        [Type.atom("x"), Type.integer(1)],
        [Type.atom("y"), Type.integer(2)],
      ]);

      const emptyMap = Type.map();

      // %{x: 1, y: 2} = %{x: 1, y: 2}
      it("left and right maps have the same items", () => {
        const left = map;

        const right = Type.map([
          [Type.atom("x"), Type.integer(1)],
          [Type.atom("y"), Type.integer(2)],
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.deepStrictEqual(result, right);
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      // %{x: 1, y: 2} = %{x: 1, y: 2, z: 3}
      it("right map has all the same items as the left map plus additional ones", () => {
        const left = map;

        const right = Type.map([
          [Type.atom("x"), Type.integer(1)],
          [Type.atom("y"), Type.integer(2)],
          [Type.atom("z"), Type.integer(3)],
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.deepStrictEqual(result, right);
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      // %{x: 1, y: 2, z: 3} = %{x: 1, y: 2}
      it("right map is missing some some keys from the left map", () => {
        const left = Type.map([
          [Type.atom("x"), Type.integer(1)],
          [Type.atom("y"), Type.integer(2)],
          [Type.atom("z"), Type.integer(3)],
        ]);

        const right = map;

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // %{x: 1, y: 2} = %{x: 1, y: 3}
      it("some values in the left map don't match values in the right map", () => {
        const left = map;

        const right = Type.map([
          [Type.atom("x"), Type.integer(1)],
          [Type.atom("y"), Type.integer(3)],
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // %{x: 1, y: 2} = :abc
      it("left map != right non-map", () => {
        const left = map;
        const right = Type.atom("abc");

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // {k: x, m: 2, n: z} = %{k: 1, m: 2, n: 3}
      it("left map has variables", () => {
        const left = Type.map([
          [Type.atom("k"), Type.variablePattern("x")],
          [Type.atom("m"), Type.integer(2)],
          [Type.atom("n"), Type.variablePattern("z")],
        ]);

        const right = Type.map([
          [Type.atom("k"), Type.integer(1)],
          [Type.atom("m"), Type.integer(2)],
          [Type.atom("n"), Type.integer(3)],
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            z: Type.integer(3),
          },
        });
      });

      // %{x: 1, y: 2} = %{}
      it("left is a non-empty map, right is an empty map", () => {
        const left = map;
        const right = emptyMap;

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // %{} = %{x: 1, y: 2}
      it("left is an empty map, right is a non-empty map", () => {
        const left = emptyMap;
        const right = map;
        const result = Interpreter.matchOperator(right, left, context);

        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      // %{} = %{}
      it("both left and right maps are empty", () => {
        const left = emptyMap;
        const right = emptyMap;
        const result = Interpreter.matchOperator(right, left, context);

        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });
    });

    // A match inside a pattern constrains the term from both sides, so a
    // variable on either side binds to the term rather than to what stands
    // opposite it.
    describe("match pattern", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const constraint = Type.map([[Type.atom("a"), Type.integer(1)]]);

      // %{a: 1} = x = %{a: 1, b: 2}
      it("binds a variable standing on the right of the match", () => {
        const pattern = Type.matchPattern(
          constraint,
          Type.variablePattern("x"),
        );

        const result = Interpreter.matchOperator(term, pattern, context);

        assert.deepStrictEqual(result, term);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {x: term},
        });
      });

      // x = %{a: 1} = %{a: 1, b: 2}
      it("binds a variable standing on the left of the match", () => {
        const pattern = Type.matchPattern(
          Type.variablePattern("x"),
          constraint,
        );

        const result = Interpreter.matchOperator(term, pattern, context);

        assert.deepStrictEqual(result, term);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {x: term},
        });
      });

      // x = %{a: 3}, matched against %{a: 1, b: 2} without raising
      it("fails on a constraint standing on the right of the match", () => {
        const pattern = Type.matchPattern(
          Type.variablePattern("x"),
          Type.map([[Type.atom("a"), Type.integer(3)]]),
        );

        const result = Interpreter.matchOperator(term, pattern, context);

        assert.isFalse(result);
      });

      // %{a: 3} = x, matched against %{a: 1, b: 2} without raising
      it("fails on a constraint standing on the left of the match", () => {
        const pattern = Type.matchPattern(
          Type.map([[Type.atom("a"), Type.integer(3)]]),
          Type.variablePattern("x"),
        );

        const result = Interpreter.matchOperator(term, pattern, context);

        assert.isFalse(result);
      });
    });

    describe("match placeholder", () => {
      it("on the left", () => {
        // _placeholder = 2
        const result = Interpreter.matchOperator(
          Type.integer(2),
          Type.matchPlaceholder(),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(2));

        // Verify no variable was bound from the placeholder
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      it("on the right", () => {
        const expectedVars = {...varsWithEmptyMatchedValues};
        delete expectedVars.__matched__;

        // fn 2 = _placeholder -> :ok end
        const fun = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [
                Type.matchPattern(Type.integer(2), Type.matchPlaceholder()),
              ],
              guards: [],
              body: (context) => {
                // Unlike "on the left" which tests matchOperator() directly, this test uses
                // callAnonymousFunction() which calls updateVarsToMatchedValues() after matching,
                // deleting __matched__ from context.vars.
                // Verify no variable was bound from the placeholder.
                assert.deepStrictEqual(context.vars, expectedVars);

                return Type.atom("ok");
              },
            },
          ],
          context,
        );

        const result = Interpreter.callAnonymousFunction(fun, [
          Type.integer(2),
        ]);

        assert.deepStrictEqual(result, Type.atom("ok"));
      });

      // <<prefix::size(8), _rest::binary>> = "hello"
      it("last bitstring segment", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("prefix"), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        // Match placeholder doesn't bind to variables, so prefix should be the only variable
        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            prefix: Type.integer(104),
          },
        });
      });

      // <<_prefix::size(8), rest::binary>> = "hello"
      it("non-last bitstring segment", () => {
        const myBitstring = Type.bitstring("hello");

        const result = Interpreter.matchOperator(
          myBitstring,
          Type.bitstringPattern([
            Type.bitstringSegment(Type.matchPlaceholder(), {
              type: "integer",
              size: Type.integer(8),
            }),
            Type.bitstringSegment(Type.variablePattern("rest"), {
              type: "binary",
            }),
          ]),
          context,
        );

        assertBoxedStrictEqual(result, myBitstring);

        assertBoxedStrictEqual(
          context.vars.__matched__.rest,
          Type.bitstring("ello"),
        );

        // Match placeholder doesn't bind to variables, so only rest should be bound
        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            rest: context.vars.__matched__.rest,
          },
        });
      });
    });

    describe("nested match operators", () => {
      it("x = 2 = 2", () => {
        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(Type.integer(2), Type.integer(2), context),
          Type.variablePattern("x"),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(2));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(2),
          },
        });
      });

      it("x = 2 = 3", () => {
        // The first match to run fails, so the other one never runs
        const result = Interpreter.matchOperator(
          Type.integer(3),
          Type.integer(2),
          context,
        );

        assert.isFalse(result);
      });

      it("2 = x = 2", () => {
        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(
            Type.integer(2),
            Type.variablePattern("x"),
            context,
          ),
          Type.integer(2),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(2));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(2),
          },
        });
      });

      it("2 = x = 3", () => {
        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(
            Type.integer(3),
            Type.variablePattern("x"),
            context,
          ),
          Type.integer(2),
          context,
        );

        assert.isFalse(result);
      });

      it("2 = 2 = x, (x = 2)", () => {
        const context = contextFixture({
          vars: {
            a: Type.integer(9),
            x: Type.integer(2),
          },
        });

        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(context.vars.x, Type.integer(2), context),
          Type.integer(2),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(2));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          x: Type.integer(2),
          __matched__: {},
        });
      });

      it("2 = 2 = x, (x = 3)", () => {
        const context = contextFixture({
          vars: {
            a: Type.integer(9),
            x: Type.integer(3),
          },
        });

        // The first match to run fails, so the other one never runs
        const result = Interpreter.matchOperator(
          context.vars.x,
          Type.integer(2),
          context,
        );

        assert.isFalse(result);
      });

      it("1 = 2 = x, (x = 2)", () => {
        const context = contextFixture({
          vars: {
            a: Type.integer(9),
            x: Type.integer(2),
          },
        });

        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(context.vars.x, Type.integer(2), context),
          Type.integer(1),
          context,
        );

        assert.isFalse(result);
      });

      it("y = x + (x = 3) + x, (x = 11)", () => {
        const context = contextFixture({
          vars: {
            a: Type.integer(9),
            x: Type.integer(11),
          },
        });

        const result = Interpreter.matchOperator(
          Erlang["+/2"](
            Erlang["+/2"](
              context.vars.x,
              Interpreter.matchOperator(
                Type.integer(3),
                Type.variablePattern("x"),
                context,
              ),
            ),
            context.vars.x,
          ),
          Type.variablePattern("y"),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(25));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          x: Type.integer(11),
          __matched__: {
            x: Type.integer(3),
            y: Type.integer(25),
          },
        });
      });

      it("[1 = 1] = [1 = 1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Interpreter.matchOperator(
              Type.integer(1),
              Type.integer(1),
              context,
            ),
          ]),
          Type.list([Type.matchPattern(Type.integer(1), Type.integer(1))]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));
        assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
      });

      it("[1 = 1] = [1 = 2]", () => {
        // The first match to run fails, so the other one never runs
        const result = Interpreter.matchOperator(
          Type.integer(2),
          Type.integer(1),
          context,
        );

        assert.isFalse(result);
      });

      it("[1 = 1] = [2 = 1]", () => {
        // The first match to run fails, so the other one never runs
        const result = Interpreter.matchOperator(
          Type.integer(1),
          Type.integer(2),
          context,
        );

        assert.isFalse(result);
      });

      it("[1 = 2] = [1 = 1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Interpreter.matchOperator(
              Type.integer(1),
              Type.integer(1),
              context,
            ),
          ]),
          Type.list([Type.matchPattern(Type.integer(1), Type.integer(2))]),
          context,
        );

        assert.isFalse(result);
      });

      it("[2 = 1] = [1 = 1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Interpreter.matchOperator(
              Type.integer(1),
              Type.integer(1),
              context,
            ),
          ]),
          Type.list([Type.matchPattern(Type.integer(2), Type.integer(1))]),
          context,
        );

        assert.isFalse(result);
      });

      it("{a = b, 2, 3} = {1, c = d, 3} = {1, 2, e = f}", () => {
        const context = contextFixture({
          vars: {
            a: Type.integer(9),
            f: Type.integer(3),
          },
        });

        const result = Interpreter.matchOperator(
          Interpreter.matchOperator(
            Type.tuple([
              Type.integer(1),
              Type.integer(2),
              Interpreter.matchOperator(
                context.vars.f,
                Type.variablePattern("e"),
                context,
              ),
            ]),
            Type.tuple([
              Type.integer(1),
              Type.matchPattern(
                Type.variablePattern("c"),
                Type.variablePattern("d"),
              ),
              Type.integer(3),
            ]),
            context,
          ),
          Type.tuple([
            Type.matchPattern(
              Type.variablePattern("a"),
              Type.variablePattern("b"),
            ),
            Type.integer(2),
            Type.integer(3),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          f: Type.integer(3),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(1),
            c: Type.integer(2),
            d: Type.integer(2),
            e: Type.integer(3),
          },
        });
      });
    });

    describe("nested match pattern (with unresolved variables)", () => {
      it("[[a | b] = [c | d]] = [[1, 2, 3]]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ]),
          Type.list([
            Type.matchPattern(
              Type.consPattern(
                Type.variablePattern("a"),
                Type.variablePattern("b"),
              ),
              Type.consPattern(
                Type.variablePattern("c"),
                Type.variablePattern("d"),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.list([Type.integer(2), Type.integer(3)]),
            c: Type.integer(1),
            d: Type.list([Type.integer(2), Type.integer(3)]),
          },
        });
      });

      it("[[[a | b] = [c | d]] = [[e | f]]] = [[[1, 2, 3]]]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Type.list([
              Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
            ]),
          ]),
          Type.list([
            Type.matchPattern(
              Type.list([
                Type.matchPattern(
                  Type.consPattern(
                    Type.variablePattern("a"),
                    Type.variablePattern("b"),
                  ),
                  Type.consPattern(
                    Type.variablePattern("c"),
                    Type.variablePattern("d"),
                  ),
                ),
              ]),
              Type.list([
                Type.consPattern(
                  Type.variablePattern("e"),
                  Type.variablePattern("f"),
                ),
              ]),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.list([
              Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
            ]),
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.list([Type.integer(2), Type.integer(3)]),
            c: Type.integer(1),
            d: Type.list([Type.integer(2), Type.integer(3)]),
            e: Type.integer(1),
            f: Type.list([Type.integer(2), Type.integer(3)]),
          },
        });
      });

      it("[[a, b] = [c, d]] = [[1, 2]]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
          Type.list([
            Type.matchPattern(
              Type.list([Type.variablePattern("a"), Type.variablePattern("b")]),
              Type.list([Type.variablePattern("c"), Type.variablePattern("d")]),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
          },
        });
      });

      it("[[[a, b] = [c, d]] = [[e, f]]] = [[[1, 2]]]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
          ]),
          Type.list([
            Type.matchPattern(
              Type.list([
                Type.matchPattern(
                  Type.list([
                    Type.variablePattern("a"),
                    Type.variablePattern("b"),
                  ]),
                  Type.list([
                    Type.variablePattern("c"),
                    Type.variablePattern("d"),
                  ]),
                ),
              ]),
              Type.list([
                Type.list([
                  Type.variablePattern("e"),
                  Type.variablePattern("f"),
                ]),
              ]),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.list([Type.list([Type.integer(1), Type.integer(2)])]),
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
            e: Type.integer(1),
            f: Type.integer(2),
          },
        });
      });

      it("[x = y] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.variablePattern("y"),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
          },
        });
      });

      it("[1 = x] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(Type.integer(1), Type.variablePattern("x")),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
          },
        });
      });

      it("[x = 1] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(Type.variablePattern("x"), Type.integer(1)),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
          },
        });
      });

      it("[x = y = z] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.variablePattern("z"),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[1 = x = y] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.integer(1),
              Type.matchPattern(
                Type.variablePattern("x"),
                Type.variablePattern("y"),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
          },
        });
      });

      it("[x = 1 = y] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(Type.integer(1), Type.variablePattern("y")),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
          },
        });
      });

      it("[x = y = 1] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(Type.variablePattern("y"), Type.integer(1)),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
          },
        });
      });

      it("[v = x = y = z] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("v"),
              Type.matchPattern(
                Type.variablePattern("x"),
                Type.matchPattern(
                  Type.variablePattern("y"),
                  Type.variablePattern("z"),
                ),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            v: Type.integer(1),
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[1 = x = y = z] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.integer(1),
              Type.matchPattern(
                Type.variablePattern("x"),
                Type.matchPattern(
                  Type.variablePattern("y"),
                  Type.variablePattern("z"),
                ),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[x = 1 = y = z] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.integer(1),
                Type.matchPattern(
                  Type.variablePattern("y"),
                  Type.variablePattern("z"),
                ),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[x = y = 1 = z] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.matchPattern(Type.integer(1), Type.variablePattern("z")),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[x = y = z = 1] = [1]", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1)]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.matchPattern(Type.variablePattern("z"), Type.integer(1)),
              ),
            ),
          ]),
          context,
        );
        assert.deepStrictEqual(result, Type.list([Type.integer(1)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
            y: Type.integer(1),
            z: Type.integer(1),
          },
        });
      });

      it("[x = y = z] = [a = b = c = 2]", () => {
        const result = Interpreter.matchOperator(
          Type.list([
            Interpreter.matchOperator(
              Interpreter.matchOperator(
                Interpreter.matchOperator(
                  Type.integer(2),
                  Type.variablePattern("c"),
                  context,
                ),
                Type.variablePattern("b"),
                context,
              ),
              Type.variablePattern("a"),
              context,
            ),
          ]),
          Type.list([
            Type.matchPattern(
              Type.variablePattern("x"),
              Type.matchPattern(
                Type.variablePattern("y"),
                Type.variablePattern("z"),
              ),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(result, Type.list([Type.integer(2)]));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(2),
            b: Type.integer(2),
            c: Type.integer(2),
            x: Type.integer(2),
            y: Type.integer(2),
            z: Type.integer(2),
          },
        });
      });

      it("%{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: 1, b: 2}}", () => {
        const result = Interpreter.matchOperator(
          Type.map([
            [
              Type.atom("x"),
              Type.map([
                [Type.atom("a"), Type.integer(1)],
                [Type.atom("b"), Type.integer(2)],
              ]),
            ],
          ]),
          Type.map([
            [
              Type.atom("x"),
              Type.matchPattern(
                Type.map([
                  [Type.atom("a"), Type.variablePattern("a")],
                  [Type.atom("b"), Type.variablePattern("b")],
                ]),
                Type.map([
                  [Type.atom("a"), Type.variablePattern("c")],
                  [Type.atom("b"), Type.variablePattern("d")],
                ]),
              ),
            ],
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.map([
            [
              Type.atom("x"),
              Type.map([
                [Type.atom("a"), Type.integer(1)],
                [Type.atom("b"), Type.integer(2)],
              ]),
            ],
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
          },
        });
      });

      it("%{y: %{x: %{a: a, b: b} = %{a: c, b: d}} = %{x: %{a: e, b: f}}} = %{y: %{x: %{a: 1, b: 2}}}", () => {
        const result = Interpreter.matchOperator(
          Type.map([
            [
              Type.atom("y"),
              Type.map([
                [
                  Type.atom("x"),
                  Type.map([
                    [Type.atom("a"), Type.integer(1)],
                    [Type.atom("b"), Type.integer(2)],
                  ]),
                ],
              ]),
            ],
          ]),
          Type.map([
            [
              Type.atom("y"),
              Type.matchPattern(
                Type.map([
                  [
                    Type.atom("x"),
                    Type.matchPattern(
                      Type.map([
                        [Type.atom("a"), Type.variablePattern("a")],
                        [Type.atom("b"), Type.variablePattern("b")],
                      ]),
                      Type.map([
                        [Type.atom("a"), Type.variablePattern("c")],
                        [Type.atom("b"), Type.variablePattern("d")],
                      ]),
                    ),
                  ],
                ]),
                Type.map([
                  [
                    Type.atom("x"),
                    Type.map([
                      [Type.atom("a"), Type.variablePattern("e")],
                      [Type.atom("b"), Type.variablePattern("f")],
                    ]),
                  ],
                ]),
              ),
            ],
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.map([
            [
              Type.atom("y"),
              Type.map([
                [
                  Type.atom("x"),
                  Type.map([
                    [Type.atom("a"), Type.integer(1)],
                    [Type.atom("b"), Type.integer(2)],
                  ]),
                ],
              ]),
            ],
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
            e: Type.integer(1),
            f: Type.integer(2),
          },
        });
      });

      it("{{a, b} = {c, d}} = {{1, 2}}", () => {
        const result = Interpreter.matchOperator(
          Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
          Type.tuple([
            Type.matchPattern(
              Type.tuple([
                Type.variablePattern("a"),
                Type.variablePattern("b"),
              ]),
              Type.tuple([
                Type.variablePattern("c"),
                Type.variablePattern("d"),
              ]),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
          },
        });
      });

      it("{{{a, b} = {c, d}} = {{e, f}}} = {{{1, 2}}}", () => {
        const result = Interpreter.matchOperator(
          Type.tuple([
            Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
          ]),
          Type.tuple([
            Type.matchPattern(
              Type.tuple([
                Type.matchPattern(
                  Type.tuple([
                    Type.variablePattern("a"),
                    Type.variablePattern("b"),
                  ]),
                  Type.tuple([
                    Type.variablePattern("c"),
                    Type.variablePattern("d"),
                  ]),
                ),
              ]),
              Type.tuple([
                Type.tuple([
                  Type.variablePattern("e"),
                  Type.variablePattern("f"),
                ]),
              ]),
            ),
          ]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.tuple([
            Type.tuple([Type.tuple([Type.integer(1), Type.integer(2)])]),
          ]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            a: Type.integer(1),
            b: Type.integer(2),
            c: Type.integer(1),
            d: Type.integer(2),
            e: Type.integer(1),
            f: Type.integer(2),
          },
        });
      });
    });

    // TODO: finish overhaul, remember about Elixir consistency tests
    // describe("tuple type", () => {
    //   let tuple1;
    //   beforeEach(() => {
    //     tuple1 = Type.tuple([Type.integer(1), Type.integer(2)]);
    //   });
    //   it("{1, 2} = {1, 2}", () => {
    //     const result = Interpreter.matchOperator(tuple1, tuple1, vars);
    //     assert.deepStrictEqual(result, tuple1);
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("{1, 2} = {1, 3}", () => {
    //     const tuple2 = Type.tuple([Type.integer(1), Type.integer(3)]);
    //     const result = Interpreter.matchOperator(tuple2, tuple1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("{1, 2} = :abc", () => {
    //     const myAtom = Type.atom("abc");
    //     const result = Interpreter.matchOperator(myAtom, tuple1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("{} = {1, 2}", () => {
    //     const result = Interpreter.matchOperator(tuple1, Type.tuple([]), vars);
    //     assert.isFalse(result);
    //   });
    //   it("{1, 2} = {}", () => {
    //     const emptyTuple = Type.tuple([]);
    //     const result = Interpreter.matchOperator(emptyTuple, tuple1, vars);
    //     assert.isFalse(result);
    //   });
    //   it("{} = {}", () => {
    //     const emptyTuple = Type.tuple([]);
    //     const result = Interpreter.matchOperator(emptyTuple, emptyTuple, vars);
    //     assert.deepStrictEqual(result, emptyTuple);
    //     assert.deepStrictEqual(vars, {a: Type.integer(9)});
    //   });
    //   it("{x, 2, y} = {1, 2, 3}", () => {
    //     const left = Type.tuple([
    //       Type.variablePattern("x"),
    //       Type.integer(2),
    //       Type.variablePattern("y"),
    //     ]);
    //     const right = Type.tuple([
    //       Type.integer(1),
    //       Type.integer(2),
    //       Type.integer(3),
    //     ]);
    //     const result = Interpreter.matchOperator(right, left, vars);
    //     assert.deepStrictEqual(result, right);
    //     const expectedVars = {
    //       a: Type.integer(9),
    //       x: Type.integer(1),
    //       y: Type.integer(3),
    //     };
    //     assert.deepStrictEqual(vars, expectedVars);
    //   });
    // });

    // ^x = y
    it("pinned reference == right reference with more zero ID words", () => {
      const pinned = Type.reference("my_node", 0, [5]);
      const right = Type.reference("my_node", 0, [5, 0]);

      assert.strictEqual(
        Interpreter.matchOperator(right, pinned, context),
        right,
      );

      assert.deepStrictEqual(context.vars, varsWithEmptyMatchedValues);
    });

    describe("variable pattern", () => {
      // x = 2
      it("variable pattern == anything", () => {
        const result = Interpreter.matchOperator(
          Type.integer(2),
          Type.variablePattern("x"),
          context,
        );

        assert.deepStrictEqual(result, Type.integer(2));

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(2),
          },
        });
      });

      // [x, x] = [1, 1]
      it("multiple variables with the same name being matched to the same value", () => {
        const result = Interpreter.matchOperator(
          Type.list([Type.integer(1), Type.integer(1)]),
          Type.list([Type.variablePattern("x"), Type.variablePattern("x")]),
          context,
        );

        assert.deepStrictEqual(
          result,
          Type.list([Type.integer(1), Type.integer(1)]),
        );

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(1),
          },
        });
      });

      // [x, x] = [1, 2]
      it("multiple variables with the same name being matched to the different values", () => {
        const left = Type.list([
          Type.variablePattern("x"),
          Type.variablePattern("x"),
        ]);

        const right = Type.list([Type.integer(1), Type.integer(2)]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // [x, x] = [0, 1]
      it("multiple variables with the same name being matched to zero and a different value", () => {
        const left = Type.list([
          Type.variablePattern("x"),
          Type.variablePattern("x"),
        ]);

        const right = Type.list([Type.integer(0), Type.integer(1)]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });

      // [x, x] = [0, 0]
      it("multiple variables with the same name being matched to zero twice", () => {
        const left = Type.list([
          Type.variablePattern("x"),
          Type.variablePattern("x"),
        ]);

        const right = Type.list([Type.integer(0), Type.integer(0)]);

        const result = Interpreter.matchOperator(right, left, context);
        assert.deepStrictEqual(result, right);

        assert.deepStrictEqual(context.vars, {
          a: Type.integer(9),
          __matched__: {
            x: Type.integer(0),
          },
        });
      });

      // [x, x] = [%{a: 1}, %{a: 1, b: 2}]
      it("multiple variables with the same name being matched to a map and its superset", () => {
        const left = Type.list([
          Type.variablePattern("x"),
          Type.variablePattern("x"),
        ]);

        const right = Type.list([
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
        ]);

        const result = Interpreter.matchOperator(right, left, context);

        assert.isFalse(result);
      });
    });

    describe("named function params", () => {
      it("(a = 1)", () => {
        const alias = Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
        );

        const fun = Type.atom("test_a");
        const args = Type.list([Type.integer(1)]);
        const result = Interpreter.callNamedFunction(alias, fun, args);

        assert.deepStrictEqual(
          result,
          Type.map([[Type.atom("a"), Type.integer(1)]]),
        );
      });

      it("(1 = a)", () => {
        const alias = Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
        );

        const fun = Type.atom("test_b");
        const args = Type.list([Type.integer(1)]);
        const result = Interpreter.callNamedFunction(alias, fun, args);

        assert.deepStrictEqual(
          result,
          Type.map([[Type.atom("a"), Type.integer(1)]]),
        );
      });

      it("(a = b = 1)", () => {
        const alias = Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
        );

        const fun = Type.atom("test_c");
        const args = Type.list([Type.integer(1)]);
        const result = Interpreter.callNamedFunction(alias, fun, args);

        assert.deepStrictEqual(
          result,
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(1)],
          ]),
        );
      });

      it("(a = 1 = b)", () => {
        const alias = Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.MatchOperator.Module1",
        );

        const fun = Type.atom("test_d");
        const args = Type.list([Type.integer(1)]);
        const result = Interpreter.callNamedFunction(alias, fun, args);

        assert.deepStrictEqual(
          result,
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(1)],
          ]),
        );
      });
    });
  });

  describe("maybeInitModuleProxy()", () => {
    beforeEach(() => {
      delete globalThis.Elixir_MyModuleExName;
      delete globalThis.Erlang_My_Module;
    });

    describe("Elixir module (default)", () => {
      it("proxy hasn't been initiated yet", () => {
        Interpreter.maybeInitModuleProxy(
          "MyModuleExName",
          "Elixir_MyModuleExName",
        );

        assert.deepStrictEqual(
          globalThis.Elixir_MyModuleExName.__exModule__,
          Type.alias("MyModuleExName"),
        );

        assert.deepStrictEqual(
          globalThis.Elixir_MyModuleExName.__exports__,
          new Set(),
        );

        assert.deepStrictEqual(
          globalThis.Elixir_MyModuleExName.__jsBindings__,
          new Map(),
        );

        assert.equal(
          globalThis.Elixir_MyModuleExName.__jsName__,
          "Elixir_MyModuleExName",
        );

        globalThis.Elixir_MyModuleExName["my_defined_fun/3"] = () =>
          "my_defined_fun/3 result";

        assert.equal(
          globalThis.Elixir_MyModuleExName["my_defined_fun/3"](),
          "my_defined_fun/3 result",
        );

        assertBoxedError(
          () =>
            globalThis.Elixir_MyModuleExName["my_undefined_fun/3"](
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ),
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(
            Type.alias("MyModuleExName"),
            "my_undefined_fun",
            3,
          ),
        );
      });

      it("proxy has been already initiated", () => {
        Interpreter.maybeInitModuleProxy(
          "MyModuleExName",
          "Elixir_MyModuleExName",
        );

        globalThis.Elixir_MyModuleExName["my_defined_fun/3"] = () =>
          "my_defined_fun/3 result";

        globalThis.Elixir_MyModuleExName.__exports__.add("my_defined_fun/3");

        Interpreter.maybeInitModuleProxy(
          "MyModuleExName",
          "Elixir_MyModuleExName",
        );

        assert.equal(
          globalThis.Elixir_MyModuleExName["my_defined_fun/3"](),
          "my_defined_fun/3 result",
        );

        assert.deepStrictEqual(
          globalThis.Elixir_MyModuleExName.__exports__,
          new Set(["my_defined_fun/3"]),
        );
      });

      describe("undefined function", () => {
        beforeEach(() => {
          Interpreter.maybeInitModuleProxy(
            "MyModuleExName",
            "Elixir_MyModuleExName",
          );
        });

        const assertUndefined = (key, functionName, arity) => {
          const args = Array.from({length: arity}, (_value, i) =>
            Type.integer(i),
          );

          assertBoxedError(
            () => globalThis.Elixir_MyModuleExName[key](...args),
            "UndefinedFunctionError",
            buildUndefinedFunctionErrorMsg(
              Type.alias("MyModuleExName"),
              functionName,
              arity,
            ),
          );
        };

        it("is named without the async key's suffix", () => {
          assertUndefined("my_fun_x@async/2", "my_fun_x", 2);
        });

        it("with a slash in its name", () => {
          assertUndefined("..///3", "..//", 3);
        });

        it("with a slash in its name, called by its async key", () => {
          assertUndefined("..//@async/3", "..//", 3);
        });
      });

      it("makes an object that isn't a Proxy itself", () => {
        Interpreter.maybeInitModuleProxy(
          "MyModuleExName",
          "Elixir_MyModuleExName",
        );

        assert.isFalse(types.isProxy(globalThis.Elixir_MyModuleExName));
      });
    });

    describe("Erlang module", () => {
      it("proxy hasn't been initiated yet", () => {
        Interpreter.maybeInitModuleProxy(
          "my_module",
          "Erlang_My_Module",
          "erlang",
        );

        assert.deepStrictEqual(
          globalThis.Erlang_My_Module.__exModule__,
          Type.atom("my_module"),
        );

        assert.deepStrictEqual(
          globalThis.Erlang_My_Module.__exports__,
          new Set(),
        );

        assert.deepStrictEqual(
          globalThis.Erlang_My_Module.__jsBindings__,
          new Map(),
        );

        assert.equal(
          globalThis.Erlang_My_Module.__jsName__,
          "Erlang_My_Module",
        );

        globalThis.Erlang_My_Module["my_defined_fun/3"] = () =>
          "my_defined_fun/3 result";

        assert.equal(
          globalThis.Erlang_My_Module["my_defined_fun/3"](),
          "my_defined_fun/3 result",
        );

        assertBoxedError(
          () =>
            globalThis.Erlang_My_Module["my_undefined_fun/3"](
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ),
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(
            Type.atom("my_module"),
            "my_undefined_fun",
            3,
          ),
        );
      });

      it("proxy has been already initiated", () => {
        Interpreter.maybeInitModuleProxy(
          "my_module",
          "Erlang_My_Module",
          "erlang",
        );

        globalThis.Erlang_My_Module["my_defined_fun/3"] = () =>
          "my_defined_fun/3 result";

        globalThis.Erlang_My_Module.__exports__.add("my_defined_fun/3");

        Interpreter.maybeInitModuleProxy(
          "my_module",
          "Erlang_My_Module",
          "erlang",
        );

        assert.equal(
          globalThis.Erlang_My_Module["my_defined_fun/3"](),
          "my_defined_fun/3 result",
        );

        assert.deepStrictEqual(
          globalThis.Erlang_My_Module.__exports__,
          new Set(["my_defined_fun/3"]),
        );
      });

      it("makes an object that isn't a Proxy itself", () => {
        Interpreter.maybeInitModuleProxy(
          "my_module",
          "Erlang_My_Module",
          "erlang",
        );

        assert.isFalse(types.isProxy(globalThis.Erlang_My_Module));
      });
    });

    it("gives undefined for a symbol key", () => {
      Interpreter.maybeInitModuleProxy(
        "my_module",
        "Erlang_My_Module",
        "erlang",
      );

      assert.isUndefined(globalThis.Erlang_My_Module[Symbol.toStringTag]);
    });

    describe("a missing function", () => {
      beforeEach(() => {
        CallStack.reset();
        Interpreter.maybeInitModuleProxy(
          "my_module",
          "Erlang_My_Module",
          "erlang",
        );
      });

      afterEach(() => CallStack.reset());

      it("raises nothing when its key is read", () => {
        assert.isFunction(globalThis.Erlang_My_Module["my_undefined_fun/2"]);
        assert.isFunction(
          globalThis.Erlang_My_Module["my_undefined_fun@async/2"],
        );
      });

      for (const key of ["my_undefined_fun/2", "my_undefined_fun@async/2"]) {
        it(`raises undef with the args when its key ${key} is called`, () => {
          const args = [Type.atom("a"), Type.atom("b")];
          let caught;

          try {
            globalThis.Erlang_My_Module[key](...args);
          } catch (error) {
            caught = error;
          }

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(caught.value, Type.atom("undef"));

          assert.deepStrictEqual(
            Interpreter.boxStacktrace(caught),
            Type.list([
              Type.tuple([
                Type.atom("my_module"),
                Type.atom("my_undefined_fun"),
                Type.list(args),
                Type.list(),
              ]),
            ]),
          );
        });
      }

      it("evaluates the args before it raises", () => {
        const evaluated = [];

        const arg = (name) => {
          evaluated.push(name);
          return Type.atom(name);
        };

        assertBoxedError(
          () =>
            globalThis.Erlang_My_Module["my_undefined_fun/2"](
              arg("a"),
              arg("b"),
            ),
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(
            Type.atom("my_module"),
            "my_undefined_fun",
            2,
          ),
        );

        assert.deepStrictEqual(evaluated, ["a", "b"]);
      });

      it("raises undef when a key that names no function is read", () => {
        assertBoxedError(
          () => globalThis.Erlang_My_Module.then,
          "UndefinedFunctionError",
          "function :my_module.then/0 is undefined or private",
        );
      });

      it("names the function of an operator key", () => {
        assertBoxedError(
          () =>
            globalThis.Erlang_My_Module["//2"](
              Type.integer(1),
              Type.integer(2),
            ),
          "UndefinedFunctionError",
          "function :my_module.//2 is undefined or private",
        );
      });

      it("names the function of a key with an empty function name", () => {
        const args = [Type.atom("a")];
        let caught;

        try {
          globalThis.Erlang_My_Module["/1"](...args);
        } catch (error) {
          caught = error;
        }

        assert.deepStrictEqual(
          Interpreter.boxStacktrace(caught),
          Type.list([
            Type.tuple([
              Type.atom("my_module"),
              Type.atom(""),
              Type.list(args),
              Type.list(),
            ]),
          ]),
        );
      });

      it("raises undef with the name of the module it was read from", () => {
        Interpreter.maybeInitModuleProxy(
          "MyModuleExName",
          "Elixir_MyModuleExName",
        );

        assertBoxedError(
          () => globalThis.Erlang_My_Module["my_undefined_fun/0"](),
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(
            Type.atom("my_module"),
            "my_undefined_fun",
            0,
          ),
        );

        assertBoxedError(
          () => globalThis.Elixir_MyModuleExName["my_undefined_fun/0"](),
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(
            Type.alias("MyModuleExName"),
            "my_undefined_fun",
            0,
          ),
        );
      });

      it("is called on the next read once it's defined", () => {
        const moduleProxy = globalThis.Erlang_My_Module;
        const call = () => moduleProxy["my_fun/0"]();

        assertBoxedError(
          call,
          "UndefinedFunctionError",
          buildUndefinedFunctionErrorMsg(Type.atom("my_module"), "my_fun", 0),
        );

        moduleProxy["my_fun/0"] = () => "version 1";
        assert.equal(call(), "version 1");

        moduleProxy["my_fun/0"] = () => "version 2";
        assert.equal(call(), "version 2");
      });

      it("isn't in the module proxy until it's defined", () => {
        const moduleProxy = globalThis.Erlang_My_Module;
        assert.isFalse("my_fun/0" in moduleProxy);

        moduleProxy["my_fun/0"] = () => "result";
        assert.isTrue("my_fun/0" in moduleProxy);
      });
    });
  });

  it("moduleExName()", () => {
    const name = "Aaa.Bbb.Ccc";
    const alias = Type.alias(name);
    const result = Interpreter.moduleExName(alias);

    assert.equal(result, name);
  });

  describe("missingModule()", () => {
    const raised = (fun) => {
      try {
        fun();
      } catch (thrown) {
        return thrown;
      }

      assert.fail("nothing was raised");
    };

    beforeEach(() => {
      delete globalThis.Erlang_Nomod;
      CallStack.reset();
    });

    afterEach(() => CallStack.reset());

    it("gives functions that raise undef with the module, function and args in the top frame", () => {
      const args = [Type.integer(1), Type.integer(2)];
      const fun = Interpreter.missingModule("nomod")["my_fun/2"];
      const error = raised(() => fun(...args));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("undef"));

      assert.deepStrictEqual(
        Erlang["hd/1"](Interpreter.boxStacktrace(error)),
        Type.tuple([
          Type.atom("nomod"),
          Type.atom("my_fun"),
          Type.list(args),
          Type.list(),
        ]),
      );
    });

    it("gives the module is not available message", () => {
      assertBoxedError(
        () =>
          Interpreter.missingModule("Elixir.Aaa.Nomod")["my_fun/1"](
            Type.integer(1),
          ),
        "UndefinedFunctionError",
        "function Aaa.Nomod.my_fun/1 is undefined (module Aaa.Nomod is not available)",
      );
    });

    it("names the function a waiting call reads", () => {
      const fun = Interpreter.missingModule("nomod")["my_fun@async/1"];
      const error = raised(() => fun(Type.integer(1)));

      assert.deepStrictEqual(
        Erlang["hd/1"](Interpreter.boxStacktrace(error)),
        Type.tuple([
          Type.atom("nomod"),
          Type.atom("my_fun"),
          Type.list([Type.integer(1)]),
          Type.list(),
        ]),
      );
    });

    describe("entry block of a function", () => {
      beforeEach(() => {
        Scheduler.reset();
      });

      afterEach(() => {
        ERTS.scheduler = null;
        Scheduler.reset();
      });

      it("raises undef with the args from the registers", () => {
        ERTS.scheduler = Scheduler;

        // The last register is one the caller used for something else.
        Scheduler.state.x.push(
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
        );

        const error = raised(
          Interpreter.missingModule("nomod")["my_fun/2"].entry,
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(error.value, Type.atom("undef"));

        assert.deepStrictEqual(
          Erlang["hd/1"](Interpreter.boxStacktrace(error)),
          Type.tuple([
            Type.atom("nomod"),
            Type.atom("my_fun"),
            Type.list([Type.integer(1), Type.integer(2)]),
            Type.list(),
          ]),
        );
      });

      it("raises when the build doesn't ship the scheduler", () => {
        assert.throw(
          Interpreter.missingModule("nomod")["my_fun/2"].entry,
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      });
    });

    it("returns the same proxy for the same module", () => {
      assert.strictEqual(
        Interpreter.missingModule("nomod"),
        Interpreter.missingModule("nomod"),
      );
    });

    it("gives way to a module defined after it was used", () => {
      const call = () =>
        (globalThis.Erlang_Nomod ?? Interpreter.missingModule("nomod"))[
          "my_fun/0"
        ]();

      assertBoxedError(
        call,
        "UndefinedFunctionError",
        "function :nomod.my_fun/0 is undefined (module :nomod is not available)",
      );

      Interpreter.maybeInitModuleProxy("nomod", "Erlang_Nomod", "erlang");
      globalThis.Erlang_Nomod["my_fun/0"] = () => "result";

      try {
        assert.equal(call(), "result");
      } finally {
        delete globalThis.Erlang_Nomod;
      }
    });

    it("leaves the module absent", () => {
      Interpreter.missingModule("nomod");

      assert.isUndefined(globalThis.Erlang_Nomod);

      assert.deepStrictEqual(
        Erlang["function_exported/3"](
          Type.atom("nomod"),
          Type.atom("module_info"),
          Type.integer(0),
        ),
        Type.boolean(false),
      );
    });
  });

  describe("moduleInfo()", () => {
    it("returns undefined when the module's info isn't registered", () => {
      assert.isUndefined(Interpreter.moduleInfo("module_info_test"));
    });
  });

  describe("moduleJsName()", () => {
    describe("boxed alias argument", () => {
      it("Elixir module alias without camel case segments", () => {
        const alias = Type.atom("Elixir.Aaa.Bbb.Ccc");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Elixir_Aaa_Bbb_Ccc");
      });

      it("Elixir module alias with camel case segments", () => {
        const alias = Type.atom("Elixir.AaaBbb.CccDdd");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Elixir_AaaBbb_CccDdd");
      });

      it(":erlang alias", () => {
        const alias = Type.atom("erlang");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Erlang");
      });

      it("single-segment Erlang module alias", () => {
        const alias = Type.atom("aaa");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Erlang_Aaa");
      });

      it("multiple-segment Erlang module alias", () => {
        const alias = Type.atom("aaa_bbb");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Erlang_Aaa_Bbb");
      });

      it("name with a char that isn't valid in a JS identifier", () => {
        const alias = Type.atom("my-mod");
        const result = Interpreter.moduleJsName(alias);

        assert.equal(result, "Erlang$my$2d$mod");
      });

      it("Elixir names with an underscore and with a dot", () => {
        assert.equal(
          Interpreter.moduleJsName(Type.atom("Elixir.Aaa.Bbb_Ccc")),
          "Elixir$Aaa$2e$Bbb_Ccc",
        );

        assert.equal(
          Interpreter.moduleJsName(Type.atom("Elixir.Aaa.Bbb.Ccc")),
          "Elixir_Aaa_Bbb_Ccc",
        );
      });
    });

    describe("JS string argument", () => {
      it("Elixir module alias without camel case segments", () => {
        const result = Interpreter.moduleJsName("Elixir.Aaa.Bbb.Ccc");
        assert.equal(result, "Elixir_Aaa_Bbb_Ccc");
      });

      it("Elixir module alias with camel case segments", () => {
        const result = Interpreter.moduleJsName("Elixir.AaaBbb.CccDdd");
        assert.equal(result, "Elixir_AaaBbb_CccDdd");
      });

      it(":erlang alias", () => {
        const result = Interpreter.moduleJsName("erlang");
        assert.equal(result, "Erlang");
      });

      it("single-segment Erlang module alias", () => {
        const result = Interpreter.moduleJsName("aaa");
        assert.equal(result, "Erlang_Aaa");
      });

      it("multiple-segment Erlang module alias", () => {
        const result = Interpreter.moduleJsName("aaa_bbb");
        assert.equal(result, "Erlang_Aaa_Bbb");
      });

      it("Erlang module alias with a segment starting with a digit", () => {
        const result = Interpreter.moduleJsName("aaa1_2bb");
        assert.equal(result, "Erlang_Aaa1_2bb");
      });

      it("name with a char that isn't valid in a JS identifier", () => {
        assert.equal(Interpreter.moduleJsName("my-mod"), "Erlang$my$2d$mod");
      });

      it("Erlang names with an underscore and with a dot", () => {
        assert.equal(Interpreter.moduleJsName("a_b"), "Erlang_A_B");
        assert.equal(Interpreter.moduleJsName("a.b"), "Erlang$a$2e$b");
      });

      it("Elixir names with an underscore and with a dot", () => {
        assert.equal(
          Interpreter.moduleJsName("Elixir.Aaa.Bbb_Ccc"),
          "Elixir$Aaa$2e$Bbb_Ccc",
        );
        assert.equal(
          Interpreter.moduleJsName("Elixir.Aaa.Bbb.Ccc"),
          "Elixir_Aaa_Bbb_Ccc",
        );
      });

      it("Erlang name with an uppercase letter", () => {
        assert.equal(Interpreter.moduleJsName("Aaa"), "Erlang$Aaa");
      });

      it("Erlang names with an empty segment between underscores", () => {
        assert.equal(Interpreter.moduleJsName("a__b"), "Erlang$a__b");
        assert.equal(Interpreter.moduleJsName("_a"), "Erlang$_a");
        assert.equal(Interpreter.moduleJsName("a_"), "Erlang$a_");
      });

      it("Erlang name shaped like an Elixir name", () => {
        assert.equal(
          Interpreter.moduleJsName("Elixir_Aaa"),
          "Erlang$Elixir_Aaa",
        );
      });

      it("Elixir name with a lowercase segment", () => {
        assert.equal(Interpreter.moduleJsName("Elixir.aaa"), "Elixir$aaa");
      });

      it("non-ASCII names", () => {
        assert.equal(Interpreter.moduleJsName("ßx"), "Erlang$$df$x");
        assert.equal(Interpreter.moduleJsName("ǆx"), "Erlang$$1c6$x");
      });

      it("name with a code point outside the Basic Multilingual Plane", () => {
        assert.equal(Interpreter.moduleJsName("a😀"), "Erlang$a$1f600$");
      });

      it("name with a trailing newline", () => {
        assert.equal(Interpreter.moduleJsName("aaa\n"), "Erlang$aaa$a$");
      });

      it("empty name", () => {
        assert.equal(Interpreter.moduleJsName(""), "Erlang$");
      });
    });
  });

  describe("moduleProxy()", () => {
    it("boxed alias argument", () => {
      const alias = Type.alias("String.Chars");
      const result = Interpreter.moduleProxy(alias);

      assert.equal(result, Elixir_String_Chars);
    });

    it("JS string argument", () => {
      const alias = "Elixir.String.Chars";
      const result = Interpreter.moduleProxy(alias);

      assert.equal(result, Elixir_String_Chars);
    });
  });

  describe("nativeRecordEntry()", () => {
    beforeEach(() => {
      Interpreter.defineNativeRecord(
        "native_record_entry_test",
        "point",
        true,
        [Type.atom("x")],
        [undefined],
      );
    });

    it("unknown module", () => {
      assert.isUndefined(
        Interpreter.nativeRecordEntry(
          "native_record_entry_test_other",
          "point",
        ),
      );
    });

    it("unknown record name", () => {
      assert.isUndefined(
        Interpreter.nativeRecordEntry("native_record_entry_test", "other"),
      );
    });
  });

  describe("normalizeError()", () => {
    it("normalizes a bare reason", () => {
      const result = Interpreter.normalizeError(Type.atom("badarg"));

      assert.deepStrictEqual(
        result,
        Type.errorStruct("ArgumentError", "argument error"),
      );
    });

    it("normalizes a struct that isn't an exception", () => {
      const reason = Type.struct("MyStruct", []);
      const result = Interpreter.normalizeError(reason);

      assert.isTrue(Type.isStruct(result, "ErlangError"));

      assert.deepStrictEqual(
        Type.mapGet(result, Type.atom("original")),
        reason,
      );
    });

    it("gives back an exception struct without Exception.normalize/3", () => {
      const normalize = sinon.spy(globalThis.Elixir_Exception, "normalize/3");

      try {
        const struct = Type.errorStruct("MyError", "my message");

        assert.strictEqual(Interpreter.normalizeError(struct), struct);
        sinon.assert.notCalled(normalize);
      } finally {
        normalize.restore();
      }
    });

    it("leaves a struct whose __exception__ isn't true to Exception.normalize/3", () => {
      const wrapped = Type.errorStruct("ErlangError", "wrapped");

      const normalize = sinon
        .stub(globalThis.Elixir_Exception, "normalize/3")
        .returns(wrapped);

      try {
        const struct = Type.struct("MyError", [
          [Type.atom("__exception__"), Type.boolean(false)],
        ]);

        assert.strictEqual(Interpreter.normalizeError(struct), wrapped);
      } finally {
        normalize.restore();
      }
    });
  });

  it("raiseArgumentError()", () => {
    assertBoxedError(
      () => Interpreter.raiseArgumentError("abc"),
      "ArgumentError",
      "abc",
    );
  });

  describe("raiseBadArityError()", () => {
    const buildFun = (arity) =>
      clauseFunFixture(arity, [], contextFixture(), "-my_fun/1-fun-0-");

    it("called with no args", () => {
      const fun = buildFun(1);

      assertBoxedError(
        () => Interpreter.raiseBadArityError(fun, []),
        "BadArityError",
        buildBadArityErrorMsg(fun, []),
      );
    });

    it("called with a single arg", () => {
      const fun = buildFun(2);
      const args = [Type.integer(9)];

      assertBoxedError(
        () => Interpreter.raiseBadArityError(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("called with multiple args", () => {
      const fun = buildFun(1);
      const args = [Type.integer(9), Type.integer(8)];

      assertBoxedError(
        () => Interpreter.raiseBadArityError(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    });

    it("raises the raw badarity reason", () => {
      const fun = buildFun(1);
      const args = [Type.integer(9), Type.integer(8)];

      let caught;

      try {
        Interpreter.raiseBadArityError(fun, args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        caught.value,
        Type.tuple([Type.atom("badarity"), Type.tuple([fun, Type.list(args)])]),
      );
    });
  });

  it("raiseBadFunctionError()", () => {
    const term = Type.atom("abc");

    let caught;

    try {
      Interpreter.raiseBadFunctionError(term);
    } catch (e) {
      caught = e;
    }

    assert.deepStrictEqual(
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      caught.value,
      Type.tuple([Type.atom("badfun"), term]),
    );

    assert.equal(
      boxedErrorMessage(caught),
      "(BadFunctionError) expected a function, got: :abc",
    );
  });

  // The function may rescue the error and carry on, recording other lines on its live frame,
  // which must not move the line the error reports.
  it("raiseBadFunctionError() puts a copy of the running function's frame on the error", () => {
    const frame = {
      module: "MyModule",
      moduleIsAtom: false,
      function: "my_fun",
      arityOrArgs: 1,
      file: "lib/my_module.ex",
      line: 11,
      errorInfo: null,
      hidden: false,
    };

    CallStack.reset();
    CallStack.push(frame);

    let caught;

    try {
      Interpreter.raiseBadFunctionError(Type.atom("abc"));
    } catch (e) {
      caught = e;
    } finally {
      CallStack.reset();
    }

    frame.line = 12;

    // The site is one that no live frame has.
    assert.deepStrictEqual(caught.stacktrace, [{...frame, line: 11, site: -1}]);
  });

  describe("raiseBifError()", () => {
    beforeEach(() => {
      CallStack.reset();
    });

    it("replaces the function's own frame with the raising frame", () => {
      const callerFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "maps",
        function: "get",
        arityOrArgs: 2,
        file: null,
        line: null,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      const args = [Type.atom("a"), Type.atom("b")];
      const reason = ["badmap", Type.atom("b")];

      let caught;

      try {
        Interpreter.raiseBifError(reason, "erlang", "map_get", args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erlang",
          function: "map_get",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
        callerFrame,
      ]);

      assert.equal(
        boxedErrorMessage(caught),
        "(BadMapError) expected a map, got:\n\n    :b\n",
      );
    });

    it("keeps a frame of the calling function under the raising frame", () => {
      const callerFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "MyPort",
        function: "my_port_fun",
        arityOrArgs: 1,
        file: null,
        line: null,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "maps",
          "from_list",
          args,
          "erl_stdlib_errors",
          null,
          {function: "my_helper", arityOrArgs: 2},
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "maps",
          function: "from_list",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
        {...ownFrame, function: "my_helper", arityOrArgs: 2},
        callerFrame,
      ]);

      // The frame on the live call stack stays as it was.
      assert.equal(ownFrame.function, "my_port_fun");
    });

    it("keeps a frame of each calling function when several are given", () => {
      const ownFrame = {
        module: "MyPort",
        function: "my_port_fun",
        arityOrArgs: 1,
        file: null,
        line: null,
        errorInfo: null,
      };

      const callerFrame = {...ownFrame, module: "MyModule", function: "my_fun"};

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "maps",
          "from_list",
          [Type.atom("a")],
          "erl_stdlib_errors",
          null,
          [
            {function: "inner_helper", arityOrArgs: 2},
            {module: "other", function: "outer_helper", arityOrArgs: 3},
          ],
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace.slice(1), [
        {...ownFrame, function: "inner_helper", arityOrArgs: 2},
        {
          ...ownFrame,
          module: "other",
          function: "outer_helper",
          arityOrArgs: 3,
        },
        callerFrame,
      ]);
    });

    it("the raising frame stands alone when the calling function is given and frame tracking is disabled", () => {
      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "maps",
          "from_list",
          args,
          "erl_stdlib_errors",
          null,
          {function: "my_helper", arityOrArgs: 2},
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "maps",
          function: "from_list",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("the raising frame stands alone when frame tracking is disabled", () => {
      const args = [Type.atom("a"), Type.atom("b")];
      const reason = ["badmap", Type.atom("b")];

      let caught;

      try {
        Interpreter.raiseBifError(reason, "maps", "find", args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "maps",
          function: "find",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
          ]),
        },
      ]);
    });

    it("names the kernel formatter for a kernel module", () => {
      const args = [Type.atom("abc")];

      let caught;

      try {
        Interpreter.raiseBifError("badarg", "os", "system_time", args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([[Type.atom("module"), Type.atom("erl_kernel_errors")]]),
      );
    });

    it("names the erts formatter for erts_internal", () => {
      const args = [Type.atom("abc")];

      let caught;

      try {
        Interpreter.raiseBifError("badarg", "erts_internal", "map_next", args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]),
      );
    });

    it("names the erts formatter for persistent_term", () => {
      const args = [Type.atom("abc")];

      let caught;

      try {
        Interpreter.raiseBifError("badarg", "persistent_term", "get", args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]),
      );
    });

    it("names the format module the raise site states over the inferred one", () => {
      const args = [Type.atom("abc")];

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "erlang",
          "map_get",
          args,
          "erl_stdlib_errors",
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([[Type.atom("module"), Type.atom("erl_stdlib_errors")]]),
      );
    });

    it("derives the message against the raising frame", () => {
      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseBifError("badarg", "maps", "from_list", args);
      } catch (e) {
        caught = e;
      }

      assert.equal(
        boxedErrorMessage(caught),
        "(ArgumentError) errors were found at the given arguments:\n\n  * 1st argument: not a list\n",
      );
    });

    it("plants the cause in the error_info map", () => {
      const args = [
        Type.bitstring("abc"),
        Type.bitstring("b"),
        Type.bitstring("x"),
        Type.list([Type.atom("y")]),
      ];

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "binary",
          "replace",
          args,
          "erl_stdlib_errors",
          "badopt",
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "binary",
          function: "replace",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: Type.map([
            [Type.atom("module"), Type.atom("erl_stdlib_errors")],
            [Type.atom("cause"), Type.atom("badopt")],
          ]),
        },
      ]);

      assert.equal(
        boxedErrorMessage(caught),
        "(ArgumentError) errors were found at the given arguments:\n\n  * 4th argument: invalid options\n",
      );
    });

    it("plants a cause given as a boxed term", () => {
      const args = [Type.charlist("ls")];
      const cause = Type.tuple([Type.atom("open_port"), Type.atom("enoent")]);

      let caught;

      try {
        Interpreter.raiseBifError(
          "badarg",
          "os",
          "cmd",
          args,
          "erl_kernel_errors",
          cause,
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.stacktrace[0].errorInfo,
        Type.map([
          [Type.atom("module"), Type.atom("erl_kernel_errors")],
          [Type.atom("cause"), cause],
        ]),
      );

      assert.equal(
        boxedErrorMessage(caught),
        "(ArgumentError) errors were found at the given arguments: no such file or directory (enoent)",
      );
    });

    it("omits error_info when the format module is null", () => {
      const args = [Type.atom("a"), Type.list()];

      let caught;

      try {
        Interpreter.raiseBifError("badarg", "erlang", "++", args, null);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "erlang",
          function: "++",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);

      assert.equal(boxedErrorMessage(caught), "(ArgumentError) argument error");
    });

    describe("from a private port", () => {
      const buildFrame = (module, functionName, arity) => ({
        module,
        function: functionName,
        arityOrArgs: arity,
        file: null,
        line: null,
        errorInfo: null,
      });

      const args = [Type.atom("a"), Type.atom("b")];
      const callerFrame = buildFrame("my_module", "my_fun", 1);

      // Raises as my_port:my_port_fun/2 with the given frames on the stack, outermost first, and
      // returns the frames under the raising one.
      const outerFrames = (...frames) => {
        frames.forEach((frame) => CallStack.push(frame));

        try {
          Interpreter.raiseBifError("badarg", "my_port", "my_port_fun", args);
        } catch (error) {
          assert.equal(error.stacktrace[0].function, "my_port_fun");
          assert.deepStrictEqual(
            error.stacktrace[0].arityOrArgs,
            Type.list(args),
          );

          return error.stacktrace.slice(1);
        }

        assert.fail("nothing was raised");
      };

      it("drops the frame of the function it raises for", () => {
        const result = outerFrames(
          callerFrame,
          buildFrame("my_port", "my_port_fun", 2),
          buildFrame("my_port", "_my_private_fun", 3),
        );

        assert.deepStrictEqual(result, [callerFrame]);
      });

      it("drops only one frame of the function it raises for", () => {
        const recursiveFrame = buildFrame("my_port", "my_port_fun", 2);

        const result = outerFrames(
          callerFrame,
          recursiveFrame,
          buildFrame("my_port", "my_port_fun", 2),
          buildFrame("my_port", "_my_private_fun", 3),
        );

        assert.deepStrictEqual(result, [recursiveFrame, callerFrame]);
      });

      it("keeps the frame of another function", () => {
        for (const frame of [
          buildFrame("my_port", "my_other_fun", 2),
          buildFrame("my_port", "my_port_fun", 1),
          buildFrame("my_other_port", "my_port_fun", 2),
        ]) {
          CallStack.reset();

          const result = outerFrames(
            callerFrame,
            frame,
            buildFrame("my_port", "_my_private_fun", 3),
          );

          assert.deepStrictEqual(result, [frame, callerFrame]);
        }
      });

      it("keeps the frame when the raising port is public or of another module", () => {
        for (const ownFrame of [
          buildFrame("my_port", "my_port_fun", 2),
          buildFrame("my_other_port", "_my_private_fun", 3),
        ]) {
          CallStack.reset();
          const frame = buildFrame("my_port", "my_port_fun", 2);
          const result = outerFrames(callerFrame, frame, ownFrame);

          assert.deepStrictEqual(result, [frame, callerFrame]);
        }
      });
    });
  });

  describe("raiseBitstringConstructionError()", () => {
    beforeEach(() => {
      CallStack.reset();
    });

    it("decorates the enclosing function's frame with the error_info", () => {
      const enclosingFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      CallStack.push(enclosingFrame);

      let caught;

      try {
        Interpreter.raiseBitstringConstructionError(
          1,
          "binary",
          "type",
          Type.integer(170),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          ...enclosingFrame,
          errorInfo: Type.map([
            [
              Type.atom("cause"),
              Type.tuple([
                Type.integer(1),
                Type.atom("binary"),
                Type.atom("type"),
                Type.integer(170),
              ]),
            ],
            [Type.atom("function"), Type.atom("format_bs_fail")],
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    it("leaves the frame on the call stack undecorated", () => {
      const enclosingFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      CallStack.push(enclosingFrame);

      try {
        Interpreter.raiseBitstringConstructionError(
          1,
          "binary",
          "type",
          Type.integer(170),
        );
      } catch {
        // The decoration must not leak into later traces taken through the
        // same frame.
      }

      assert.isNull(CallStack.peek().errorInfo);
    });

    it("the error_info stands alone when frame tracking is disabled", () => {
      let caught;

      try {
        Interpreter.raiseBitstringConstructionError(
          1,
          "binary",
          "type",
          Type.integer(170),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: null,
          function: null,
          arityOrArgs: 0,
          file: null,
          line: null,
          errorInfo: Type.map([
            [
              Type.atom("cause"),
              Type.tuple([
                Type.integer(1),
                Type.atom("binary"),
                Type.atom("type"),
                Type.integer(170),
              ]),
            ],
            [Type.atom("function"), Type.atom("format_bs_fail")],
            [Type.atom("module"), Type.atom("erl_erts_errors")],
          ]),
        },
      ]);
    });

    it("derives the message against the decorated frame", () => {
      let caught;

      try {
        Interpreter.raiseBitstringConstructionError(
          2,
          "float",
          "invalid",
          Type.integer(24),
        );
      } catch (e) {
        caught = e;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("badarg"));

      assert.equal(
        boxedErrorMessage(caught),
        "(ArgumentError) construction of binary failed: segment 2 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 24",
      );
    });

    it("raises the given reason", () => {
      let caught;

      try {
        Interpreter.raiseBitstringConstructionError(
          1,
          "integer",
          "size",
          Type.integer(1n << 59n),
          "system_limit",
        );
      } catch (e) {
        caught = e;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("system_limit"));

      assert.equal(
        boxedErrorMessage(caught),
        "(SystemLimitError) construction of binary failed: segment 1 of type 'integer': the size 576460752303423488 is too large",
      );
    });
  });

  it("raiseCaseClauseError()", () => {
    const term = Type.atom("abc");
    const callable = () => Interpreter.raiseCaseClauseError(term);

    assertRaisedReason(callable, Type.tuple([Type.atom("case_clause"), term]));
    assertBoxedError(
      callable,
      "CaseClauseError",
      buildCaseClauseErrorMsg(term),
    );
  });

  it("raiseError()", () => {
    assertBoxedError(
      () => Interpreter.raiseError("Aaa.Bbb", "abc"),
      "Aaa.Bbb",
      "abc",
    );
  });

  describe("raiseFramelessError()", () => {
    beforeEach(() => {
      CallStack.reset();
    });

    it("drops the function's own frame and attributes the error to the caller", () => {
      const callerFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "maps",
        function: "get",
        arityOrArgs: 3,
        file: null,
        line: null,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      let caught;

      try {
        Interpreter.raiseFramelessError(["badmap", Type.atom("b")]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [callerFrame]);

      assert.equal(
        boxedErrorMessage(caught),
        "(BadMapError) expected a map, got:\n\n    :b\n",
      );
    });

    it("raises with an empty trace when frame tracking is disabled", () => {
      let caught;

      try {
        Interpreter.raiseFramelessError(["badmap", Type.atom("b")]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, []);

      assert.equal(
        boxedErrorMessage(caught),
        "(BadMapError) expected a map, got:\n\n    :b\n",
      );
    });
  });

  describe("raiseFromCaller()", () => {
    const buildFrame = (module, functionName, hidden = false) => ({
      module,
      function: functionName,
      arityOrArgs: 1,
      file: null,
      line: null,
      errorInfo: null,
      hidden,
    });

    const raise = (kind, value) => {
      try {
        Interpreter.raiseFromCaller(kind, value);
      } catch (error) {
        return error;
      }

      assert.fail("nothing was raised");
    };

    beforeEach(() => {
      CallStack.reset();
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("raises the value with the given kind", () => {
      for (const kind of ["exit", "throw"]) {
        const error = raise(kind, Type.atom("my_value"));

        assert.instanceOf(error, HologramBoxedError);
        assert.deepStrictEqual(error.kind, Type.atom(kind));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(error.value, Type.atom("my_value"));
      }
    });

    it("leaves out the function's own frames", () => {
      const callerFrame = buildFrame("my_module", "my_fun");

      CallStack.push(callerFrame);
      CallStack.push(buildFrame("erlang", "exit"));

      const error = raise("exit", Type.atom("my_reason"));

      assert.deepStrictEqual(error.stacktrace, [callerFrame]);
      assert.include(error.message, "my_module.my_fun/1");
      assert.notInclude(error.message, "erlang.exit/1");
    });

    it("leaves a caller that a tail call hid out of the trace", () => {
      const outerFrame = buildFrame("my_module", "my_outer_fun");
      const callerFrame = buildFrame("my_module", "my_fun", true);

      CallStack.push(outerFrame);
      CallStack.push(callerFrame);
      CallStack.push(buildFrame("erlang", "throw"));

      const error = raise("throw", Type.atom("my_value"));

      assert.deepStrictEqual(error.stacktrace, [outerFrame]);
      assert.isTrue(callerFrame.hidden);
    });

    it("raises with an empty trace when no frame is being tracked", () => {
      assert.deepStrictEqual(
        raise("exit", Type.atom("my_reason")).stacktrace,
        [],
      );
    });
  });

  describe("raiseFunCallError()", () => {
    const buildFrame = (functionName) => ({
      module: "my_module",
      moduleIsAtom: true,
      function: functionName,
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 7,
      errorInfo: null,
      hidden: false,
    });

    const raise = (fun, args) => {
      try {
        Interpreter.raiseFunCallError(fun, args);
      } catch (error) {
        return error;
      }

      assert.fail("nothing was raised");
    };

    afterEach(() => {
      CallStack.reset();
    });

    it("raises badfun for a term that isn't a fun", () => {
      const term = Type.atom("foo");

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        raise(term, [Type.integer(1)]).value,
        Type.tuple([Type.atom("badfun"), term]),
      );
    });

    it("raises badfun for a fun of the arity of the args", () => {
      const fun = compiledFunFixture();

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        raise(fun, [Type.integer(1)]).value,
        Type.tuple([Type.atom("badfun"), fun]),
      );
    });

    it("raises badarity for a fun of another arity", () => {
      const fun = compiledFunFixture();
      const args = [Type.integer(1), Type.integer(2)];

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        raise(fun, args).value,
        Type.tuple([Type.atom("badarity"), Type.tuple([fun, Type.list(args)])]),
      );
    });

    it("keeps every frame", () => {
      CallStack.push(buildFrame("my_outer_fun"));
      CallStack.push(buildFrame("my_fun"));

      assert.deepStrictEqual(
        raise(Type.atom("foo"), []).stacktrace.map((frame) => frame.function),
        ["my_fun", "my_outer_fun"],
      );
    });

    it("raises with no frames when the stack is empty", () => {
      assert.deepStrictEqual(raise(Type.atom("foo"), []).stacktrace, []);
    });
  });

  describe("raiseFunctionClause()", () => {
    const args = [Type.atom("a"), Type.atom("b")];

    const raisingFrame = {
      module: "Elixir.MyModule",
      moduleIsAtom: true,
      function: "my_fun",
      arityOrArgs: Type.list(args),
      file: "lib/my_module.ex",
      line: 7,
      errorInfo: null,
    };

    beforeEach(() => {
      CallStack.reset();
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("replaces the function's own frame with one holding the args and the head line", () => {
      const callerFrame = {
        module: "lists",
        function: "map",
        arityOrArgs: 2,
        file: "lists.erl",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "Elixir.MyModule",
        function: "my_fun",
        arityOrArgs: 2,
        file: "lib/my_module.ex",
        line: 9,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      let caught;

      try {
        Interpreter.raiseFunctionClause(
          "Elixir.MyModule",
          "my_fun",
          args,
          "lib/my_module.ex",
          7,
        );
      } catch (error) {
        caught = error;
      }

      assert.deepStrictEqual(caught.kind, Type.atom("error"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("function_clause"));
      assert.deepStrictEqual(caught.stacktrace, [raisingFrame, callerFrame]);
    });

    it("blames the error with the args", () => {
      let caught;

      try {
        Interpreter.raiseFunctionClause(
          "Elixir.MyModule",
          "my_fun",
          args,
          "lib/my_module.ex",
          7,
        );
      } catch (error) {
        caught = error;
      }

      assert.equal(
        boxedErrorMessage(caught),
        "(FunctionClauseError) no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    :a\n\n    # 2\n    :b\n",
      );
    });

    it("gives a trace of the raising frame alone when no frame is tracked", () => {
      let caught;

      try {
        Interpreter.raiseFunctionClause(
          "Elixir.MyModule",
          "my_fun",
          args,
          "lib/my_module.ex",
          7,
        );
      } catch (error) {
        caught = error;
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("function_clause"));
      assert.deepStrictEqual(caught.stacktrace, [raisingFrame]);
    });

    it("has no file or line when they aren't given", () => {
      let caught;

      try {
        Interpreter.raiseFunctionClause("Elixir.MyModule", "my_fun", args);
      } catch (error) {
        caught = error;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...raisingFrame, file: null, line: null},
      ]);
    });
  });

  describe("raiseFunctionClauseError()", () => {
    // The struct rescue gets, which leaves the args, the clauses and the kind
    // to blame/2.
    const functionClauseErrorStruct = (module, functionName, arity) =>
      Type.struct("FunctionClauseError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("args"), Type.nil()],
        [Type.atom("arity"), Type.integer(arity)],
        [Type.atom("clauses"), Type.nil()],
        [Type.atom("function"), Type.atom(functionName)],
        [Type.atom("kind"), Type.nil()],
        [Type.atom("module"), Type.atom(module)],
      ]);

    beforeEach(() => {
      CallStack.reset();
    });

    it("keeps the caller of a function with a name like a private port's that calls itself", () => {
      const frame = {
        module: "MyModule",
        function: "_my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      CallStack.push(frame);
      CallStack.push({...frame});

      let caught;

      try {
        Interpreter.raiseFunctionClauseError("MyModule", "_my_fun", 1, [
          Type.atom("a"),
        ]);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 2);
      assert.equal(caught.stacktrace[1], frame);
    });

    it("replaces the function's own frame with an args-bearing raising frame", () => {
      const callerFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "sets",
        function: "filter",
        arityOrArgs: 2,
        file: null,
        line: null,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      const args = [Type.atom("a"), Type.atom("b")];

      let caught;

      try {
        Interpreter.raiseFunctionClauseError("sets", "filter", 2, args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "sets",
          function: "filter",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: null,
        },
        callerFrame,
      ]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("function_clause"));

      assert.deepStrictEqual(
        caught.struct,
        functionClauseErrorStruct("sets", "filter", 2),
      );

      assert.equal(
        boxedErrorMessage(caught),
        "(FunctionClauseError) no function clause matching in :sets.filter/2\n\nThe following arguments were given to :sets.filter/2:\n\n    # 1\n    :a\n\n    # 2\n    :b\n",
      );
    });

    it("keeps the file and line of the function's own frame", () => {
      CallStack.push({
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      });

      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseFunctionClauseError("MyModule", "my_fun", 1, args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "MyModule",
          function: "my_fun",
          arityOrArgs: Type.list(args),
          file: "lib/my_module.ex",
          line: 11,
          errorInfo: null,
        },
      ]);
    });

    it("keeps a frame of the calling function under the raising frame", () => {
      const callerFrame = {
        module: "MyModule",
        function: "my_fun",
        arityOrArgs: 1,
        file: "lib/my_module.ex",
        line: 11,
        errorInfo: null,
      };

      const ownFrame = {
        module: "MyPort",
        function: "my_port_fun",
        arityOrArgs: 1,
        file: null,
        line: null,
        errorInfo: null,
      };

      CallStack.push(callerFrame);
      CallStack.push(ownFrame);

      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseFunctionClauseError(
          "MyPort",
          "my_raising_fun",
          1,
          args,
          {function: "my_helper", arityOrArgs: 2},
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "MyPort",
          function: "my_raising_fun",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: null,
        },
        {...ownFrame, function: "my_helper", arityOrArgs: 2},
        callerFrame,
      ]);

      // The frame on the live call stack stays as it was.
      assert.equal(ownFrame.function, "my_port_fun");
    });

    it("the raising frame stands alone when the calling function is given and frame tracking is disabled", () => {
      const args = [Type.atom("a")];

      let caught;

      try {
        Interpreter.raiseFunctionClauseError(
          "MyPort",
          "my_raising_fun",
          1,
          args,
          {function: "my_helper", arityOrArgs: 2},
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "MyPort",
          function: "my_raising_fun",
          arityOrArgs: Type.list(args),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("carries the bare arity when args are not given", () => {
      let caught;

      try {
        Interpreter.raiseFunctionClauseError("sets", "fold", 3);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "sets",
          function: "fold",
          arityOrArgs: 3,
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("function_clause"));

      assert.deepStrictEqual(
        caught.struct,
        functionClauseErrorStruct("sets", "fold", 3),
      );

      assert.equal(
        boxedErrorMessage(caught),
        "(FunctionClauseError) no function clause matching in :sets.fold/3",
      );
    });

    it("blames the args again when the rescued struct is raised again with its stacktrace", () => {
      const args = [Type.atom("a"), Type.atom("b")];

      let caught;

      try {
        Interpreter.raiseFunctionClauseError("sets", "filter", 2, args);
      } catch (e) {
        caught = e;
      }

      let reraised;

      try {
        Erlang["raise/3"](
          Type.atom("error"),
          caught.struct,
          Interpreter.boxStacktrace(caught),
        );
      } catch (e) {
        reraised = e;
      }

      assert.equal(boxedErrorMessage(reraised), boxedErrorMessage(caught));
    });

    describe("with registered clause heads", () => {
      const blamedNode = (match, source) =>
        Type.map([
          [Type.atom("match?"), Type.boolean(match)],
          [Type.atom("source"), Type.bitstring(source)],
        ]);

      // def my_fun(x, y) when is_integer(x) and x + 1 > y
      const defineClauseHeads = (blame = true) => {
        const clauseHead = {
          params: (_context) => [
            Type.variablePattern("x"),
            Type.variablePattern("y"),
          ],
          guards: [],
        };

        if (blame) {
          clauseHead.blame = {
            params: ["x", "y"],
            guards: [
              {
                operator: "and",
                operands: [
                  {
                    source: "is_integer(x)",
                    test: (context) => Erlang["is_integer/1"](context.vars.x),
                  },
                  {
                    source: "x + 1 > y",
                    test: (context) =>
                      Erlang[">/2"](
                        Erlang["+/2"](context.vars.x, Type.integer(1)),
                        context.vars.y,
                      ),
                  },
                ],
              },
            ],
          };
        }

        Interpreter.defineFunctionClauseHeads(
          "MyBlamedModule",
          "my_fun",
          2,
          "public",
          [clauseHead],
        );
      };

      // The leaf of a guard that compares x with the given integer
      const equals = (value) => ({
        source: `x === ${value}`,
        test: (context) => Erlang["=:=/2"](context.vars.x, Type.integer(value)),
      });

      // The blamed guards of def my_fun(x) with the given guards, called with the given x
      const blamedGuards = (guards, x) => {
        const error = raisedError(guards, x);
        const clauses = Type.mapGet(error.blamedStruct, Type.atom("clauses"));

        return Type.tupleGet(Type.listHead(clauses), 1);
      };

      // The blamed params and guards of a function with the given clause head, called with the given
      // args
      const blamedClause = (params, blame, args) => {
        Interpreter.defineFunctionClauseHeads(
          "MyBlamedModule",
          "my_fun",
          args.length,
          "public",
          [{params: (_context) => params, guards: [], blame: blame}],
        );

        let caught;

        try {
          Interpreter.raiseFunctionClauseError(
            "MyBlamedModule",
            "my_fun",
            args.length,
            args,
          );
        } catch (error) {
          caught = error;
        }

        return Type.listHead(
          Type.mapGet(caught.blamedStruct, Type.atom("clauses")),
        );
      };

      // The error def my_fun(x) with the given guards raises when called with the given x
      const raisedError = (guards, x) => {
        Interpreter.defineFunctionClauseHeads(
          "MyChainModule",
          "my_fun",
          1,
          "public",
          [
            {
              params: (_context) => [Type.variablePattern("x")],
              guards: [],
              blame: {params: ["x"], guards: guards},
            },
          ],
        );

        try {
          Interpreter.raiseFunctionClauseError("MyChainModule", "my_fun", 1, [
            x,
          ]);
        } catch (error) {
          return error;
        }
      };

      it("keeps a chain nested in an operand as a chain", () => {
        // def my_fun(x) when is_integer(x) and (x === 1 or x === 2 or x === 3)
        const guards = [
          {
            operator: "and",
            operands: [
              {
                source: "is_integer(x)",
                test: (context) => Erlang["is_integer/1"](context.vars.x),
              },
              {operator: "or", operands: [equals(1), equals(2), equals(3)]},
            ],
          },
        ];

        assert.deepStrictEqual(
          blamedGuards(guards, Type.integer(2)),
          Type.list([
            Type.tuple([
              Type.atom("and"),
              Type.list([
                blamedNode(true, "is_integer(x)"),
                Type.tuple([
                  Type.atom("or"),
                  Type.list([
                    blamedNode(false, "x === 1"),
                    blamedNode(true, "x === 2"),
                    blamedNode(false, "x === 3"),
                  ]),
                ]),
              ]),
            ]),
          ]),
        );
      });

      it("keeps three operands side by side", () => {
        // def my_fun(x) when x === 1 or x === 2 or x === 3
        const guards = [
          {operator: "or", operands: [equals(1), equals(2), equals(3)]},
        ];

        assert.deepStrictEqual(
          blamedGuards(guards, Type.integer(2)),
          Type.list([
            Type.tuple([
              Type.atom("or"),
              Type.list([
                blamedNode(false, "x === 1"),
                blamedNode(true, "x === 2"),
                blamedNode(false, "x === 3"),
              ]),
            ]),
          ]),
        );
      });

      it("keeps two operands side by side", () => {
        // def my_fun(x) when x === 1 or x === 2
        const guards = [{operator: "or", operands: [equals(1), equals(2)]}];

        assert.deepStrictEqual(
          blamedGuards(guards, Type.integer(2)),
          Type.list([
            Type.tuple([
              Type.atom("or"),
              Type.list([
                blamedNode(false, "x === 1"),
                blamedNode(true, "x === 2"),
              ]),
            ]),
          ]),
        );
      });

      it("marks the parts of the clause head that didn't match", () => {
        defineClauseHeads();

        const args = [Type.integer(1), Type.integer(9)];

        let caught;

        try {
          Interpreter.raiseFunctionClauseError(
            "MyBlamedModule",
            "my_fun",
            2,
            args,
          );
        } catch (e) {
          caught = e;
        }

        const clauses = Type.mapGet(caught.blamedStruct, Type.atom("clauses"));

        assert.deepStrictEqual(
          clauses,
          Type.list([
            Type.tuple([
              Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
              Type.list([
                Type.tuple([
                  Type.atom("and"),
                  Type.list([
                    blamedNode(true, "is_integer(x)"),
                    blamedNode(false, "x + 1 > y"),
                  ]),
                ]),
              ]),
            ]),
          ]),
        );

        assert.deepStrictEqual(
          Type.mapGet(caught.blamedStruct, Type.atom("kind")),
          Type.atom("def"),
        );
      });

      it("finds the heads again when the caught error is raised again", () => {
        // defp my_fun(1)
        Interpreter.defineFunctionClauseHeads(
          "MyReraisedModule",
          "my_fun",
          1,
          "private",
          [
            {
              params: (_context) => [Type.integer(1)],
              guards: [],
              blame: {params: ["1"], guards: []},
            },
          ],
        );

        let caught;

        try {
          Interpreter.raiseFunctionClauseError(
            "MyReraisedModule",
            "my_fun",
            1,
            [Type.integer(2)],
          );
        } catch (e) {
          caught = e;
        }

        const expectedMessage =
          "(FunctionClauseError) no function clause matching in MyReraisedModule.my_fun/1\n\nThe following arguments were given to MyReraisedModule.my_fun/1:\n\n    # 1\n    2\n\nAttempted function clauses (showing 1 out of 1):\n\n    defp my_fun(-1-)\n";

        assert.equal(boxedErrorMessage(caught), expectedMessage);

        let reraised;

        try {
          Erlang["raise/3"](
            Type.atom("error"),
            Type.atom("function_clause"),
            Interpreter.boxStacktrace(caught),
          );
        } catch (e) {
          reraised = e;
        }

        assert.equal(boxedErrorMessage(reraised), expectedMessage);
      });

      it("raises a FunctionClauseError with its attempted clause for a guard of 5,000 operands", () => {
        // def my_fun(x) when x === 0 or x === 1 or ... or x === 4999
        const operands = Array.from({length: 5000}, (_value, i) => equals(i));
        const guards = [{operator: "or", operands: operands}];

        const expectedGuard = operands
          .map((operand) => `-${operand.source}-`)
          .join(" or ");

        assert.equal(
          boxedErrorMessage(raisedError(guards, Type.integer(-1))),
          `(FunctionClauseError) no function clause matching in MyChainModule.my_fun/1\n\nThe following arguments were given to MyChainModule.my_fun/1:\n\n    # 1\n    -1\n\nAttempted function clauses (showing 1 out of 1):\n\n    def my_fun(x) when ${expectedGuard}\n`,
        );
      });

      it("compares a variable used in two params across them", () => {
        // def my_fun(x, x)
        const params = [Type.variablePattern("x"), Type.variablePattern("x")];
        const blame = {params: ["x", "x"], guards: []};

        assert.deepStrictEqual(
          blamedClause(params, blame, [Type.integer(1), Type.integer(2)]),
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(false, "x")]),
            Type.list(),
          ]),
        );
      });

      it("drops what a param bound before it failed to match", () => {
        // def my_fun({x, 1}, y) when x > 0
        const params = [
          Type.tuple([Type.variablePattern("x"), Type.integer(1)]),
          Type.variablePattern("y"),
        ];

        const blame = {
          params: ["{x, 1}", "y"],
          guards: [
            {
              source: "x > 0",
              test: (context) => Erlang[">/2"](context.vars.x, Type.integer(0)),
            },
          ],
        };

        const args = [
          Type.tuple([Type.integer(5), Type.integer(2)]),
          Type.integer(3),
        ];

        assert.deepStrictEqual(
          blamedClause(params, blame, args),
          Type.tuple([
            Type.list([blamedNode(false, "{x, 1}"), blamedNode(true, "y")]),
            Type.list([blamedNode(false, "x > 0")]),
          ]),
        );
      });

      it("keeps what a param binds after one that failed to match", () => {
        // def my_fun(x, {y, 1}, y) when x === 1 and y === 3
        const params = [
          Type.variablePattern("x"),
          Type.tuple([Type.variablePattern("y"), Type.integer(1)]),
          Type.variablePattern("y"),
        ];

        const blame = {
          params: ["x", "{y, 1}", "y"],
          guards: [
            {
              operator: "and",
              operands: [
                equals(1),
                {
                  source: "y === 3",
                  test: (context) =>
                    Erlang["=:=/2"](context.vars.y, Type.integer(3)),
                },
              ],
            },
          ],
        };

        const args = [
          Type.integer(1),
          Type.tuple([Type.integer(2), Type.integer(2)]),
          Type.integer(3),
        ];

        assert.deepStrictEqual(
          blamedClause(params, blame, args),
          Type.tuple([
            Type.list([
              blamedNode(true, "x"),
              blamedNode(false, "{y, 1}"),
              blamedNode(true, "y"),
            ]),
            Type.list([
              Type.tuple([
                Type.atom("and"),
                Type.list([
                  blamedNode(true, "x === 1"),
                  blamedNode(true, "y === 3"),
                ]),
              ]),
            ]),
          ]),
        );
      });

      it("treats a guard that reads a variable no param bound as one that didn't hold", () => {
        // def my_fun({x}) when x > 1000
        const params = [Type.tuple([Type.variablePattern("x")])];

        const blame = {
          params: ["{x}"],
          guards: [
            {
              source: "x > 1000",
              test: (context) =>
                Erlang[">/2"](context.vars.x, Type.integer(1000)),
            },
          ],
        };

        assert.deepStrictEqual(
          blamedClause(params, blame, [Type.integer(1)]),
          Type.tuple([
            Type.list([blamedNode(false, "{x}")]),
            Type.list([blamedNode(false, "x > 1000")]),
          ]),
        );
      });

      it("keeps the function clause error when a segment size raises", () => {
        // def my_fun(<<n, x::binary-size(div(1, n))>>)
        const source = "<<n, x::binary-size(div(1, n))>>";

        const params = [
          Type.bitstringPattern([
            Type.bitstringSegment(Type.variablePattern("n"), {type: "integer"}),
            Type.bitstringSegment(Type.variablePattern("x"), {
              type: "binary",
              size: (context) =>
                Erlang["div/2"](Type.integer(1), context.vars.n),
            }),
          ]),
        ];

        const args = [Bitstring.fromBytes([0, 1])];

        // Fails when the raised error has no blamed struct
        assert.deepStrictEqual(
          blamedClause(params, {params: [source], guards: []}, args),
          Type.tuple([Type.list([blamedNode(false, source)]), Type.list()]),
        );
      });

      it("treats a guard that raises as one that didn't hold", () => {
        defineClauseHeads();

        const args = [Type.atom("abc"), Type.integer(9)];

        let caught;

        try {
          Interpreter.raiseFunctionClauseError(
            "MyBlamedModule",
            "my_fun",
            2,
            args,
          );
        } catch (e) {
          caught = e;
        }

        const clauses = Type.mapGet(caught.blamedStruct, Type.atom("clauses"));
        const guard = Type.listHead(Type.tupleGet(Type.listHead(clauses), 1));

        assert.deepStrictEqual(
          guard,
          Type.tuple([
            Type.atom("and"),
            Type.list([
              blamedNode(false, "is_integer(x)"),
              blamedNode(false, "x + 1 > y"),
            ]),
          ]),
        );
      });

      it("leaves the clauses out when one of the heads carries no rendered sources", () => {
        // def my_fun(1)
        const clauseHead = {
          params: (_context) => [Type.integer(1)],
          guards: [],
        };

        const blamedClauseHead = {
          ...clauseHead,
          blame: {params: ["1"], guards: []},
        };

        for (const clauseHeads of [
          [blamedClauseHead, clauseHead],
          [clauseHead, blamedClauseHead],
        ]) {
          Interpreter.defineFunctionClauseHeads(
            "MyBlamedModule",
            "my_fun",
            1,
            "public",
            clauseHeads,
          );

          let caught;

          try {
            Interpreter.raiseFunctionClauseError(
              "MyBlamedModule",
              "my_fun",
              1,
              [Type.integer(2)],
            );
          } catch (e) {
            caught = e;
          }

          assert.deepStrictEqual(
            Type.mapGet(caught.blamedStruct, Type.atom("clauses")),
            Type.nil(),
          );
        }
      });

      it("leaves the clauses out when the heads carry no rendered sources", () => {
        defineClauseHeads(false);

        let caught;

        try {
          Interpreter.raiseFunctionClauseError("MyBlamedModule", "my_fun", 2, [
            Type.integer(1),
            Type.integer(9),
          ]);
        } catch (e) {
          caught = e;
        }

        assert.deepStrictEqual(
          Type.mapGet(caught.blamedStruct, Type.atom("clauses")),
          Type.nil(),
        );

        assert.deepStrictEqual(
          Type.mapGet(caught.blamedStruct, Type.atom("kind")),
          Type.nil(),
        );
      });
    });
  });

  it("raiseMatchError()", () => {
    const term = Type.atom("abc");
    const callable = () => Interpreter.raiseMatchError(term);

    assertRaisedReason(callable, Type.tuple([Type.atom("badmatch"), term]));
    assertBoxedError(callable, "MatchError", buildMatchErrorMsg(term));
  });

  it("raiseMissingFunctionError()", () => {
    let caught;

    try {
      Interpreter.raiseMissingFunctionError(
        Type.atom("my_module"),
        "my_fun",
        2,
        "my message",
      );
    } catch (error) {
      caught = error;
    }

    assert.deepStrictEqual(
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      caught.value,
      Type.struct("UndefinedFunctionError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("arity"), Type.integer(2)],
        [Type.atom("function"), Type.atom("my_fun")],
        [Type.atom("message"), Type.bitstring("my message")],
        [Type.atom("module"), Type.atom("my_module")],
        [Type.atom("reason"), Type.atom("function not exported")],
      ]),
    );

    assert.equal(
      boxedErrorMessage(caught),
      "(UndefinedFunctionError) my message",
    );
  });

  it("raiseMisuseError()", () => {
    assertBoxedError(
      () => Interpreter.raiseMisuseError("abc"),
      "Hologram.MisuseError",
      "abc",
    );
  });

  describe("raiseNotYetPortedError()", () => {
    const instructions =
      `  * Check implementation status: https://hologram.page/reference/client-runtime\n` +
      `  * If the function is not marked 'in progress' and is critical for your project, you may request it here: https://github.com/bartblast/hologram/issues`;

    it("throws an error with instructions", () => {
      assert.throw(
        () => Interpreter.raiseNotYetPortedError("aaa_bbb", "my_fun", 2),
        HologramInterpreterError,
        `Function :aaa_bbb.my_fun/2 is not yet ported.\n${instructions}`,
      );
    });

    it("names the case that isn't ported", () => {
      assert.throw(
        () =>
          Interpreter.raiseNotYetPortedError(
            "aaa_bbb",
            "my_fun",
            2,
            "the :a option",
          ),
        HologramInterpreterError,
        `Function :aaa_bbb.my_fun/2 is not yet ported for the :a option.\n${instructions}`,
      );
    });
  });

  describe("raiseReceiveWouldWait()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("throws, keeps the messages and makes the next receive start at the first one", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Interpreter.receiveNext();
      Interpreter.receiveNext();

      assert.throw(
        () => Interpreter.raiseReceiveWouldWait(),
        HologramInterpreterError,
        "receive has no matching message and would have to wait, which compiled code can't do yet",
      );

      assert.strictEqual(Interpreter.receivePeek(), message1);

      Interpreter.receiveRemove();
      assert.strictEqual(Interpreter.receivePeek(), message2);

      Interpreter.receiveRemove();
      assert.isUndefined(Interpreter.receivePeek());
    });
  });

  it("raiseServerOnlyCallError()", () => {
    let caught;

    try {
      Interpreter.raiseServerOnlyCallError(
        Type.alias("Hologram.DB"),
        "sql!",
        [Type.bitstring("select $1"), Type.list([Type.integer(1)])],
        "String.Chars.Aaa.Bbb.to_string/1",
      );
    } catch (e) {
      caught = e;
    }

    const message =
      "String.Chars.Aaa.Bbb.to_string/1 calls Hologram.DB.sql!/2, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action.";

    assert.deepStrictEqual(
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      caught.value,
      Type.struct("UndefinedFunctionError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("arity"), Type.integer(2)],
        [Type.atom("function"), Type.atom("sql!")],
        [Type.atom("message"), Type.bitstring(message)],
        [Type.atom("module"), Type.alias("Hologram.DB")],
        [Type.atom("reason"), Type.atom("function not exported")],
      ]),
    );

    assert.equal(
      boxedErrorMessage(caught),
      `(UndefinedFunctionError) ${message}`,
    );
  });

  describe("raiseUndefinedFunctionError()", () => {
    const callerFrame = {
      module: "my_caller",
      function: "my_caller_fun",
      arityOrArgs: 0,
      file: "my_caller.erl",
      line: 3,
      errorInfo: null,
    };

    const args = [Type.integer(1), Type.integer(2)];

    const raised = (module, functionName, functionArgs = args) => {
      try {
        Interpreter.raiseUndefinedFunctionError(
          module,
          functionName,
          functionArgs,
        );
      } catch (thrown) {
        return thrown;
      }

      assert.fail("nothing was raised");
    };

    const reflectionHint =
      "A reflection function (__changeset__/0, __schema__/1, __schema__/2) that client code calls on a module it does not name, such as mod.__changeset__(), is bundled only for the types the page can see; a call through apply/3 with a function name known only at runtime is not detected.";

    const structHint =
      "The browser has an entity type's __struct__ functions from the data model, and loads another struct type's when a struct of the type or the type's module reaches it from the server, or when the page's client code names the type. It loads none for a module that client code builds from a string.";

    const moduleInfoHints = [
      "A module's module_info/0 is bundled only when client code names the module in the call, such as MyModule.module_info().",
      "A module's module_info/1 is bundled only when client code names the module in the call, such as MyModule.module_info(:exports) or MyModule.__info__(:attributes).",
    ];

    beforeEach(() => {
      Interpreter.maybeInitModuleProxy("Aaa.Bbb", "Elixir_Aaa_Bbb");
      delete globalThis.Elixir_MyModule;
      delete globalThis.Elixir_Ccc_Ddd;
      CallStack.reset();
    });

    afterEach(() => CallStack.reset());

    it("raises the raw undef reason", () => {
      const error = raised(Type.alias("Aaa.Bbb"), "my_fun");

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, Type.atom("undef"));
    });

    it("puts the missing function's frame with the args in front of its caller's", () => {
      CallStack.push(callerFrame);

      const error = raised(Type.alias("Aaa.Bbb"), "my_fun");

      assert.deepStrictEqual(
        Interpreter.boxStacktrace(error),
        Type.list([
          Type.tuple([
            Type.alias("Aaa.Bbb"),
            Type.atom("my_fun"),
            Type.list(args),
            Type.list(),
          ]),
          Type.tuple([
            Type.atom("my_caller"),
            Type.atom("my_caller_fun"),
            Type.integer(0),
            Type.list([
              Type.tuple([Type.atom("file"), Type.charlist("my_caller.erl")]),
              Type.tuple([Type.atom("line"), Type.integer(3)]),
            ]),
          ]),
        ]),
      );
    });

    it("normalizes to the missing function's struct with no reason", () => {
      const error = raised(Type.alias("Aaa.Bbb"), "my_fun");

      assert.deepStrictEqual(
        error.struct,
        Type.struct("UndefinedFunctionError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("arity"), Type.integer(2)],
          [Type.atom("function"), Type.atom("my_fun")],
          [Type.atom("message"), Type.nil()],
          [Type.atom("module"), Type.alias("Aaa.Bbb")],
          [Type.atom("reason"), Type.nil()],
        ]),
      );
    });

    it("the module is available but doesn't export the function", () => {
      assertBoxedError(
        () =>
          Interpreter.raiseUndefinedFunctionError(
            Type.alias("Aaa.Bbb"),
            "my_fun",
            args,
          ),
        "UndefinedFunctionError",
        "function Aaa.Bbb.my_fun/2 is undefined or private",
      );
    });

    it("the module is not available", () => {
      assertBoxedError(
        () =>
          Interpreter.raiseUndefinedFunctionError(
            Type.alias("MyModule"),
            "my_fun",
            args,
          ),
        "UndefinedFunctionError",
        "function MyModule.my_fun/2 is undefined (module MyModule is not available). Make sure the module name is correct and has been specified in full (or that an alias has been defined)",
      );
    });

    it("adds a hint to the struct and the blamed message when the function is a reflection function", () => {
      const message = `function Aaa.Bbb.__changeset__/0 is undefined or private. ${reflectionHint}`;
      const error = raised(Type.alias("Aaa.Bbb"), "__changeset__", []);

      assert.deepStrictEqual(
        Type.mapGet(error.struct, Type.atom("message")),
        Type.bitstring(message),
      );

      assert.equal(
        boxedErrorMessage(error),
        `(UndefinedFunctionError) ${message}`,
      );
    });

    it("adds a hint of its own when the function is a struct function", () => {
      const message = `function Aaa.Bbb.__struct__/0 is undefined or private. ${structHint}`;
      const error = raised(Type.alias("Aaa.Bbb"), "__struct__", []);

      assert.deepStrictEqual(
        Type.mapGet(error.struct, Type.atom("message")),
        Type.bitstring(message),
      );

      assert.equal(
        boxedErrorMessage(error),
        `(UndefinedFunctionError) ${message}`,
      );
    });

    it("adds the hint after the text for a module that is not available", () => {
      assertBoxedError(
        () =>
          Interpreter.raiseUndefinedFunctionError(
            Type.alias("Ccc.Ddd"),
            "__struct__",
            [Type.list()],
          ),
        "UndefinedFunctionError",
        `function Ccc.Ddd.__struct__/1 is undefined (module Ccc.Ddd is not available). ${structHint}`,
      );
    });

    it("adds a hint of its own when the function is module_info of a module the client has", () => {
      for (const args of [[], [Type.atom("md5")]]) {
        assertBoxedError(
          () =>
            Interpreter.raiseUndefinedFunctionError(
              Type.alias("Aaa.Bbb"),
              "module_info",
              args,
            ),
          "UndefinedFunctionError",
          `function Aaa.Bbb.module_info/${args.length} is undefined or private. ${moduleInfoHints[args.length]}`,
        );
      }
    });

    it("adds no hint when the function is module_info of a module the client doesn't have", () => {
      assertBoxedError(
        () =>
          Interpreter.raiseUndefinedFunctionError(
            Type.alias("Ccc.Ddd"),
            "module_info",
            [],
          ),
        "UndefinedFunctionError",
        "function Ccc.Ddd.module_info/0 is undefined (module Ccc.Ddd is not available)",
      );
    });

    it("adds no hint for a function of another arity", () => {
      assertBoxedError(
        () =>
          Interpreter.raiseUndefinedFunctionError(
            Type.alias("Aaa.Bbb"),
            "__changeset__",
            [Type.integer(1)],
          ),
        "UndefinedFunctionError",
        "function Aaa.Bbb.__changeset__/1 is undefined or private",
      );
    });
  });

  describe("rawRaise()", () => {
    const frame = {
      module: "my_module",
      function: "my_fun",
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 2,
      errorInfo: null,
    };

    let error;

    beforeEach(() => {
      CallStack.reset();
      CallStack.push(frame);
      error = new HologramBoxedError(
        Type.atom("my_reason"),
        Type.atom("throw"),
      );
      CallStack.reset();
    });

    const raised = (fun) => {
      try {
        fun();
      } catch (thrown) {
        return thrown;
      }

      assert.fail("nothing was raised");
    };

    it("raises the caught error itself when the class and reason are the same", () => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const value = error.value;
      const stacktrace = error.stacktrace;

      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("throw"), value, error),
      );

      assert.strictEqual(thrown, error);
      assert.strictEqual(thrown.stacktrace, stacktrace);
    });

    it("raises a new error with the caught stacktrace when the reason changed", () => {
      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("throw"), Type.atom("other"), error),
      );

      assert.notStrictEqual(thrown, error);
      assert.instanceOf(thrown, HologramBoxedError);
      assert.deepStrictEqual(thrown.kind, Type.atom("throw"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(thrown.value, Type.atom("other"));
      assert.notStrictEqual(thrown.stacktrace, error.stacktrace);
      assert.deepStrictEqual(thrown.stacktrace, [frame]);
      assert.strictEqual(thrown.stacktrace[0], error.stacktrace[0]);
    });

    it("keeps the backtrace depth of the caught error in a new error", () => {
      CallStack.backtraceDepth = 3;

      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("throw"), Type.atom("other"), error),
      );

      assert.equal(thrown.maxTraceDepth, 8);
    });

    it("raises a new error when the class changed", () => {
      const thrown = raised(() =>
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Interpreter.rawRaise(Type.atom("exit"), error.value, error),
      );

      assert.notStrictEqual(thrown, error);
      assert.deepStrictEqual(thrown.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(thrown.value, Type.atom("my_reason"));
      assert.deepStrictEqual(thrown.stacktrace, [frame]);
    });

    it("renders the message of a new error with the caught stacktrace", () => {
      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("exit"), Type.atom("other"), error),
      );

      assert.include(thrown.message, "my_module.erl:2:");
    });

    it("raises a new error for an equal reason that isn't the same term", () => {
      const reason = Type.tuple([Type.atom("my_reason"), Type.integer(1)]);

      CallStack.push(frame);
      error = new HologramBoxedError(reason, Type.atom("throw"));
      CallStack.reset();

      const thrown = raised(() =>
        Interpreter.rawRaise(
          Type.atom("throw"),
          Type.tuple([Type.atom("my_reason"), Type.integer(1)]),
          error,
        ),
      );

      assert.notStrictEqual(thrown, error);
      assert.deepStrictEqual(thrown.kind, error.kind);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(thrown.value, error.value);
      assert.notStrictEqual(thrown.stacktrace, error.stacktrace);
      assert.deepStrictEqual(thrown.stacktrace, [frame]);
    });

    it("raises the caught error itself for an equal atom reason, since atoms are shared", () => {
      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("throw"), Type.atom("my_reason"), error),
      );

      assert.strictEqual(thrown, error);
    });

    it("derives an error's struct against the caught stacktrace", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      error.stacktrace = [
        {
          ...frame,
          module: "maps",
          function: "get",
          arityOrArgs: Type.list([Type.atom("b"), map]),
        },
      ];

      const thrown = raised(() =>
        Interpreter.rawRaise(
          Type.atom("error"),
          Type.tuple([Type.atom("badkey"), Type.atom("b")]),
          error,
        ),
      );

      assert.deepStrictEqual(thrown.kind, Type.atom("error"));
      assert.deepStrictEqual(
        Type.mapGet(thrown.struct, Type.atom("term")),
        map,
      );
    });

    it("keeps a boxed stacktrace", () => {
      const stacktrace = Type.list([CallStack.boxFrame(frame)]);
      error.stacktrace = stacktrace;

      const thrown = raised(() =>
        Interpreter.rawRaise(Type.atom("exit"), Type.atom("other"), error),
      );

      assert.strictEqual(thrown.stacktrace, stacktrace);
    });

    it("derives an error's struct against a boxed stacktrace", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      error.stacktrace = Type.list([
        CallStack.boxFrame({
          ...frame,
          module: "maps",
          function: "get",
          arityOrArgs: Type.list([Type.atom("b"), map]),
        }),
      ]);

      const thrown = raised(() =>
        Interpreter.rawRaise(
          Type.atom("error"),
          Type.tuple([Type.atom("badkey"), Type.atom("b")]),
          error,
        ),
      );

      assert.deepStrictEqual(
        Type.mapGet(thrown.struct, Type.atom("term")),
        map,
      );
    });

    it("returns badarg for a class other than error, exit or throw", () => {
      assert.deepStrictEqual(
        Interpreter.rawRaise(Type.atom("other"), Type.atom("other"), error),
        Type.atom("badarg"),
      );
    });

    it("returns badarg for a class that isn't an atom", () => {
      assert.deepStrictEqual(
        Interpreter.rawRaise(Type.integer(1), Type.atom("other"), error),
        Type.atom("badarg"),
      );
    });
  });

  describe("receiveMarkerBind()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("binds the marker to the reference", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      const marker = Interpreter.receiveMarkerReserve();
      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

      Interpreter.receiveMarkerBind(marker, ref);

      assert.strictEqual(marker.ref, ref);
    });

    it("does nothing for null", () => {
      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

      assert.isUndefined(Interpreter.receiveMarkerBind(null, ref));
    });

    it("does nothing without the scheduler", () => {
      ERTS.scheduler = null;

      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

      assert.isUndefined(Interpreter.receiveMarkerBind(null, ref));
    });
  });

  describe("receiveMarkerClear()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("drops the marker of the reference", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);
      Interpreter.receiveMarkerBind(Interpreter.receiveMarkerReserve(), ref);

      Interpreter.receiveMarkerClear(ref);
      Interpreter.receiveMarkerUse(ref);

      assert.strictEqual(Interpreter.receivePeek(), message1);
    });

    it("does nothing without the scheduler", () => {
      ERTS.scheduler = null;

      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

      assert.isUndefined(Interpreter.receiveMarkerClear(ref));
    });
  });

  describe("receiveMarkerReserve()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns a marker that isn't bound", () => {
      Scheduler.send(ERTS.INIT_PID, message1);

      assert.isNull(Interpreter.receiveMarkerReserve().ref);
    });

    it("returns null when the mailbox is empty", () => {
      assert.isNull(Interpreter.receiveMarkerReserve());
    });

    it("returns null without the scheduler", () => {
      ERTS.scheduler = null;

      assert.isNull(Interpreter.receiveMarkerReserve());
    });
  });

  describe("receiveMarkerUse()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("makes the receive start after the messages older than the reference", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);
      Interpreter.receiveMarkerBind(Interpreter.receiveMarkerReserve(), ref);
      Scheduler.send(ERTS.INIT_PID, message2);

      Interpreter.receiveMarkerUse(ref);

      assert.strictEqual(Interpreter.receivePeek(), message2);
    });

    it("does nothing without the scheduler", () => {
      ERTS.scheduler = null;

      const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [1, 2, 3]);

      assert.isUndefined(Interpreter.receiveMarkerUse(ref));
    });
  });

  describe("receiveNext()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("moves to the second message", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);

      Interpreter.receiveNext();

      assert.strictEqual(Interpreter.receivePeek(), message2);
    });

    it("moves past the last message", () => {
      Scheduler.send(ERTS.INIT_PID, message1);

      Interpreter.receiveNext();

      assert.isUndefined(Interpreter.receivePeek());
    });
  });

  describe("receivePeek()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns the first message", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);

      assert.strictEqual(Interpreter.receivePeek(), message1);
    });

    it("returns undefined when the mailbox is empty", () => {
      assert.isUndefined(Interpreter.receivePeek());
    });

    it("returns the message the receive has moved on to", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Scheduler.send(ERTS.INIT_PID, message3);
      Interpreter.receiveNext();
      Interpreter.receiveNext();

      assert.strictEqual(Interpreter.receivePeek(), message3);
    });
  });

  describe("receiveRemove()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("takes out the message the receive is at and keeps the others in order", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Scheduler.send(ERTS.INIT_PID, message3);
      Interpreter.receiveNext();

      Interpreter.receiveRemove();

      assert.strictEqual(Interpreter.receivePeek(), message1);

      Interpreter.receiveNext();
      assert.strictEqual(Interpreter.receivePeek(), message3);

      Interpreter.receiveNext();
      assert.isUndefined(Interpreter.receivePeek());
    });
  });

  describe("receiveReset()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("makes the next receive start at the first message", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Interpreter.receiveNext();
      Interpreter.receiveNext();

      Interpreter.receiveReset();

      assert.strictEqual(Interpreter.receivePeek(), message1);
    });
  });

  describe("receiveTimeout()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns an integer from 0 to 4294967295 as a number", () => {
      assert.strictEqual(Interpreter.receiveTimeout(Type.integer(0)), 0);
      assert.strictEqual(Interpreter.receiveTimeout(Type.integer(100)), 100);

      assert.strictEqual(
        Interpreter.receiveTimeout(Type.integer(4294967295)),
        4294967295,
      );
    });

    it("returns Infinity for the atom infinity", () => {
      assert.strictEqual(
        Interpreter.receiveTimeout(Type.atom("infinity")),
        Infinity,
      );
    });

    [
      ["a negative integer", Type.integer(-1)],
      ["an integer above 4294967295", Type.integer(4294967296)],
      ["2^64", Type.integer(2n ** 64n)],
      ["another atom", Type.atom("abc")],
      ["a float", Type.float(0.0)],
      ["the infinity string", Type.bitstring("infinity")],
    ].forEach(([description, term]) => {
      it(`raises timeout_value for ${description}`, () => {
        assertBoxedError(
          () => Interpreter.receiveTimeout(term),
          "ErlangError",
          "Erlang error: :timeout_value",
        );
      });
    });

    it("makes the next receive start at the first message when it raises", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Interpreter.receiveNext();
      Interpreter.receiveNext();

      assert.throw(
        () => Interpreter.receiveTimeout(Type.integer(-1)),
        HologramBoxedError,
      );

      assert.strictEqual(Interpreter.receivePeek(), message1);
    });

    it("doesn't move the receive when the timeout is valid", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Scheduler.send(ERTS.INIT_PID, message2);
      Interpreter.receiveNext();

      Interpreter.receiveTimeout(Type.integer(100));

      assert.strictEqual(Interpreter.receivePeek(), message2);
    });
  });

  describe("receiveWaitTimeout()", () => {
    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns when the timeout is 0", () => {
      assert.isUndefined(Interpreter.receiveWaitTimeout(Type.integer(0)));
    });

    [
      ["a timeout above 0", Type.integer(1)],
      ["the timeout infinity", Type.atom("infinity")],
    ].forEach(([description, term]) => {
      it(`throws for ${description} and makes the next receive start at the first message`, () => {
        Scheduler.send(ERTS.INIT_PID, message1);
        Interpreter.receiveNext();

        assert.throw(
          () => Interpreter.receiveWaitTimeout(term),
          HologramInterpreterError,
          "receive has no matching message and would have to wait, which compiled code can't do yet",
        );

        assert.strictEqual(Interpreter.receivePeek(), message1);
      });
    });

    it("raises timeout_value for a bad timeout and makes the next receive start at the first message", () => {
      Scheduler.send(ERTS.INIT_PID, message1);
      Interpreter.receiveNext();

      assertBoxedError(
        () => Interpreter.receiveWaitTimeout(Type.float(0.0)),
        "ErlangError",
        "Erlang error: :timeout_value",
      );

      assert.strictEqual(Interpreter.receivePeek(), message1);
    });
  });

  describe("registerJsBindings()", () => {
    const $1 = {name: "import_1"};
    const $2 = {name: "import_2"};

    beforeEach(() => {
      delete globalThis.Elixir_Aaa_Bbb;
      delete globalThis.Elixir_Ccc_Ddd;
    });

    it("initializes module proxy if not yet initialized", () => {
      Interpreter.registerJsBindings({"Aaa.Bbb": {my_alias: $1}});

      assert.isDefined(globalThis.Elixir_Aaa_Bbb);

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__exModule__,
        Type.alias("Aaa.Bbb"),
      );
    });

    it("sets bindings on module proxy", () => {
      Interpreter.registerJsBindings({"Aaa.Bbb": {my_alias: $1}});

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__jsBindings__,
        new Map([["my_alias", $1]]),
      );
    });

    it("registers bindings for multiple modules", () => {
      Interpreter.registerJsBindings({
        "Aaa.Bbb": {alias_1: $1},
        "Ccc.Ddd": {alias_2: $2},
      });

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__jsBindings__,
        new Map([["alias_1", $1]]),
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Ccc_Ddd.__jsBindings__,
        new Map([["alias_2", $2]]),
      );
    });

    it("merges bindings when module proxy already exists", () => {
      defineFunctionFixture("Aaa.Bbb", "my_fun", 0, "public", []);
      Interpreter.registerJsBindings({"Aaa.Bbb": {existing_alias: $1}});

      Interpreter.registerJsBindings({"Aaa.Bbb": {new_alias: $2}});

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__jsBindings__,
        new Map([
          ["existing_alias", $1],
          ["new_alias", $2],
        ]),
      );

      assert.isDefined(globalThis.Elixir_Aaa_Bbb["my_fun/0"]);
    });

    it("replaces a binding that already exists", () => {
      Interpreter.registerJsBindings({"Aaa.Bbb": {my_alias: $1}});
      Interpreter.registerJsBindings({"Aaa.Bbb": {my_alias: $2}});

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__jsBindings__,
        new Map([["my_alias", $2]]),
      );
    });

    it("adds only the new bindings when it keeps the existing ones", () => {
      Interpreter.registerJsBindings({"Aaa.Bbb": {existing_alias: $1}});

      Interpreter.registerJsBindings(
        {"Aaa.Bbb": {existing_alias: $2, new_alias: $2}},
        true,
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Aaa_Bbb.__jsBindings__,
        new Map([
          ["existing_alias", $1],
          ["new_alias", $2],
        ]),
      );
    });
  });

  describe("reraise()", () => {
    const frame = {
      module: "my_module",
      function: "my_fun",
      arityOrArgs: 1,
      file: "my_module.erl",
      line: 2,
      errorInfo: null,
    };

    let error;

    beforeEach(() => {
      CallStack.reset();
      CallStack.push(frame);
      error = new HologramBoxedError(Type.atom("my_reason"), Type.atom("exit"));
      CallStack.reset();
    });

    const raised = (fun) => {
      try {
        fun();
      } catch (thrown) {
        return thrown;
      }

      assert.fail("nothing was raised");
    };

    it("raises the caught error itself when the reason is the same", () => {
      const stacktrace = error.stacktrace;
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const thrown = raised(() => Interpreter.reraise(error, error.value));

      assert.strictEqual(thrown, error);
      assert.strictEqual(thrown.stacktrace, stacktrace);
    });

    it("raises the reason with the caught class and stacktrace when it changed", () => {
      const thrown = raised(() =>
        Interpreter.reraise(error, Type.atom("other")),
      );

      assert.notStrictEqual(thrown, error);
      assert.deepStrictEqual(thrown.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(thrown.value, Type.atom("other"));
      assert.deepStrictEqual(thrown.stacktrace, [frame]);
    });
  });

  describe("resolveErrorMessage()", () => {
    it("returns the message when the struct has a message field", () => {
      const struct = Type.errorStruct("MyError", "my message");
      const result = Interpreter.resolveErrorMessage(struct);

      assert.equal(result, "my message");
    });

    it("derives the message through the exception module's message/1 callback", () => {
      globalThis.Elixir_MyDerivedError = {
        "message/1": (struct) => {
          const reason = Type.mapGet(struct, Type.atom("reason"));
          return Type.bitstring(`derived: ${Interpreter.inspect(reason)}`);
        },
      };

      const struct = Type.struct("MyDerivedError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("reason"), Type.atom("some_reason")],
      ]);

      const result = Interpreter.resolveErrorMessage(struct);

      assert.equal(result, "derived: :some_reason");

      // cleanup
      delete globalThis.Elixir_MyDerivedError;
    });

    it("gives U+FFFD for the invalid bytes of the message", () => {
      const struct = Type.struct("MyError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("message"), Bitstring.fromBytes([97, 255])],
      ]);

      assert.equal(Interpreter.resolveErrorMessage(struct), "a\uFFFD");
    });
  });

  describe("resolveCompiledFun()", () => {
    const newUniq = Type.bitstring("resolve_test_nu1");

    it("sets the lambda and the name of a fun whose lambda is registered", () => {
      const fun = pendingFunFixture("resolve_compiled_fun_test_registered", {
        name: null,
        newUniq,
      });

      defineLambdaFixture("resolve_compiled_fun_test_registered", 0, 12345, {
        newUniq,
      });

      Interpreter.resolveCompiledFun(fun);

      const entry = Interpreter.compiledLambda(
        "resolve_compiled_fun_test_registered",
        0,
        12345,
        newUniq,
      );

      assert.strictEqual(fun.lambda, entry.lambda);
      assert.equal(fun.name, "-my_fun/0-fun-0-");
    });

    it("returns the entry it found", () => {
      const fun = pendingFunFixture("resolve_compiled_fun_test_returns_entry", {
        name: null,
        newUniq,
      });

      defineLambdaFixture("resolve_compiled_fun_test_returns_entry", 0, 12345, {
        newUniq,
      });

      const result = Interpreter.resolveCompiledFun(fun);

      assert.strictEqual(
        result,
        Interpreter.compiledLambda(
          "resolve_compiled_fun_test_returns_entry",
          0,
          12345,
          newUniq,
        ),
      );
    });

    it("keeps the old index and old uniq a fun had", () => {
      const fun = Type.compiledFunction(
        Type.atom("resolve_compiled_fun_test_old_index"),
        null,
        1,
        0,
        12345,
        [Type.atom("a"), Type.atom("b")],
        Interpreter.PENDING_LAMBDA,
        newUniq,
        9,
      );

      defineLambdaFixture("resolve_compiled_fun_test_old_index", 0, 12345, {
        newUniq,
      });

      Interpreter.resolveCompiledFun(fun);

      assert.equal(fun.oldIndex, 9);
      assert.equal(fun.oldUniq, 12345);
    });

    it("leaves a fun whose lambda isn't registered pending", () => {
      const fun = pendingFunFixture("resolve_compiled_fun_test_unregistered", {
        name: null,
      });

      const result = Interpreter.resolveCompiledFun(fun);

      assert.isNull(result);
      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
      assert.isNull(fun.name);
    });

    it("leaves a fun pending when its lambda takes another number of args", () => {
      const fun = pendingFunFixture("resolve_compiled_fun_test_total_arity", {
        name: null,
      });

      defineLambdaFixture("resolve_compiled_fun_test_total_arity", 0, 12345, {
        totalArity: 4,
      });

      Interpreter.resolveCompiledFun(fun);

      assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);
      assert.isNull(fun.name);
    });

    it("leaves a fun that isn't pending as it is", () => {
      const lambda = (...args) => Type.tuple(args);

      const fun = Type.compiledFunction(
        Type.atom("resolve_compiled_fun_test_not_pending"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [Type.atom("a"), Type.atom("b")],
        lambda,
      );

      defineLambdaFixture("resolve_compiled_fun_test_not_pending", 0, 12345);

      const result = Interpreter.resolveCompiledFun(fun);

      assert.isNull(result);
      assert.strictEqual(fun.lambda, lambda);
      assert.equal(fun.name, "-my_fun/0-fun-0-");
    });
  });

  describe("scheduler()", () => {
    afterEach(() => {
      ERTS.scheduler = null;
    });

    it("returns the scheduler when the build ships it", () => {
      const scheduler = class {};
      ERTS.scheduler = scheduler;

      assert.strictEqual(Interpreter.scheduler(), scheduler);
    });

    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => Interpreter.scheduler(),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("setFrameLocation()", () => {
    beforeEach(() => {
      CallStack.reset();
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("records the file and line on the frame the call is being made from", () => {
      CallStack.push({
        module: "my_module",
        function: "my_fun",
        arityOrArgs: 1,
        file: null,
        line: null,
        errorInfo: null,
      });

      Interpreter.setFrameLocation("my_header.hrl", 22);

      const frame = CallStack.peek();

      assert.equal(frame.file, "my_header.hrl");
      assert.equal(frame.line, 22);
    });

    it("records the site of the call, which is 0 when none is given", () => {
      const frame = {module: "my_module", function: "my_fun", arityOrArgs: 1};
      CallStack.push(frame);

      Interpreter.setFrameLocation("my_module.erl", 22, 3);
      assert.equal(frame.site, 3);

      Interpreter.setFrameLocation("my_module.erl", 22);
      assert.equal(frame.site, 0);
    });

    it("clears the file and line for a call without a line", () => {
      const frame = {
        module: "my_module",
        function: "my_fun",
        arityOrArgs: 1,
        file: "my_module.erl",
        line: 22,
      };

      CallStack.push(frame);

      Interpreter.setFrameLocation(null, null);

      assert.isNull(frame.file);
      assert.isNull(frame.line);
    });

    it("records nothing when no frame is being tracked", () => {
      Interpreter.setFrameLocation("my_header.hrl", 22);

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("toBoolean()", () => {
    const callerFrame = () => ({
      module: "MyModule",
      function: "my_fun",
      arityOrArgs: 1,
      file: "lib/my_module.ex",
      line: 17,
      errorInfo: null,
    });

    const outerFrame = () => ({
      module: "MyModule",
      function: "my_outer_fun",
      arityOrArgs: 0,
      file: "lib/my_module.ex",
      line: 5,
      errorInfo: null,
    });

    const catchError = (fun) => {
      try {
        fun();
      } catch (error) {
        return error;
      }
    };

    beforeEach(() => {
      CallStack.reset();
    });

    afterEach(() => {
      CallStack.reset();
    });

    it("returns false for boxed false", () => {
      assert.isFalse(Interpreter.toBoolean(Type.boolean(false)));
    });

    it("returns true for boxed true", () => {
      assert.isTrue(Interpreter.toBoolean(Type.boolean(true)));
    });

    // The function may rescue the error and carry on, recording other lines on its live frame,
    // which must not move the line the error reports.
    it("attributes the error to the function the call is made from, with a copy of its frame", () => {
      CallStack.push(outerFrame());
      CallStack.push(callerFrame());

      const caught = catchError(() => Interpreter.toBoolean(Type.nil()));

      CallStack.peek().line = 18;

      // The site is one that no live frame has.
      assert.deepStrictEqual(caught.stacktrace, [
        {...callerFrame(), site: -1},
        outerFrame(),
      ]);
    });

    it("raises ArgumentError for a term that is not a boolean", () => {
      assertBoxedError(
        () => Interpreter.toBoolean(Type.integer(2)),
        "ArgumentError",
        "argument error: 2",
      );
    });

    it("raises ArgumentError for nil", () => {
      assertBoxedError(
        () => Interpreter.toBoolean(Type.nil()),
        "ArgumentError",
        "argument error: nil",
      );
    });

    it("raises with an empty trace when no frame is being tracked", () => {
      const caught = catchError(() => Interpreter.toBoolean(Type.nil()));

      assert.deepStrictEqual(caught.stacktrace, []);

      assert.equal(
        boxedErrorMessage(caught),
        "(ArgumentError) argument error: nil",
      );
    });
  });

  describe("updateNativeRecord()", () => {
    const updateNativeRecord = Interpreter.updateNativeRecord;

    it("sets the given fields and keeps the others", () => {
      const result = updateNativeRecord(
        nativeRecordFixture(),
        ["y"],
        [Type.integer(9)],
        true,
      );

      assert.deepStrictEqual(Type.nativeRecordValues(result), [
        Type.integer(1),
        Type.integer(9),
      ]);
    });

    it("keeps the record's definition", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      const result = updateNativeRecord(record, ["x"], [Type.integer(9)], true);

      assert.strictEqual(
        Type.nativeRecordDefinitionOf(result),
        Type.nativeRecordDefinitionOf(record),
      );
    });

    it("leaves the record's values unchanged", () => {
      const record = nativeRecordFixture();
      updateNativeRecord(record, ["x"], [Type.integer(9)], true);

      assert.deepStrictEqual(Type.nativeRecordValues(record), [
        Type.integer(1),
        Type.integer(2),
      ]);
    });

    it("non-record raises badrecord", () => {
      assertBoxedError(
        () =>
          updateNativeRecord(
            Type.tuple([Type.atom("point"), Type.integer(1)]),
            ["x"],
            [Type.integer(9)],
            true,
          ),
        "ErlangError",
        "Erlang error: {:badrecord, {:point, 1}}",
      );
    });

    it("field the record lacks raises badfield with the record's module and name", () => {
      assertBoxedError(
        () =>
          updateNativeRecord(
            nativeRecordFixture(),
            ["x", "z"],
            [Type.integer(9), Type.integer(9)],
            true,
          ),
        "ErlangError",
        "Erlang error: {:badfield, {{:nr, :point}, :z}}",
      );
    });

    it("non-record returns undefined when not raising", () => {
      assert.isUndefined(
        updateNativeRecord(
          Type.tuple([Type.atom("point"), Type.integer(1)]),
          ["x"],
          [Type.integer(9)],
          false,
        ),
      );
    });

    it("field the record lacks returns undefined when not raising", () => {
      assert.isUndefined(
        updateNativeRecord(
          nativeRecordFixture(),
          ["x", "z"],
          [Type.integer(9), Type.integer(9)],
          false,
        ),
      );
    });
  });

  it("updateVarsToMatchedValues()", () => {
    const context = contextFixture({
      vars: {
        a: 1,
        b: 2,
        c: 3,
        __matched__: {
          d: 4,
          a: 11,
          e: 5,
          c: 33,
        },
      },
    });

    const result = Interpreter.updateVarsToMatchedValues(context);

    const expected = contextFixture({
      vars: {
        a: 11,
        b: 2,
        c: 33,
        d: 4,
        e: 5,
      },
    });

    assert.equal(result, context);
    assert.deepStrictEqual(result, expected);
  });

  describe("waitingFunction()", () => {
    beforeEach(() => {
      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_a", 1, () =>
        Type.atom("plain_a"),
      );

      Interpreter.defineErlangFunctionCopy("aaa_bbb", "my_fun_a", 1, async () =>
        Type.atom("copy_a"),
      );

      Interpreter.defineErlangFunction("aaa_bbb", "my_fun_b", 1, () =>
        Type.atom("plain_b"),
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    it("returns the copy when the module has one", () => {
      const result = Interpreter.waitingFunction(
        globalThis.Erlang_Aaa_Bbb,
        "my_fun_a",
        1,
      );

      assert.strictEqual(result, globalThis.Erlang_Aaa_Bbb["my_fun_a@async/1"]);
    });

    it("returns the function itself when the module has no copy", () => {
      const result = Interpreter.waitingFunction(
        globalThis.Erlang_Aaa_Bbb,
        "my_fun_b",
        1,
      );

      assert.strictEqual(result, globalThis.Erlang_Aaa_Bbb["my_fun_b/1"]);
    });

    it("returns a function raising UndefinedFunctionError for a missing function", () => {
      const fun = Interpreter.waitingFunction(
        globalThis.Erlang_Aaa_Bbb,
        "my_fun_c",
        1,
      );

      assertBoxedError(
        () => fun(Type.integer(1)),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(Type.atom("aaa_bbb"), "my_fun_c", 1),
      );
    });
  });

  describe("withNoWaitPlace()", () => {
    const assertPlace = (place) =>
      assertBoxedError(
        () => Interpreter.raiseCantWaitHereError("wait"),
        "Hologram.MisuseError",
        buildCantWaitHereErrorMsg("wait", place),
      );

    it("returns the result, and names the place only during the call", () => {
      const result = Interpreter.withNoWaitPlace(
        () => "my place",
        () => {
          assertPlace("my place");
          return 7;
        },
      );

      assert.strictEqual(result, 7);
      assertPlace(null);
    });

    it("names the inner place, and the outer one again after it", () => {
      Interpreter.withNoWaitPlace(
        () => "outer place",
        () => {
          Interpreter.withNoWaitPlace(
            () => "inner place",
            () => assertPlace("inner place"),
          );

          assertPlace("outer place");

          Interpreter.withNoWaitPlace(null, () => assertPlace(null));
          assertPlace("outer place");
        },
      );
    });

    it("forgets the place when the call throws", () => {
      const error = new Error("my error");

      assert.throws(
        () =>
          Interpreter.withNoWaitPlace(
            () => "my place",
            () => {
              throw error;
            },
          ),
        error,
      );

      assertPlace(null);
    });
  });
});
