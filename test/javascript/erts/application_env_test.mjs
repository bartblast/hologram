"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ApplicationEnv from "../../../assets/js/erts/application_env.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("ApplicationEnv", () => {
  beforeEach(() => {
    ApplicationEnv.clear();
  });

  describe("changeHook", () => {
    const app = Type.atom("my_app");
    const key = Type.atom("my_key");
    const otherKey = Type.atom("my_other_key");
    const [a, b, c] = [1, 2, 3].map((value) => Type.integer(value));

    afterEach(() => {
      ApplicationEnv.changeHook = null;
    });

    it("is called only by put(), putAll() and delete(), before the changes", () => {
      const calls = [];

      ApplicationEnv.changeHook = (changes) =>
        calls.push([changes, ApplicationEnv.get(app, key, null)]);

      ApplicationEnv.put(app, key, a);
      ApplicationEnv.putLocal(app, key, b);
      ApplicationEnv.delete(app, key);
      ApplicationEnv.putLocal(app, key, c);
      ApplicationEnv.deleteLocal(app, key);

      assert.isNull(ApplicationEnv.get(app, key, null));

      const entries = [
        [app, key, a],
        [app, otherKey, b],
      ];

      ApplicationEnv.putAll(entries);

      assert.deepStrictEqual(calls, [
        [[[app, key, a]], null],
        [[[app, key, null]], b],
        [entries, null],
      ]);
    });

    it("stops all the changes when it raises", () => {
      ApplicationEnv.put(app, key, a);

      ApplicationEnv.changeHook = () => {
        throw new Error("my_error");
      };

      const entries = [
        [app, otherKey, b],
        [app, key, c],
      ];

      assert.throws(() => ApplicationEnv.put(app, key, b), "my_error");
      assert.throws(() => ApplicationEnv.putAll(entries), "my_error");
      assert.strictEqual(ApplicationEnv.get(app, key, null), a);
      assert.isNull(ApplicationEnv.get(app, otherKey, null));
    });
  });

  describe("clear()", () => {
    it("removes the values that were put", () => {
      ApplicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(1),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(ApplicationEnv.data.size, 3);

      ApplicationEnv.clear();

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(ApplicationEnv.data.size, 2);
    });

    it("brings back a default that was overwritten", () => {
      ApplicationEnv.put(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.alias("MyDatabase"),
      );

      ApplicationEnv.clear();

      const result = ApplicationEnv.get(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.nil(),
      );

      assert.deepStrictEqual(
        result,
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      );
    });

    it("brings back a default that was deleted", () => {
      const app = Type.atom("elixir");
      const key = Type.atom("time_zone_database");

      ApplicationEnv.delete(app, key);
      ApplicationEnv.clear();

      assert.deepStrictEqual(
        ApplicationEnv.get(app, key, Type.nil()),
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      );
    });
  });

  describe("delete()", () => {
    it("removes a key that was put", () => {
      const app = Type.atom("my_app");
      ApplicationEnv.put(app, Type.atom("key_1"), Type.integer(1));
      ApplicationEnv.put(app, Type.atom("key_2"), Type.integer(2));

      ApplicationEnv.delete(app, Type.atom("key_1"));

      assert.deepStrictEqual(
        ApplicationEnv.get(app, Type.atom("key_1"), Type.nil()),
        Type.nil(),
      );

      assert.deepStrictEqual(
        ApplicationEnv.get(app, Type.atom("key_2"), Type.nil()),
        Type.integer(2),
      );
    });

    it("removes a default", () => {
      const app = Type.atom("elixir");
      const key = Type.atom("time_zone_database");

      ApplicationEnv.delete(app, key);

      assert.deepStrictEqual(
        ApplicationEnv.get(app, key, Type.nil()),
        Type.nil(),
      );
    });

    it("does nothing when the key doesn't exist", () => {
      const app = Type.atom("my_app");
      ApplicationEnv.put(app, Type.atom("my_key"), Type.integer(1));

      ApplicationEnv.delete(app, Type.atom("other_key"));

      assert.deepStrictEqual(
        ApplicationEnv.getAll(app),
        Type.keywordList([[Type.atom("my_key"), Type.integer(1)]]),
      );
    });

    it("does nothing when the app doesn't exist", () => {
      const app = Type.atom("my_app");

      ApplicationEnv.delete(app, Type.atom("my_key"));

      assert.deepStrictEqual(ApplicationEnv.getAll(app), Type.list());
    });
  });

  describe("get()", () => {
    it("returns value when app and key exist", () => {
      const value = Type.integer(42);
      ApplicationEnv.put(Type.atom("my_app"), Type.atom("my_key"), value);

      const result = ApplicationEnv.get(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.atom("default"),
      );

      assert.deepStrictEqual(result, value);
    });

    it("returns default when app doesn't exist", () => {
      const defaultValue = Type.atom("default");

      const result = ApplicationEnv.get(
        Type.atom("my_app"),
        Type.atom("my_key"),
        defaultValue,
      );

      assert.deepStrictEqual(result, defaultValue);
    });

    it("returns default when key doesn't exist", () => {
      ApplicationEnv.put(
        Type.atom("my_app"),
        Type.atom("other_key"),
        Type.integer(1),
      );

      const defaultValue = Type.atom("default");

      const result = ApplicationEnv.get(
        Type.atom("my_app"),
        Type.atom("my_key"),
        defaultValue,
      );

      assert.deepStrictEqual(result, defaultValue);
    });

    it("returns the default :ansi_syntax_colors of :elixir", () => {
      const result = ApplicationEnv.get(
        Type.atom("elixir"),
        Type.atom("ansi_syntax_colors"),
        Type.nil(),
      );

      const expected = Type.keywordList([
        [Type.atom("atom"), Type.atom("cyan")],
        [Type.atom("binary"), Type.atom("default_color")],
        [Type.atom("boolean"), Type.atom("magenta")],
        [Type.atom("charlist"), Type.atom("yellow")],
        [Type.atom("list"), Type.atom("default_color")],
        [Type.atom("map"), Type.atom("default_color")],
        [Type.atom("nil"), Type.atom("magenta")],
        [Type.atom("number"), Type.atom("yellow")],
        [Type.atom("string"), Type.atom("green")],
        [Type.atom("tuple"), Type.atom("default_color")],
        [Type.atom("variable"), Type.atom("light_cyan")],
        [Type.atom("call"), Type.atom("default_color")],
        [Type.atom("operator"), Type.atom("default_color")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns the default :time_zone_database of :elixir", () => {
      const result = ApplicationEnv.get(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.nil(),
      );

      assert.deepStrictEqual(
        result,
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      );
    });

    it("returns a default when another key of the same app was put", () => {
      ApplicationEnv.put(
        Type.atom("elixir"),
        Type.atom("other_key"),
        Type.integer(1),
      );

      const result = ApplicationEnv.get(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.nil(),
      );

      assert.deepStrictEqual(
        result,
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      );
    });
  });

  describe("getAll()", () => {
    it("returns an empty list when the app doesn't exist", () => {
      assert.deepStrictEqual(
        ApplicationEnv.getAll(Type.atom("my_app")),
        Type.list(),
      );
    });

    it("returns the keys with their values", () => {
      const app = Type.atom("my_app");
      ApplicationEnv.put(app, Type.atom("key_1"), Type.integer(1));
      ApplicationEnv.put(app, Type.atom("key_2"), Type.nil());
      ApplicationEnv.put(Type.atom("other_app"), Type.atom("key_3"), app);

      assert.deepStrictEqual(
        ApplicationEnv.getAll(app),
        Type.keywordList([
          [Type.atom("key_1"), Type.integer(1)],
          [Type.atom("key_2"), Type.nil()],
        ]),
      );
    });

    it("returns a key that is not an atom", () => {
      const app = Type.atom("my_app");
      const key = Type.bitstring("my_key");
      ApplicationEnv.put(app, key, Type.integer(1));

      assert.deepStrictEqual(
        ApplicationEnv.getAll(app),
        Type.list([Type.tuple([key, Type.integer(1)])]),
      );
    });

    it("leaves out a deleted key", () => {
      const app = Type.atom("my_app");
      ApplicationEnv.put(app, Type.atom("key_1"), Type.integer(1));
      ApplicationEnv.put(app, Type.atom("key_2"), Type.integer(2));
      ApplicationEnv.delete(app, Type.atom("key_1"));

      assert.deepStrictEqual(
        ApplicationEnv.getAll(app),
        Type.keywordList([[Type.atom("key_2"), Type.integer(2)]]),
      );
    });

    it("returns an overwritten key once, with the new value", () => {
      const app = Type.atom("my_app");
      const key = Type.atom("my_key");
      ApplicationEnv.put(app, key, Type.integer(1));
      ApplicationEnv.put(app, key, Type.integer(2));

      assert.deepStrictEqual(
        ApplicationEnv.getAll(app),
        Type.keywordList([[key, Type.integer(2)]]),
      );
    });

    // The "default env of :elixir" test in test/elixir/hologram/ex_js_consistency/erlang/application_test.exs
    // checks the same list against elixir.app. Always update both together.
    it("returns the default env of :elixir", () => {
      const syntaxColors = Type.keywordList([
        [Type.atom("atom"), Type.atom("cyan")],
        [Type.atom("binary"), Type.atom("default_color")],
        [Type.atom("boolean"), Type.atom("magenta")],
        [Type.atom("charlist"), Type.atom("yellow")],
        [Type.atom("list"), Type.atom("default_color")],
        [Type.atom("map"), Type.atom("default_color")],
        [Type.atom("nil"), Type.atom("magenta")],
        [Type.atom("number"), Type.atom("yellow")],
        [Type.atom("string"), Type.atom("green")],
        [Type.atom("tuple"), Type.atom("default_color")],
        [Type.atom("variable"), Type.atom("light_cyan")],
        [Type.atom("call"), Type.atom("default_color")],
        [Type.atom("operator"), Type.atom("default_color")],
      ]);

      const expected = Type.keywordList([
        [Type.atom("ansi_syntax_colors"), syntaxColors],
        [Type.atom("check_endianness"), Type.boolean(true)],
        [
          Type.atom("dbg_callback"),
          Type.tuple([Type.alias("Macro"), Type.atom("dbg"), Type.list()]),
        ],
        [
          Type.atom("time_zone_database"),
          Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
        ],
      ]);

      assert.deepStrictEqual(
        ApplicationEnv.getAll(Type.atom("elixir")),
        expected,
      );
    });

    // The "default env of :logger" test in test/elixir/hologram/ex_js_consistency/erlang/application_test.exs
    // checks the same list against logger.app. Always update both together.
    it("returns the default env of :logger", () => {
      const translator = Type.tuple([
        Type.alias("Logger.Translator"),
        Type.atom("translate"),
      ]);

      const expected = Type.keywordList([
        [Type.atom("translator_inspect_opts"), Type.list()],
        [Type.atom("translators"), Type.list([translator])],
        [Type.atom("truncate"), Type.integer(8096)],
        [Type.atom("utc_log"), Type.boolean(false)],
      ]);

      assert.deepStrictEqual(
        ApplicationEnv.getAll(Type.atom("logger")),
        expected,
      );
    });
  });

  describe("put()", () => {
    it("wins over a default", () => {
      ApplicationEnv.put(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.alias("MyDatabase"),
      );

      const result = ApplicationEnv.get(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.nil(),
      );

      assert.deepStrictEqual(result, Type.alias("MyDatabase"));
    });

    it("stores values for different apps", () => {
      ApplicationEnv.put(Type.atom("app_1"), Type.atom("key"), Type.integer(1));
      ApplicationEnv.put(Type.atom("app_2"), Type.atom("key"), Type.integer(2));

      assert.deepStrictEqual(
        ApplicationEnv.get(Type.atom("app_1"), Type.atom("key"), Type.nil()),
        Type.integer(1),
      );

      assert.deepStrictEqual(
        ApplicationEnv.get(Type.atom("app_2"), Type.atom("key"), Type.nil()),
        Type.integer(2),
      );
    });

    it("overwrites existing value for the same app and key", () => {
      ApplicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(1),
      );
      ApplicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(2),
      );

      assert.deepStrictEqual(
        ApplicationEnv.get(
          Type.atom("my_app"),
          Type.atom("my_key"),
          Type.nil(),
        ),
        Type.integer(2),
      );
    });
  });
});
