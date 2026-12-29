"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildBadFunctionErrorMsg,
  buildErlangErrorMsg,
  buildFunctionClauseErrorMsg,
  buildKeyErrorMsg,
  buildMatchErrorMsg,
  buildMultiArgumentErrorMsg,
  buildUndefinedFunctionErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
  sinon,
} from "./helpers.mjs";

import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

import {defineModule1Fixture} from "./fixtures/router/helpers/module_1.mjs";
import {defineModule2Fixture} from "./fixtures/router/helpers/module_2.mjs";
import {defineModule5Fixture} from "./fixtures/router/helpers/module_5.mjs";
import {defineModule6Fixture} from "./fixtures/router/helpers/module_6.mjs";
import {defineModule7Fixture} from "./fixtures/router/helpers/module_7.mjs";

defineRuntimeGlobals();

defineModule1Fixture();
defineModule2Fixture();
defineModule5Fixture();
defineModule6Fixture();
defineModule7Fixture();

const module1 = Type.alias("Hologram.Test.Fixtures.Router.Helpers.Module1");
const module2 = Type.alias("Hologram.Test.Fixtures.Router.Helpers.Module2");
const module5 = Type.alias("Hologram.Test.Fixtures.Router.Helpers.Module5");
const module6 = Type.alias("Hologram.Test.Fixtures.Router.Helpers.Module6");
const module7 = Type.alias("Hologram.Test.Fixtures.Router.Helpers.Module7");

const module5Path = "/hologram-test-fixtures-router-helpers-module5";
const module7Path = "/hologram-test-fixtures-router-helpers-module7";

const keywordList = (entries) =>
  Type.keywordList(entries.map(([key, value]) => [Type.atom(key), value]));

