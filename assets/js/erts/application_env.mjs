/* eslint-disable hologram/no-term-field-access -- the class's own lookup Maps, not terms */

"use strict";

import Type from "../type.mjs";

export default class ApplicationEnv {
  // Called with the changes, each as [app, key, value], before put(), putAll() and delete() make them. A
  // value of null stands for a delete. When it raises, none of the changes is made. Null in an app without
  // web workers. See SharedState.
  static changeHook = null;

  // Encoded app -> Map of encoded key -> [key, value], null until first used.
  static #dataValue = null;

  // Public for easier testing
  // Lazy getter to avoid circular dependency with Type.
  static get data() {
    $.#dataValue ??= new Map([
      [Type.encodeMapKey(Type.atom("elixir")), $.#buildElixirEnv()],
      [Type.encodeMapKey(Type.atom("logger")), $.#buildLoggerEnv()],
    ]);

    return $.#dataValue;
  }

  // Goes back to the env the client starts with.
  static clear() {
    $.#dataValue = null;
  }

  static delete(app, key) {
    $.changeHook?.([[app, key, null]]);
    $.deleteLocal(app, key);
  }

  // Changes only this thread's copy.
  static deleteLocal(app, key) {
    $.data.get(Type.encodeMapKey(app))?.delete(Type.encodeMapKey(key));
  }

  static get(app, key, defaultValue) {
    const entry = $.data
      .get(Type.encodeMapKey(app))
      ?.get(Type.encodeMapKey(key));

    return entry ? entry[1] : defaultValue;
  }

  // The order is the one the keys were put in, whereas on the BEAM it's unspecified.
  static getAll(app) {
    const entries = $.data.get(Type.encodeMapKey(app))?.values() ?? [];

    return Type.list(Array.from(entries, (entry) => Type.tuple(entry)));
  }

  static put(app, key, value) {
    $.putAll([[app, key, value]]);
  }

  // Puts all the entries, each given as [app, key, value], or none when one of them can't be shared with
  // the web workers.
  static putAll(entries) {
    $.changeHook?.(entries);
    entries.forEach((entry) => $.putLocal(...entry));
  }

  // Changes only this thread's copy.
  static putLocal(app, key, value) {
    const encodedApp = Type.encodeMapKey(app);

    if (!$.data.has(encodedApp)) {
      $.data.set(encodedApp, new Map());
    }

    $.data.get(encodedApp).set(Type.encodeMapKey(key), [key, value]);
  }

  // The env the :elixir application starts with, taken from elixir.app - the same in every
  // supported Elixir version. A running node also has :ansi_enabled, which it sets at boot. It's
  // left out, since its value would change what IO.ANSI.enabled?/0 returns.
  static #buildElixirEnv() {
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

    const dbgCallback = Type.tuple([
      Type.alias("Macro"),
      Type.atom("dbg"),
      Type.list(),
    ]);

    return $.#buildEnv([
      ["ansi_syntax_colors", Type.keywordList(syntaxColors)],
      ["check_endianness", Type.boolean(true)],
      ["dbg_callback", dbgCallback],
      ["time_zone_database", Type.alias("Calendar.UTCOnlyTimeZoneDatabase")],
    ]);
  }

  // Takes each key as a string with its value.
  static #buildEnv(pairs) {
    return new Map(
      pairs.map(([name, value]) => {
        const key = Type.atom(name);
        return [Type.encodeMapKey(key), [key, value]];
      }),
    );
  }

  // The values of the :logger application's default env that the code of Logger reads on the client, taken
  // from logger.app. The other ones are for the server's handler and for its start. The logger table
  // names the same translators (see ets_tables.mjs).
  static #buildLoggerEnv() {
    const translator = Type.tuple([
      Type.alias("Logger.Translator"),
      Type.atom("translate"),
    ]);

    return $.#buildEnv([
      ["translator_inspect_opts", Type.list()],
      ["translators", Type.list([translator])],
      ["truncate", Type.integer(8096)],
      ["utc_log", Type.boolean(false)],
    ]);
  }
}

const $ = ApplicationEnv;
