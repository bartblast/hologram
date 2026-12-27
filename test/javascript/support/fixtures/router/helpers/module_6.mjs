"use strict";

import {defineFunctionFixture} from "../../../helpers.mjs";

import Type from "../../../../../../assets/js/type.mjs";

export function defineModule6Fixture() {
  defineFunctionFixture(
    "Hologram.Test.Fixtures.Router.Helpers.Module6",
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
                Type.atom("id_slug"),
                Type.atom("string"),
                Type.list(),
              ]),
              Type.tuple([Type.atom("id"), Type.atom("integer"), Type.list()]),
            ]),
          );
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Router.Helpers.Module6",
    "__route__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.bitstring(
            "/hologram-test-fixtures-router-helpers-module6/:id/:id_slug",
          );
        },
      },
    ],
  );
}
