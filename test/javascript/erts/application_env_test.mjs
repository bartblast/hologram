"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ApplicationEnv from "../../../assets/js/erts/application_env.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("ApplicationEnv", () => {
  beforeEach(() => {
    ApplicationEnv.clear();
  });

  describe("clear()", () => {
    it("removes the values that were put", () => {
      ApplicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(1),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(ApplicationEnv.data.size, 1);

      ApplicationEnv.clear();

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(ApplicationEnv.data.size, 0);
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