describe("defineElixirHologramRouterHelpersModule", () => {
  describe("page_path/1", () => {
    const page_path = Elixir_Hologram_Router_Helpers["page_path/1"];

    it("module arg", () => {
      const result = page_path(module1);

      const expected = Type.bitstring(
        "/hologram-test-fixtures-router-helpers-module1",
      );

      assert.deepStrictEqual(result, expected);
    });

    it("tuple arg", () => {
      const params = Type.keywordList([
        [Type.atom("param_1"), Type.atom("abc")],
        [Type.atom("param_2"), Type.integer(123)],
      ]);

      const result = page_path(Type.tuple([module2, params]));

      const expected = Type.bitstring(
        "/hologram-test-fixtures-router-helpers-module2/abc/123",
      );

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("page_path/2", () => {
    const page_path = Elixir_Hologram_Router_Helpers["page_path/2"];

    it("valid params", () => {
      const params = Type.keywordList([
        [Type.atom("param_1"), Type.atom("abc")],
        [Type.atom("param_2"), Type.integer(123)],
      ]);

      const result = page_path(module2, params);

      const expected = Type.bitstring(
        "/hologram-test-fixtures-router-helpers-module2/abc/123",
      );

      assert.deepStrictEqual(result, expected);
    });

    it("route param whose name starts with another route param's name", () => {
      const params = Type.keywordList([
        [Type.atom("id"), Type.integer(1)],
        [Type.atom("id_slug"), Type.bitstring("journey")],
      ]);

      const result = page_path(module6, params);

      const expected = Type.bitstring(
        "/hologram-test-fixtures-router-helpers-module6/1/journey",
      );

      assert.deepStrictEqual(result, expected);
    });

    it("missing single param", () => {
      assertBoxedError(
        () =>
          page_path(
            module2,
            Type.keywordList([[Type.atom("param_2"), Type.integer(123)]]),
          ),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
      );
    });

    it("missing multiple params", () => {
      assertBoxedError(
        () => page_path(module2, Type.keywordList()),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
      );
    });

    it("extraneous single param", () => {
      const params = Type.keywordList([
        [Type.atom("param_1"), Type.atom("abc")],
        [Type.atom("param_2"), Type.integer(123)],
        [Type.atom("param_3"), Type.bitstring("xyz")],
      ]);

      assertBoxedError(
        () => page_path(module2, params),
        "ArgumentError",
        `page "Hologram.Test.Fixtures.Router.Helpers.Module2" doesn't expect "param_3" param`,
      );
    });

    it("extraneous multiple params", () => {
      const params = Type.keywordList([
        [Type.atom("param_1"), Type.atom("abc")],
        [Type.atom("param_2"), Type.integer(123)],
        [Type.atom("param_3"), Type.bitstring("xyz")],
        [Type.atom("param_4"), Type.integer(987)],
      ]);

      assertBoxedError(
        () => page_path(module2, params),
        "ArgumentError",
        `page "Hologram.Test.Fixtures.Router.Helpers.Module2" doesn't expect "param_3" param`,
      );
    });

    it("route param given nil", () => {
      const params = keywordList([
        ["param_1", Type.nil()],
        ["param_2", Type.integer(123)],
      ]);

      assertBoxedError(
        () => page_path(module2, params),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
      );
    });

    it("route param given empty string", () => {
      const params = keywordList([
        ["param_1", Type.atom("abc")],
        ["param_2", Type.bitstring("")],
      ]);

      assertBoxedError(
        () => page_path(module2, params),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_2" param',
      );
    });

    it("query params sorted by name", () => {
      const params = keywordList([
        ["q", Type.bitstring("elixir")],
        ["page", Type.integer(2)],
        ["id", Type.integer(7)],
        ["sort by&x", Type.bitstring("date")],
        ["category", Type.bitstring("news")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(
          `${module5Path}/7?category=news&page=2&q=elixir&sort%20by%26x=date`,
        ),
      );
    });

    it("query params with defaults not given", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?q=elixir`),
      );
    });

    it("query param equal to its default", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["page", Type.integer(1)],
        ["sort by&x", Type.bitstring("name")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?q=elixir`),
      );
    });

    it("query param equal to its default in string form", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["page", Type.bitstring("1")],
        ["sort by&x", Type.atom("name")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?q=elixir`),
      );
    });

    it("query param with a default given nil or empty string", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["page", Type.nil()],
        ["category", Type.bitstring("")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?q=elixir`),
      );
    });

    it("query params given as a map", () => {
      const params = Type.map([
        [Type.atom("id"), Type.integer(7)],
        [Type.atom("q"), Type.bitstring("elixir")],
        [Type.atom("page"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?page=2&q=elixir`),
      );
    });

    it("query param with a nil default given a value", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["category", Type.atom("news")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?category=news&q=elixir`),
      );
    });

    // -0.0 == 0.0, but the page casts -0.0 back with its sign.
    it("query param -0.0 with a 0.0 default", () => {
      const params = keywordList([["float_zero", Type.float(-0)]]);

      assert.deepStrictEqual(
        page_path(module7, params),
        Type.bitstring(`${module7Path}?float_zero=-0.0`),
      );
    });

    it("query param 0.0 with a 0.0 default", () => {
      const params = keywordList([["float_zero", Type.float(0)]]);

      assert.deepStrictEqual(
        page_path(module7, params),
        Type.bitstring(`${module7Path}`),
      );
    });

    it("query param -0.0 with a -0.0 default", () => {
      const params = keywordList([["negative_zero", Type.float(-0)]]);

      assert.deepStrictEqual(
        page_path(module7, params),
        Type.bitstring(`${module7Path}`),
      );
    });

    it("query param 0.0 with a -0.0 default", () => {
      const params = keywordList([["negative_zero", Type.float(0)]]);

      assert.deepStrictEqual(
        page_path(module7, params),
        Type.bitstring(`${module7Path}?negative_zero=0.0`),
      );
    });

    it("query param 0 with a -0.0 default", () => {
      const params = keywordList([["negative_zero", Type.integer(0)]]);

      assert.deepStrictEqual(
        page_path(module7, params),
        Type.bitstring(`${module7Path}?negative_zero=0`),
      );
    });

    it("URL encodes query params", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("a b&c=d")],
      ]);

      assert.deepStrictEqual(
        page_path(module5, params),
        Type.bitstring(`${module5Path}/7?q=a%20b%26c%3Dd`),
      );
    });

    it("missing required query param", () => {
      assertBoxedError(
        () => page_path(module5, keywordList([["id", Type.integer(7)]])),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param',
      );
    });

    it("required query param given nil", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.nil()],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param, got nil',
      );
    });

    // Only nil and "" count as not given, so [] gets the value type error rather than the missing
    // param error.
    it("required query param given an empty list", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.list()],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        "invalid param value type (only atom, float, integer and string types are allowed), got: []",
      );
    });

    it("route param given a list", () => {
      const params = keywordList([
        ["param_1", Type.atom("abc")],
        ["param_2", Type.list([Type.integer(1), Type.integer(2)])],
      ]);

      assertBoxedError(
        () => page_path(module2, params),
        "ArgumentError",
        "invalid param value type (only atom, float, integer and string types are allowed), got: [1, 2]",
      );
    });

    it("required query param given a tuple", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.tuple([Type.integer(1), Type.integer(2)])],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        "invalid param value type (only atom, float, integer and string types are allowed), got: {1, 2}",
      );
    });

    it("query param with a default given a map", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["category", Type.map([[Type.atom("a"), Type.integer(1)]])],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        "invalid param value type (only atom, float, integer and string types are allowed), got: %{a: 1}",
      );
    });

    // The charlist's text equals the default, so it would be left out without the type check.
    it("query param with a default given a charlist", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["sort by&x", Type.charlist("name")],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        'invalid param value type (only atom, float, integer and string types are allowed), got: ~c"name"',
      );
    });

    it("extraneous param on a page with query params", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("elixir")],
        ["utm_source", Type.bitstring("x")],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        `page "Hologram.Test.Fixtures.Router.Helpers.Module5" doesn't expect "utm_source" param`,
      );
    });

    it("required query param given empty string", () => {
      const params = keywordList([
        ["id", Type.integer(7)],
        ["q", Type.bitstring("")],
      ]);

      assertBoxedError(
        () => page_path(module5, params),
        "ArgumentError",
        'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param, got ""',
      );
    });
  });
});

