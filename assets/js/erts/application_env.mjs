/* eslint-disable hologram/no-term-field-access -- the class's own lookup Maps, not terms */

"use strict";

import Type from "../type.mjs";

export default class ApplicationEnv {
  // Nested Map: app_string -> key_string -> value
  // Public for easier testing
  static data = new Map();

  // The env the :elixir application starts with, taken from elixir.app - the same in every
  // supported Elixir version. The other two keys defined there, :check_endianness and
  // :dbg_callback, are left out, since they are read only when the VM boots or code compiles.
  // Lazy getter to avoid circular dependency with Type.
  static #defaultsValue = null;
  static get #DEFAULTS() {
    if (!$.#defaultsValue) {
      const syntaxColors = [
        ["atom", "cyan"],
        ["binary", "default_color"],
        ["boolean", "magenta"],
        ["charlist", "yellow"],
        ["list", "default_color"],
        ["map", "default_color"],
        ["nil", "magenta"],
        ["number", "yellow"],
        ["string", "green"],
        ["tuple", "default_color"],
        ["variable", "light_cyan"],
        ["call", "default_color"],
        ["operator", "default_color"],
      ].map(([name, color]) => [Type.atom(name), Type.atom(color)]);

      const elixirEnv = new Map([
        [
          Type.encodeMapKey(Type.atom("ansi_syntax_colors")),
          Type.keywordList(syntaxColors),
        ],
        [
          Type.encodeMapKey(Type.atom("time_zone_database")),
          Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
        ],
      ]);

      $.#defaultsValue = new Map([
        [Type.encodeMapKey(Type.atom("elixir")), elixirEnv],
      ]);
    }

    return $.#defaultsValue;
  }

  // Drops only what was put - the defaults stay.
  static clear() {
    $.data = new Map();
  }

  static get(app, key, defaultValue) {
    const encodedApp = Type.encodeMapKey(app);
    const encodedKey = Type.encodeMapKey(key);

    for (const env of [$.data, $.#DEFAULTS]) {
      const appData = env.get(encodedApp);

      if (appData?.has(encodedKey)) {
        return appData.get(encodedKey);
      }
    }

    return defaultValue;
  }

  static put(app, key, value) {
    const encodedApp = Type.encodeMapKey(app);

    if (!$.data.has(encodedApp)) {
      $.data.set(encodedApp, new Map());
    }

    const encodedKey = Type.encodeMapKey(key);
    $.data.get(encodedApp).set(encodedKey, value);
  }
}

const $ = ApplicationEnv;
