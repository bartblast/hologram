/* eslint-disable hologram/no-term-field-access -- the MemoryStorage module object, not terms */
"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import LogLevel from "../../../assets/js/erts/log_level.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import SharedState from "../../../assets/js/erts/shared_state.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("LogLevel", () => {
  describe("install()", () => {
    const key = Type.tuple([
      Type.atom("logger_config"),
      Type.atom("$primary_config$"),
    ]);

    let config, data;

    const primaryLevel = () => Erlang_Persistent_Term["get/1"](key);

    beforeEach(() => {
      config = globalThis.Hologram.config;
      data = MemoryStorage.data;
      MemoryStorage.data = {};
    });

    afterEach(() => {
      globalThis.Hologram.config = config;
      MemoryStorage.data = data;
    });

    // The numbers are the ones of logger_config:level_to_int/1.
    for (const [name, number] of [
      ["none", -1],
      ["emergency", 0],
      ["alert", 1],
      ["critical", 2],
      ["error", 3],
      ["warning", 4],
      ["notice", 5],
      ["info", 6],
      ["debug", 7],
      ["all", 10],
    ]) {
      it(`sets the ${name} level`, () => {
        globalThis.Hologram.config = {logLevel: name};
        LogLevel.install();

        assert.deepStrictEqual(primaryLevel(), Type.integer(number));
      });
    }

    it("is in what a new worker starts with", () => {
      globalThis.Hologram.config = {logLevel: "warning"};
      SharedState.install();

      try {
        LogLevel.install();
        const snapshot = SharedState.snapshot();

        MemoryStorage.data = {};
        SharedState.restore(snapshot);
      } finally {
        SharedState.reset();
      }

      assert.deepStrictEqual(primaryLevel(), Type.integer(4));
    });

    it("keeps a level that is set already", () => {
      Erlang_Persistent_Term["put/2"](key, Type.integer(3));

      globalThis.Hologram.config = {logLevel: "debug"};
      LogLevel.install();

      assert.deepStrictEqual(primaryLevel(), Type.integer(3));
    });
  });
});