it("buildArgumentErrorMsg()", () => {
  const result = buildArgumentErrorMsg(2, "my message");

  const expected =
    "errors were found at the given arguments:\n\n  * 2nd argument: my message\n";

  assert.equal(result, expected);
});

it("buildBadFunctionErrorMsg()", () => {
  const term = Type.map([
    [Type.atom("a"), Type.integer(1)],
    [Type.atom("b"), Type.integer(2)],
  ]);

  const result = buildBadFunctionErrorMsg(term);
  const expected = "expected a function, got: %{a: 1, b: 2}";

  assert.equal(result, expected);
});

it("buildErlangErrorMsg()", () => {
  const result = buildErlangErrorMsg("my message");

  assert.equal(result, "Erlang error: my message");
});

describe("buildFunctionClauseErrorMsg()", () => {
  it("no args param given", () => {
    const result = buildFunctionClauseErrorMsg("MyModule.my_fun/2");

    const expected = "no function clause matching in MyModule.my_fun/2";

    assert.equal(result, expected);
  });

  it("0 args", () => {
    const result = buildFunctionClauseErrorMsg("MyModule.my_fun/2", []);

    const expected = "no function clause matching in MyModule.my_fun/2";

    assert.equal(result, expected);
  });

  it("1 arg", () => {
    const result = buildFunctionClauseErrorMsg("MyModule.my_fun/2", [
      Type.integer(123),
    ]);

    const expected =
      "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    123\n";

    assert.equal(result, expected);
  });

  it("2 args", () => {
    const result = buildFunctionClauseErrorMsg("MyModule.my_fun/2", [
      Type.integer(123),
      Type.atom("abc"),
    ]);

    const expected =
      "no function clause matching in MyModule.my_fun/2\n\nThe following arguments were given to MyModule.my_fun/2:\n\n    # 1\n    123\n\n    # 2\n    :abc\n";

    assert.equal(result, expected);
  });
});

it("buildKeyErrorMsg()", () => {
  const key = Type.atom("c");

  const map = Type.map([
    [Type.atom("b"), Type.integer(2)],
    [Type.atom("a"), Type.integer(1)],
  ]);

  const result = buildKeyErrorMsg(key, map);
  const expected = "key :c not found in:\n\n    %{a: 1, b: 2}\n";

  assert.equal(result, expected);
});

