"use strict";

import {clauseFunFixture, defineFunctionFixture} from "../../helpers.mjs";

import Interpreter from "../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../assets/js/type.mjs";

export function defineModule147Fixture() {
  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module147",
    "__props__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.list([]);
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module147",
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
                      Type.atom("component"),
                      Type.alias(
                        "Hologram.Test.Fixtures.Template.Renderer.Module148",
                      ),
                      Type.list(),
                      Type.list([
                        Type.tuple([
                          Type.atom("element"),
                          Type.bitstring("div"),
                          Type.list(),
                          Type.list([
                            Type.tuple([
                              Type.atom("element"),
                              Type.bitstring("svg"),
                              Type.list(),
                              Type.list([
                                Type.tuple([
                                  Type.atom("element"),
                                  Type.bitstring("slot"),
                                  Type.list(),
                                  Type.list(),
                                ]),
                              ]),
                            ]),
                          ]),
                        ]),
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
