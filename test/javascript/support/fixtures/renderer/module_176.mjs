"use strict";

import {defineFunctionFixture} from "../../helpers.mjs";

import Interpreter from "../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../assets/js/type.mjs";

const FILE = "test/elixir/support/fixtures/template/renderer/module_176.ex";

export function defineModule176Fixture() {
  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module176",
    "__props__",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return (
            Interpreter.setFrameLocation(FILE, 1),
            Elixir_Enum["reverse/1"](Type.list([]))
          );
        },
      },
    ],
  );

  defineFunctionFixture(
    "Hologram.Test.Fixtures.Template.Renderer.Module176",
    "template",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (context) => {
          globalThis.Hologram.return = Type.anonymousFunction(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("vars_0")],
                guards: [],
                body: (context) => {
                  (Interpreter.setFrameLocation(FILE, 6),
                    Interpreter.matchOperator(
                      context.vars.vars_0,
                      Type.matchPlaceholder(),
                      context,
                    ));
                  Interpreter.updateVarsToMatchedValues(context);
                  return Type.list([
                    Type.tuple([Type.atom("text"), Type.bitstring("b = ")]),
                    Type.tuple([
                      Type.atom("expression"),
                      Type.tuple([
                        (Interpreter.setFrameLocation(FILE, 1),
                        Interpreter.dotOperator(
                          (Interpreter.setFrameLocation(FILE, 1),
                          Erlang_Maps["from_list/1"](Type.list([]))),
                          Type.atom("b"),
                        )),
                      ]),
                    ]),
                  ]);
                },
                line: 6,
              },
            ],
            context,
            "-template/0-fun-0-",
          );
          Interpreter.updateVarsToMatchedValues(context);
          return globalThis.Hologram.return;
        },
      },
    ],
  );
}