it("buildMatchErrorMsg()", () => {
  const result = buildMatchErrorMsg(Type.atom("abc"));
  const expected = "no match of right hand side value:\n\n    :abc\n";

  assert.equal(result, expected);
});

describe("buildMultiArgumentErrorMsg()", () => {
  it("builds a bullet per entry", () => {
    const result = buildMultiArgumentErrorMsg([
      [1, "my message 1"],
      [2, "my message 2"],
    ]);

    const expected =
      "errors were found at the given arguments:\n\n  * 1st argument: my message 1\n  * 2nd argument: my message 2\n";

    assert.equal(result, expected);
  });

  it("skips entries with a nullish message", () => {
    const result = buildMultiArgumentErrorMsg([
      [1, null],
      [2, "my message"],
    ]);

    const expected =
      "errors were found at the given arguments:\n\n  * 2nd argument: my message\n";

    assert.equal(result, expected);
  });
});

describe("buildUndefinedFunctionErrorMsg", () => {
  const module = Type.alias("Aaa.Bbb");

  it("module is available", () => {
    const result = buildUndefinedFunctionErrorMsg(module, "my_fun", 2);

    const expected = "function Aaa.Bbb.my_fun/2 is undefined or private";

    assert.equal(result, expected);
  });

  it("module is not available", () => {
    const result = buildUndefinedFunctionErrorMsg(module, "my_fun", 2, false);

    const expected =
      "function Aaa.Bbb.my_fun/2 is undefined (module Aaa.Bbb is not available). Make sure the module name is correct and has been specified in full (or that an alias has been defined)";

    assert.equal(result, expected);
  });
});

describe("clauseFunFixture()", () => {
  const module = Type.alias("Aaa.ClauseFunFixture");

  const clauses = [
    {
      params: (_context) => [Type.integer(1)],
      guards: [],
      body: (_context) => Type.atom("one"),
    },
    {
      params: (_context) => [Type.variablePattern("x")],
      guards: [
        (context) => Type.boolean(Type.isAtom(context.vars.x)),
        (context) => Type.boolean(Type.isFloat(context.vars.x)),
      ],
      body: (context) =>
        Type.tuple([context.module, context.vars.x, context.vars.y]),
    },
  ];

  const y = Type.integer(9);

  const build = (name) =>
    clauseFunFixture(1, clauses, contextFixture({module, vars: {y}}), name);

  const call = (fun, arg) => Interpreter.callAnonymousFunction(fun, [arg]);

  it("runs the clause whose params match", () => {
    assert.deepStrictEqual(call(build(), Type.integer(1)), Type.atom("one"));
  });

  it("runs the clause one of whose guards is true, with the module and the vars of the given context", () => {
    for (const arg of [Type.atom("a"), Type.float(1.5)]) {
      assert.deepStrictEqual(call(build(), arg), Type.tuple([module, arg, y]));
    }
  });

  it("leaves the given context as it is", () => {
    const context = contextFixture({module, vars: {y}});
    call(clauseFunFixture(1, clauses, context), Type.atom("a"));

    assert.deepStrictEqual(context.vars, {y});
  });

  it("raises FunctionClauseError when no clause matches", () => {
    assertBoxedError(
      () => call(build("-my_fun/0-fun-0-"), Type.integer(2)),
      "FunctionClauseError",
      buildFunctionClauseErrorMsg(
        "anonymous fn/1 in Aaa.ClauseFunFixture.my_fun/0",
        [Type.integer(2)],
      ),
    );
  });

  it("builds a different fun each time", () => {
    assert.isFalse(Interpreter.isStrictlyEqual(build(), build()));
  });
});

