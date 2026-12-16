"use strict";

import Interpreter from "../../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../../assets/js/type.mjs";

export function defineModule7Fixture() {
  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Router.Helpers.Module7",
    "__params__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Elixir_Enum["reverse/1"](
            Type.list([
              Type.tuple([
                Type.atom("negative_zero"),
                Type.atom("float"),
                Type.keywordList([[Type.atom("default"), Type.float(-0)]]),
              ]),
              Type.tuple([
                Type.atom("float_zero"),
                Type.atom("float"),
                Type.keywordList([[Type.atom("default"), Type.float(0)]]),
              ]),
            ]),
          );
        },
      },
    ],
  );

  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Router.Helpers.Module7",
    "__route__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.bitstring(
            "/hologram-test-fixtures-router-helpers-module7",
          );
        },
      },
    ],
  );
}
