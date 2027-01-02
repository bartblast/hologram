"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import * as Elixir_FunctionClauseError from "../../../assets/js/elixir/function_clause_error.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/function_clause_error_test.exs
// Always update both together.

const message = (struct) =>
  Bitstring.toText(Elixir_FunctionClauseError["message/1"](struct));

function blamedNode(match, source) {
  return Type.map([
    [Type.atom("match?"), Type.boolean(match)],
    [Type.atom("source"), Type.bitstring(source)],
  ]);
}

function structFixture(data = {}) {
  const {args, clauses, kind} = data;

  return Type.struct("FunctionClauseError", [
    [Type.atom("__exception__"), Type.boolean(true)],
    [Type.atom("args"), args ?? Type.nil()],
    [Type.atom("arity"), Type.integer(2)],
    [Type.atom("clauses"), clauses ?? Type.nil()],
    [Type.atom("function"), Type.atom("my_fun")],
    [Type.atom("kind"), kind ?? Type.nil()],
    [Type.atom("module"), Type.alias("MyModule")],
  ]);
}

describe("Elixir_FunctionClauseError", () => {
  describe("blame/2", () => {
    const blame = Elixir_FunctionClauseError["blame/2"];
    const args = Type.list([Type.integer(1), Type.integer(2)]);
    const location = Type.list([
      Type.tuple([Type.atom("line"), Type.integer(3)]),
    ]);
    const callerFrame = Type.tuple([
      Type.alias("MyCaller"),
      Type.atom("my_caller"),
      Type.integer(0),
      Type.list(),
    ]);

    const frame = (module, functionName, arityOrArgs) =>
      Type.tuple([
        Type.alias(module),
        Type.atom(functionName),
        arityOrArgs,
        location,
      ]);

    const assertUnchanged = (stacktrace) => {
      const struct = structFixture();

      assert.deepStrictEqual(
        blame(struct, stacktrace),
        Type.tuple([struct, stacktrace]),
      );
    };

    it("takes the args from a raising frame of the struct's function, giving the trace the arity", () => {
      const stacktrace = Type.list([
        frame("MyModule", "my_fun", args),
        callerFrame,
      ]);

      assert.deepStrictEqual(
        blame(structFixture(), stacktrace),
        Type.tuple([
          structFixture({args}),
          Type.list([
            frame("MyModule", "my_fun", Type.integer(2)),
            callerFrame,
          ]),
        ]),
      );
    });

    // A struct of the given module's my_fun/2, so heads registered for it
    // reach no other test.
    const moduleStruct = (module, data = {}) =>
      Type.mapPut(structFixture(data), Type.atom("module"), Type.alias(module));

    it("sets the clauses and the kind when the function's clauses are known", () => {
      // def my_fun(1, y)
      Interpreter.defineFunctionClauseHeads(
        "MyHeadsModule",
        "my_fun",
        2,
        "public",
        [
          {
            params: (_context) => [Type.integer(1), Type.variablePattern("y")],
            guards: [],
            blame: {params: ["1", "y"], guards: []},
          },
        ],
      );

      const stacktrace = Type.list([frame("MyHeadsModule", "my_fun", args)]);

      const blamedStruct = Type.tupleGet(
        blame(moduleStruct("MyHeadsModule"), stacktrace),
        0,
      );

      assert.deepStrictEqual(
        blamedStruct,
        moduleStruct("MyHeadsModule", {
          args,
          clauses: Type.list([
            Type.tuple([
              Type.list([blamedNode(true, "1"), blamedNode(true, "y")]),
              Type.list(),
            ]),
          ]),
          kind: Type.atom("def"),
        }),
      );
    });

    it("gives a private function's clauses the defp kind", () => {
      // defp my_fun(2, y)
      Interpreter.defineFunctionClauseHeads(
        "MyPrivateModule",
        "my_fun",
        2,
        "private",
        [
          {
            params: (_context) => [Type.integer(2), Type.variablePattern("y")],
            guards: [],
            blame: {params: ["2", "y"], guards: []},
          },
        ],
      );

      const stacktrace = Type.list([frame("MyPrivateModule", "my_fun", args)]);

      const blamedStruct = Type.tupleGet(
        blame(moduleStruct("MyPrivateModule"), stacktrace),
        0,
      );

      assert.deepStrictEqual(
        Type.mapGet(blamedStruct, Type.atom("kind")),
        Type.atom("defp"),
      );
    });

    it("leaves the pair unchanged when the raising frame is another module's", () => {
      assertUnchanged(Type.list([frame("MyOtherModule", "my_fun", args)]));
    });

    it("leaves the pair unchanged when the raising frame is another function's", () => {
      assertUnchanged(Type.list([frame("MyModule", "my_other_fun", args)]));
    });

    it("leaves the pair unchanged when the args don't match the arity", () => {
      assertUnchanged(
        Type.list([frame("MyModule", "my_fun", Type.list([Type.integer(1)]))]),
      );
    });

    it("leaves the pair unchanged when the raising frame carries the bare arity", () => {
      assertUnchanged(
        Type.list([frame("MyModule", "my_fun", Type.integer(2))]),
      );
    });

    it("leaves the pair unchanged when the stacktrace is empty", () => {
      assertUnchanged(Type.list());
    });

    it("raises FunctionClauseError for a term that isn't a map with the struct's keys", () => {
      const term = Type.map([[Type.atom("module"), Type.alias("MyModule")]]);

      assertBoxedError(
        () => blame(term, Type.list()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("FunctionClauseError.blame/2", [
          term,
          Type.list(),
        ]),
      );
    });
  });

  describe("call with no matching clause", () => {
    const module =
      "Hologram.Test.Fixtures.ExJsConsistency.Elixir.FunctionClauseError.Module1";

    const defineFunction = (functionName, arity, clauses) => {
      defineFunctionFixture(module, functionName, arity, "public", clauses);

      Interpreter.defineFunctionClauseHeads(
        module,
        functionName,
        arity,
        "public",
        clauses,
      );
    };

    const call = (functionName, args) =>
      Interpreter.callNamedFunction(
        Type.alias(module),
        Type.atom(functionName),
        Type.list(args),
        contextFixture(),
      );

    it("args don't match the pattern", () => {
      // def my_public_fun(x, 2), do: x + 2
      defineFunction("my_public_fun", 2, [
        {
          params: (_context) => [Type.variablePattern("x"), Type.integer(2)],
          guards: [],
          body: (context) => Erlang["+/2"](context.vars.x, Type.integer(2)),
          blame: {params: ["x", "2"], guards: []},
        },
      ]);

      const args = [Type.integer(1), Type.integer(3)];

      assertBoxedError(
        () => call("my_public_fun", args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(`${module}.my_public_fun/2`, args) +
          "\nAttempted function clauses (showing 1 out of 1):\n\n    def my_public_fun(x, -2-)\n",
      );
    });

    it("guard raises", () => {
      // def my_guarded_fun(x) when hd(x) === 1, do: :first
      defineFunction("my_guarded_fun", 1, [
        {
          params: (_context) => [Type.variablePattern("x")],
          // In compiled code a guard that raises only fails its clause.
          guards: [(_context) => Type.boolean(false)],
          body: (_context) => Type.atom("first"),
          blame: {
            params: ["x"],
            guards: [
              {
                source: "hd(x) === 1",
                test: (context) =>
                  Erlang["=:=/2"](
                    Erlang["hd/1"](context.vars.x),
                    Type.integer(1),
                  ),
              },
            ],
          },
        },
      ]);

      const args = [Type.list()];

      assertBoxedError(
        () => call("my_guarded_fun", args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(`${module}.my_guarded_fun/1`, args) +
          "\nAttempted function clauses (showing 1 out of 1):\n\n    def my_guarded_fun(x) when -hd(x) === 1-\n",
      );
    });

    it("anonymous function", () => {
      // fn
      //   1 -> :expr_1
      //   2 -> :expr_2
      // end
      const fun = clauseFunFixture(
        1,
        [1, 2].map((value) => ({
          params: (_context) => [Type.integer(value)],
          guards: [],
          body: (_context) => Type.atom(`expr_${value}`),
        })),
        contextFixture({module}),
        "-build_fun/0-fun-0-",
      );

      const args = [Type.integer(9)];

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(
          `anonymous fn/1 in ${module}.build_fun/0`,
          args,
        ),
      );
    });
  });

  describe("message/1", () => {
    it("names no function when the struct has none", () => {
      const struct = Type.struct("FunctionClauseError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("args"), Type.nil()],
        [Type.atom("arity"), Type.nil()],
        [Type.atom("clauses"), Type.nil()],
        [Type.atom("function"), Type.nil()],
        [Type.atom("kind"), Type.nil()],
        [Type.atom("module"), Type.nil()],
      ]);

      assert.equal(message(struct), "no function clause matches");
    });

    it("names the function when the args are not known", () => {
      assert.equal(
        message(structFixture()),
        "no function clause matching in MyModule.my_fun/2",
      );
    });

    it("quotes a function name that doesn't read as an identifier", () => {
      const struct = Type.struct("FunctionClauseError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("args"), Type.nil()],
        [Type.atom("arity"), Type.integer(2)],
        [Type.atom("clauses"), Type.nil()],
        [Type.atom("function"), Type.atom("my fun")],
        [Type.atom("kind"), Type.nil()],
        [Type.atom("module"), Type.alias("MyModule")],
      ]);

      assert.equal(
        message(struct),
        'no function clause matching in MyModule."my fun"/2',
      );
    });

    it("lists the arguments given to the failed call", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
      });

      assert.equal(
        message(struct),
        "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    :abc\n\n    # 2\n    123\n",
      );
    });

    it("keeps an argument holding a newline on one line", () => {
      const struct = structFixture({
        args: Type.list([Type.bitstring("a\nb"), Type.integer(123)]),
      });

      assert.equal(
        message(struct),
        'no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    "a\\nb"\n\n    # 2\n    123\n',
      );
    });

    it("renders the attempted clauses, marking what didn't match", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(false, ":ok"), blamedNode(true, "y")]),
            Type.list([]),
          ]),
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([blamedNode(false, "is_integer(x)")]),
          ]),
        ]),
      });

      assert.equal(
        message(struct),
        "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    :abc\n\n    # 2\n    123\n\nAttempted function clauses (showing 2 out of 2):\n\n    def my_fun(-:ok-, y)\n    def my_fun(x, y) when -is_integer(x)-\n",
      );
    });

    it("renders a private function's clauses as defp", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("defp"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([]),
          ]),
        ]),
      });

      assert.isTrue(message(struct).endsWith("    defp my_fun(x, y)\n"));
    });

    it("renders each guard of a multi-guard clause", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([
              blamedNode(false, "is_integer(x)"),
              blamedNode(true, "is_atom(x)"),
            ]),
          ]),
        ]),
      });

      assert.isTrue(
        message(struct).endsWith(
          "    def my_fun(x, y) when -is_integer(x)- when is_atom(x)\n",
        ),
      );
    });

    it("keeps a chain of ands nested in a chain of ors unparenthesized", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([
              Type.tuple([
                Type.atom("or"),
                Type.list([
                  blamedNode(false, "x == :infinity"),
                  Type.tuple([
                    Type.atom("and"),
                    Type.list([
                      blamedNode(true, "is_integer(x)"),
                      blamedNode(false, "x >= 0"),
                      blamedNode(true, "x < 9"),
                    ]),
                  ]),
                  blamedNode(false, "is_nil(x)"),
                ]),
              ]),
            ]),
          ]),
        ]),
      });

      assert.isTrue(
        message(struct).endsWith(
          "    def my_fun(x, y) when -x == :infinity- or is_integer(x) and -x >= 0- and x < 9 or -is_nil(x)-\n",
        ),
      );
    });

    it("parenthesizes a chain of ors nested in a chain of ands", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([
              Type.tuple([
                Type.atom("and"),
                Type.list([
                  Type.tuple([
                    Type.atom("or"),
                    Type.list([
                      blamedNode(true, "is_integer(x)"),
                      blamedNode(false, "is_atom(x)"),
                      blamedNode(false, "is_nil(x)"),
                    ]),
                  ]),
                  blamedNode(false, "x >= 0"),
                  blamedNode(true, "x < 9"),
                ]),
              ]),
            ]),
          ]),
        ]),
      });

      assert.isTrue(
        message(struct).endsWith(
          "    def my_fun(x, y) when (is_integer(x) or -is_atom(x)- or -is_nil(x)-) and -x >= 0- and x < 9\n",
        ),
      );
    });

    it("renders a chain of 5,000 operands", () => {
      const sources = Array.from({length: 5000}, (_value, i) => `x === ${i}`);

      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
            Type.list([
              Type.tuple([
                Type.atom("or"),
                Type.list(sources.map((source) => blamedNode(false, source))),
              ]),
            ]),
          ]),
        ]),
      });

      const expectedGuard = sources.map((source) => `-${source}-`).join(" or ");

      assert.isTrue(
        message(struct).endsWith(
          `    def my_fun(x, y) when ${expectedGuard}\n`,
        ),
      );
    });

    it("renders the operands of a chain side by side", () => {
      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list([
          Type.tuple([
            Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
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
          ]),
        ]),
      });

      assert.isTrue(
        message(struct).endsWith(
          "    def my_fun(x, y) when -x === 1- or x === 2 or -x === 3-\n",
        ),
      );
    });

    it("counts out a single clause beyond the limit", () => {
      const clause = Type.tuple([
        Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
        Type.list([]),
      ]);

      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list(Array(11).fill(clause)),
      });

      const text = message(struct);

      assert.isTrue(
        text.includes("Attempted function clauses (showing 10 out of 11):"),
      );

      assert.isTrue(text.endsWith("    ...\n    (1 clause not shown)\n"));
    });

    it("counts out multiple clauses beyond the limit", () => {
      const clause = Type.tuple([
        Type.list([blamedNode(true, "x"), blamedNode(true, "y")]),
        Type.list([]),
      ]);

      const struct = structFixture({
        args: Type.list([Type.atom("abc"), Type.integer(123)]),
        kind: Type.atom("def"),
        clauses: Type.list(Array(12).fill(clause)),
      });

      const text = message(struct);

      assert.isTrue(
        text.includes("Attempted function clauses (showing 10 out of 12):"),
      );

      assert.isTrue(text.endsWith("    ...\n    (2 clauses not shown)\n"));
    });
  });
});
