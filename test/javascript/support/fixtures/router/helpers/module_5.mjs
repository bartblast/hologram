"use strict";

import Interpreter from "../../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../../assets/js/type.mjs";

export function defineModule5Fixture() {
  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Router.Helpers.Module5",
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
                Type.atom("sort by&x"),
                Type.atom("string"),
                Type.keywordList([
                  [Type.atom("default"), Type.bitstring("name")],
                ]),
              ]),
              Type.tuple([
                Type.atom("category"),
                Type.atom("string"),
                Type.keywordList([[Type.atom("default"), Type.nil()]]),
              ]),
              Type.tuple([Type.atom("q"), Type.atom("string"), Type.list()]),
              Type.tuple([Type.atom("id"), Type.atom("integer"), Type.list()]),
              Type.tuple([
                Type.atom("page"),
                Type.atom("integer"),
                Type.keywordList([[Type.atom("default"), Type.integer(1)]]),
              ]),
            ]),
          );
        },
      },
    ],
  );

  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Router.Helpers.Module5",
    "__route__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.bitstring(
            "/hologram-test-fixtures-router-helpers-module5/:id",
          );
        },
      },
    ],
  );
}