describe("defineFunctionFixture()", () => {
  const moduleProxy = () => globalThis.Elixir_Aaa_DefineFunctionFixture;

  const myFun = (arg) => moduleProxy()["my_fun/1"](arg);

  const define = (visibility) =>
    defineFunctionFixture(
      "Aaa.DefineFunctionFixture",
      "my_fun",
      1,
      visibility,
      [
        {
          params: (_context) => [Type.integer(1)],
          guards: [],
          body: (_context) => Type.atom("one"),
        },
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [
            (context) => Type.boolean(Type.isAtom(context.vars.x)),
            (context) => Type.boolean(Type.isFloat(context.vars.x)),
          ],
          body: (context) => Type.tuple([context.module, context.vars.x]),
        },
      ],
    );

  beforeEach(() => define("public"));

  afterEach(() => {
    delete globalThis.Elixir_Aaa_DefineFunctionFixture;
  });

  it("runs the clause whose params match", () => {
    assert.deepStrictEqual(myFun(Type.integer(1)), Type.atom("one"));
  });

  it("runs the clause one of whose guards is true, with the module and the vars in its context", () => {
    const module = Type.alias("Aaa.DefineFunctionFixture");

    for (const arg of [Type.atom("a"), Type.float(1.5)]) {
      assert.deepStrictEqual(myFun(arg), Type.tuple([module, arg]));
    }
  });

  it("raises FunctionClauseError when no clause matches", () => {
    assertBoxedError(
      () => myFun(Type.integer(2)),
      "FunctionClauseError",
      buildFunctionClauseErrorMsg("Aaa.DefineFunctionFixture.my_fun/1", [
        Type.integer(2),
      ]),
    );
  });

  it("exports a public function", () => {
    assert.isTrue(moduleProxy().__exports__.has("my_fun/1"));
  });

  it("doesn't export a private function", () => {
    delete globalThis.Elixir_Aaa_DefineFunctionFixture;
    define("private");

    assert.isFalse(moduleProxy().__exports__.has("my_fun/1"));
  });
});

describe("defineRuntimeGlobals()", () => {
  it("registers the names of the modules and their functions as atoms", () => {
    const atom = sinon.spy(Type, "atom");

    try {
      defineRuntimeGlobals();

      sinon.assert.calledWithExactly(atom, "erlang");
      sinon.assert.calledWithExactly(atom, "erl_erts_errors");
      sinon.assert.calledWithExactly(atom, "Elixir.Hologram.Router.Helpers");

      // From "//2", "binary_to_atom/2" and "apply@async/2".
      sinon.assert.calledWithExactly(atom, "/");
      sinon.assert.calledWithExactly(atom, "binary_to_atom");
      sinon.assert.calledWithExactly(atom, "apply");
      sinon.assert.neverCalledWith(atom, "apply@async");
    } finally {
      atom.restore();
    }
  });
});

describe("Exception.normalize/3 stub", () => {
  const stacktrace = Type.list([
    Type.tuple([
      Type.atom("my_module"),
      Type.atom("my_fun"),
      Type.list([Type.integer(1)]),
      Type.keywordList([
        [
          Type.atom("error_info"),
          Type.map([[Type.atom("module"), Type.atom("my_formatter")]]),
        ],
      ]),
    ]),
  ]);

  const normalize = () =>
    globalThis.Elixir_Exception["normalize/3"](
      Type.atom("error"),
      Type.atom("badarg"),
      stacktrace,
    );

  afterEach(() => {
    delete globalThis.Erlang_My_Formatter;
  });

  it("uses the details the formatter gives", () => {
    globalThis.Erlang_My_Formatter = {
      "format_error/2": () =>
        Type.map([[Type.integer(1), Type.bitstring("my detail")]]),
    };

    assert.deepStrictEqual(
      normalize(),
      Type.errorStruct(
        "ArgumentError",
        buildMultiArgumentErrorMsg([[1, "my detail"]]),
      ),
    );
  });

  it("gives no details when the formatter raises a boxed error", () => {
    globalThis.Erlang_My_Formatter = {
      "format_error/2": () =>
        Interpreter.raiseArgumentError("my formatter error"),
    };

    assert.deepStrictEqual(
      normalize(),
      Type.errorStruct("ArgumentError", "argument error"),
    );
  });

  it("lets a throw of the formatter through", () => {
    const thrown = new HologramBoxedError(Type.atom("x"), Type.atom("throw"));

    globalThis.Erlang_My_Formatter = {
      "format_error/2": () => {
        throw thrown;
      },
    };

    assert.throw(normalize, thrown);
  });

  it("lets a JS error of the formatter through", () => {
    globalThis.Erlang_My_Formatter = {
      "format_error/2": () => {
        throw new TypeError("my JS error");
      },
    };

    assert.throw(normalize, TypeError, "my JS error");
  });
});
