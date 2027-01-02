"use strict";

import Config from "../config.mjs";
import MemoryStorage from "../memory_storage.mjs";
import Type from "../type.mjs";

// The primary level of OTP's logger, which Elixir's Logger sets when its application starts. The client
// doesn't start that application, so the runtime sets the level itself.
export default class LogLevel {
  // The numbers logger_config has for the levels, see logger_internal.hrl in OTP's kernel.
  static #NUMBERS = {
    none: -1,
    emergency: 0,
    alert: 1,
    critical: 2,
    error: 3,
    warning: 4,
    notice: 5,
    info: 6,
    debug: 7,
    all: 10,
  };

  // Puts the app's level in the persistent term that logger_config reads the primary level from. Keeps
  // a level that is there already.
  static install() {
    const term = Type.tuple([
      Type.atom("logger_config"),
      Type.atom("$primary_config$"),
    ]);

    const key = Type.encodeHashedKey(term);

    if (MemoryStorage.get(key) === null) {
      const number = Type.integer($.#NUMBERS[Config.logLevel()]);
      MemoryStorage.put(key, Type.tuple([term, number]));
    }
  }
}

const $ = LogLevel;
