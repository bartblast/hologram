"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Application = {
  // The application a module belongs to is read from the metadata its bundle
  // registered, which happens only when client stacktraces are enabled. A module
  // with no entry - a ported Erlang module, or any module at all when the
  // setting is off - is :undefined here, the same answer the BEAM gives for a
  // module it can't place.
  // Hand-ported, not compiled: OTP's version reads the application controller's
  // ETS table ac_tab with ets:match (#2316), and nothing fills it on the client.
  // Start get_application/1
  "get_application/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseFunctionClauseError(
        "application",
        "get_application",
        1,
        [module],
      );
    }

    const app = ERTS.moduleMetadata[Interpreter.moduleExName(module)]?.app;

    return typeof app === "undefined"
      ? Type.atom("undefined")
      : Type.tuple([Type.atom("ok"), Type.atom(app)]);
  },
  // End get_application/1
  // Deps: []

  // Reads the client's application env store, as get_env/3 does. Neither the app
  // nor the key is checked, as on the BEAM, where a non-atom just isn't found.
  // Start get_env/2
  "get_env/2": (app, key) => {
    // null is no boxed term, so it can't be mistaken for a stored value, like a stored nil.
    const value = ERTS.applicationEnv.get(app, key, null);

    return value === null
      ? Type.atom("undefined")
      : Type.tuple([Type.atom("ok"), value]);
  },
  // End get_env/2
  // Deps: []

  // Start get_env/3
  "get_env/3": (app, key, defaultValue) =>
    ERTS.applicationEnv.get(app, key, defaultValue),
  // End get_env/3
  // Deps: []

  // Only :vsn is answered - the client carries each application's version, but
  // none of the rest of its specification. Every other key is :undefined, which
  // is what the BEAM answers for a key an application doesn't define, and for
  // an application it doesn't know at all.
  // Hand-ported, not compiled: OTP's version reads the application controller's
  // ETS table ac_tab with ets:match (#2316), and nothing fills it on the client.
  // Start get_key/2
  "get_key/2": (app, key) => {
    if (
      !Type.isAtom(app) ||
      !Type.isAtom(key) ||
      Type.atomToString(key) !== "vsn"
    ) {
      return Type.atom("undefined");
    }

    // The table is keyed by application names taken from atoms, so a lookup goes
    // through Object.hasOwn - an application named like an Object.prototype
    // member would otherwise resolve to the inherited value instead of nothing.
    const appName = Type.atomToString(app);

    if (!Object.hasOwn(ERTS.appVersions, appName)) {
      return Type.atom("undefined");
    }

    return Type.tuple([
      Type.atom("ok"),
      Type.charlist(ERTS.appVersions[appName]),
    ]);
  },
  // End get_key/2
  // Deps: []
};

export default Erlang_Application;
