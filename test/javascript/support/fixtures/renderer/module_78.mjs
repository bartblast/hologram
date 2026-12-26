"use strict";

import {clauseFunFixture, defineFunctionFixture} from "../../helpers.mjs";

import Interpreter from "../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../assets/js/type.mjs";

export function defineModule78Fixture() {
  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module78",
    "__props__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.list([
            Type.tuple([
              Type.atom("aaa"),
              Type.atom("integer"),
              Type.list([
                Type.tuple([
                  Type.atom("from_context"),
                  Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
                ]),
                Type.tuple([Type.atom("default"), Type.integer(987)]),
              ]),
            ]),
          ]);
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module78",
    "template",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (context) => {
          globalThis.Hologram.return = clauseFunFixture(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("vars")],
                guards: [],
                body: (context) => {
                  Interpreter.matchOperator(
                    context.vars.vars,
                    Type.matchPlaceholder(),
                    context,
                  );
                  Interpreter.updateVarsToMatchedValues(context);
                  return Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("prop_aaa = "),
                    ]),
                    Type.tuple([
                      Type.atom("expression"),
                      Type.tuple([
                        Interpreter.dotOperator(
                          context.vars.vars,
                          Type.atom("aaa"),
                        ),
                      ]),
                    ]),
                  ]);
                },
              },
            ],
            context,
          );
          Interpreter.updateVarsToMatchedValues(context);
          return globalThis.Hologram.return;
        },
      },
    ],
  );
}
