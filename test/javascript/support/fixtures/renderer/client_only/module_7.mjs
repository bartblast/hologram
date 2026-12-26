"use strict";

import {
  clauseFunFixture,
  contextFixture,
  defineFunctionFixture,
} from "../../../helpers.mjs";

import Type from "../../../../../../assets/js/type.mjs";

export function defineClientOnlyModule7Fixture() {
  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module7",
    "__props__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.list();
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module7",
    "__state__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.list([
            Type.tuple([
              Type.atom("a"),
              Type.atom("integer"),
              Type.keywordList([[Type.atom("default"), Type.integer(1)]]),
            ]),
            Type.tuple([
              Type.atom("b"),
              Type.atom("string"),
              Type.keywordList([[Type.atom("default"), Type.bitstring("abc")]]),
            ]),
            Type.tuple([Type.atom("c"), Type.atom("map"), Type.keywordList()]),
          ]);
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module7",
    "init",
    2,
    "public",
    [
      {
        params: (_context) => [
          Type.matchPlaceholder(),
          Type.variablePattern("component"),
        ],
        guards: [],
        body: (context) => {
          return context.vars.component;
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module7",
    "template",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return clauseFunFixture(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("vars")],
                guards: [],
                body: (_context) => {
                  return Type.list();
                },
              },
            ],
            contextFixture(),
          );
        },
      },
    ],
  );
}
