"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Init = {
  // Note: The JS implementation returns hardcoded values for security reasons:
  // - :home returns {:ok, [[~c"/"]]}
  // - :progname returns {:ok, [[~c"hologram"]]}
  // - :root returns {:ok, [[~c"/"]]}
  // - :nocookie and :no_epmd return {:ok, [[]]}, as on a BEAM started with them, since a browser has
  //   no cookie file and no epmd
  // - Any other flag returns :error
  // get_arguments/0 returns the same flags, in the order the BEAM lists them.
  // Hand-ported, not compiled: OTP's version asks the init process, which the client doesn't run.
  // Start get_argument/1
  "get_argument/1": (flag) => {
    if (!Type.isAtom(flag)) {
      return Type.atom("error");
    }

    const flagValue = Type.atomToString(flag);

    if (flagValue === "home") {
      return Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("/")])]),
      ]);
    }

    if (flagValue === "progname") {
      return Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("hologram")])]),
      ]);
    }

    if (flagValue === "root") {
      return Type.tuple([
        Type.atom("ok"),
        Type.list([Type.list([Type.charlist("/")])]),
      ]);
    }

    if (flagValue === "nocookie" || flagValue === "no_epmd") {
      return Type.tuple([Type.atom("ok"), Type.list([Type.list()])]);
    }

    return Type.atom("error");
  },
  // End get_argument/1
  // Deps: []

  // See the note above get_argument/1.
  // Start get_arguments/0
  "get_arguments/0": () =>
    Type.list([
      Type.tuple([Type.atom("root"), Type.list([Type.charlist("/")])]),
      Type.tuple([
        Type.atom("progname"),
        Type.list([Type.charlist("hologram")]),
      ]),
      Type.tuple([Type.atom("home"), Type.list([Type.charlist("/")])]),
      Type.tuple([Type.atom("nocookie"), Type.list()]),
      Type.tuple([Type.atom("no_epmd"), Type.list()]),
    ]),
  // End get_arguments/0
  // Deps: []
};

export default Erlang_Init;
