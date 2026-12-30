"use strict";

import {putAction, putCommand, putPage} from "../../../helpers.mjs";

import Interpreter from "../../../../../../assets/js/interpreter.mjs";
import Type from "../../../../../../assets/js/type.mjs";

/*
Based on:

defmodule Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11 do
  use Hologram.Component

  prop :puts, :list

  def init(props, component) do
    Enum.reduce(props.puts, component, fn
      :action, acc -> put_action(acc, :action_from_init)
      :command, acc -> put_command(acc, :command_from_init)
      :delayed_action, acc -> put_action(acc, name: :delayed_action_from_init, delay: 100)
      :page, acc -> put_page(acc, MyPage, a: 1)
    end)
  end

  def template do
    ~HOLO"<div>test component</div>"
  end
end
*/
export function defineClientOnlyModule11Fixture() {
  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11",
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
              Type.atom("puts"),
              Type.atom("list"),
              Type.keywordList(),
            ]),
          ]);
        },
      },
    ],
  );

  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11",
    "__state__",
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

  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11",
    "init",
    2,
    "public",
    [
      {
        params: (_context) => [
          Type.variablePattern("props"),
          Type.variablePattern("component"),
        ],
        guards: [],
        body: (context) => {
          const puts = Erlang_Maps["get/2"](
            Type.atom("puts"),
            context.vars.props,
          );

          return puts.data.reduce((component, {value}) => {
            switch (value) {
              case "action":
                return putAction(
                  component,
                  Type.actionStruct({name: Type.atom("action_from_init")}),
                );

              case "command":
                return putCommand(
                  component,
                  Type.commandStruct({name: Type.atom("command_from_init")}),
                );

              case "delayed_action":
                return putAction(
                  component,
                  Type.actionStruct({
                    name: Type.atom("delayed_action_from_init"),
                    delay: Type.integer(100),
                  }),
                );

              case "page":
                return putPage(
                  component,
                  Type.tuple([
                    Type.alias("MyPage"),
                    Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
                  ]),
                );
            }
          }, context.vars.component);
        },
      },
    ],
  );

  Interpreter.defineElixirFunction(
    "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11",
    "template",
    0,
    "public",
    [
      {
        params: (_context) => [],
        guards: [],
        body: (_context) => {
          return Type.anonymousFunction(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("vars")],
                guards: [],
                body: (_context) => {
                  return Type.list([
                    Type.tuple([
                      Type.atom("element"),
                      Type.bitstring("div"),
                      Type.list(),
                      Type.list([
                        Type.tuple([
                          Type.atom("text"),
                          Type.bitstring("test component"),
                        ]),
                      ]),
                    ]),
                  ]);
                },
              },
            ],
            {vars: {}},
          );
        },
      },
    ],
  );
}
