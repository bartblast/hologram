"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/type_test.exs
// Always update both together.
describe("Type", () => {
  it("action struct", () => {
    assert.deepStrictEqual(
      Type.actionStruct(),
      Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Component.Action")],
        [Type.atom("name"), Type.nil()],
        [Type.atom("params"), Type.map()],
        [Type.atom("target"), Type.nil()],
        [Type.atom("delay"), Type.integer(0)],
      ]),
    );
  });

  it("command struct", () => {
    assert.deepStrictEqual(
      Type.commandStruct(),
      Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Component.Command")],
        [Type.atom("name"), Type.nil()],
        [Type.atom("params"), Type.map()],
        [Type.atom("target"), Type.nil()],
      ]),
    );
  });

  it("component metadata struct", () => {
    assert.deepStrictEqual(
      Type.componentMetadataStruct(),
      Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Component.Metadata")],
        [Type.atom("unready"), Type.map()],
      ]),
    );
  });

  it("component struct", () => {
    assert.deepStrictEqual(
      Type.componentStruct(),
      Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Component")],
        [Type.atom("derived"), Type.map()],
        [Type.atom("emitted_context"), Type.map()],
        [Type.atom("next_action"), Type.nil()],
        [Type.atom("next_command"), Type.nil()],
        [Type.atom("next_page"), Type.nil()],
        [Type.atom("props"), Type.map()],
        [Type.atom("state"), Type.map()],
        [
          Type.atom("__meta__"),
          Type.map([
            [
              Type.atom("__struct__"),
              Type.alias("Hologram.Component.Metadata"),
            ],
            [Type.atom("unready"), Type.map()],
          ]),
        ],
      ]),
    );
  });
});
