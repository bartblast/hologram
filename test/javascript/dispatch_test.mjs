"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import Dispatch from "../../assets/js/dispatch.mjs";
import Type from "../../assets/js/type.mjs";

const defaultTarget = Type.bitstring("my_default_target");
const eventParam = "my_event_param";

defineRuntimeGlobals();

describe("Dispatch", () => {
  describe("fromSpecDom()", () => {
    it("single text chunk", () => {
      // Example: $click="my_action"
      // Spec DOM: [text: "my_action"]
      // which is equivalent to [{:text, "my_action"}]
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("my_action")],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, shorthand syntax, no params", () => {
      // Example: $click={:my_action}
      // Spec DOM: [expression: {:my_action}]
      // which is equivalent to [{:expression, {:my_action}}]
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.atom("my_action")])],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, shorthand syntax, with params", () => {
      // Example: $click={:my_action, a: 1, b: 2}
      // Spec DOM: [expression: {:my_action, a: 1, b: 2}]
      // which is equivalent to [{:expression, {:my_action, [{:a, 1}, {:b, 2}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.atom("my_action"),
            Type.keywordList([
              [Type.atom("a"), Type.integer(1)],
              [Type.atom("b"), Type.integer(2)],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
            [Type.atom("event"), eventParam],
          ]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, longhand syntax, action, no params, default target", () => {
      // Example: $click={action: :my_action}
      // Spec DOM: [expression: {[action: :my_action]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([[Type.atom("action"), Type.atom("my_action")]]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, longhand syntax, command, no params, default target", () => {
      // Example: $click={command: :my_command}
      // Spec DOM: [expression: {[command: :my_command]}]
      // which is equivalent to [{:expression, {[{:command, :my_command}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([[Type.atom("command"), Type.atom("my_command")]]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.commandStruct({
          name: Type.atom("my_command"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, longhand syntax, target specified", () => {
      // Example: $click={action: :my_action, target: "my_target"}
      // Spec DOM: [expression: {[action: :my_action, target: "my_target"]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}, {:target, "my_target"}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_action")],
              [Type.atom("target"), Type.bitstring("my_target")],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: Type.bitstring("my_target"),
          delay: Type.integer(0),
        }),
      );
    });

    it("single expression chunk, longhand syntax, with params", () => {
      // Example: $click={action: :my_action, params: %{a: 1, b: 2}}
      // Spec DOM: [expression: {[action: :my_action, params: %{a: 1, b: 2}]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}, {:params, %{a: 1, b: 2}}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_action")],
              [
                Type.atom("params"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
            [Type.atom("event"), eventParam],
          ]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("multiple chunks", () => {
      // Example: $click="aaa{123}bbb"
      // Spec DOM: [text: "aaa", expression: {123}, text: "bbb"]
      // which is equivalent to [{:text, "aaa"}, {:expression, {123}}, {:text, "bbb"}]
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("aaa")],
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        [Type.atom("text"), Type.bitstring("bbb")],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("aaa123bbb"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(0),
        }),
      );
    });

    it("multiple chunks, raises ArgumentError for a name that isn't valid UTF-8", () => {
      // Example: $click="a{<<0xFF>>}b"
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("a")],
        [Type.atom("expression"), Type.tuple([Bitstring.fromBytes([0xff])])],
        [Type.atom("text"), Type.bitstring("b")],
      ]);

      assertBoxedError(
        () => Dispatch.fromSpecDom(specDom, defaultTarget, eventParam),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid UTF8 encoding"),
      );
    });

    it("multiple chunks, raises SystemLimitError for a too long name that isn't valid UTF-8", () => {
      // Example: $click="aaa{<<0xFF>>}"
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("a".repeat(255))],
        [Type.atom("expression"), Type.tuple([Bitstring.fromBytes([0xff])])],
      ]);

      assertBoxedError(
        () => Dispatch.fromSpecDom(specDom, defaultTarget, eventParam),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    describe("name length limit", () => {
      const textSpecDom = (name) =>
        Type.keywordList([[Type.atom("text"), Type.bitstring(name)]]);

      // Example: $click="aaa{123}", whose value is the given name
      const multiChunkSpecDom = (name) =>
        Type.keywordList([
          [Type.atom("text"), Type.bitstring(name.slice(0, -3))],
          [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        ]);

      const nameOfLength = (length) => "a".repeat(length - 3) + "123";

      for (const [syntax, specDomFun] of [
        ["single text chunk", textSpecDom],
        ["multiple chunks", multiChunkSpecDom],
      ]) {
        it(`${syntax}, 255 characters`, () => {
          const name = nameOfLength(255);

          const dispatch = Dispatch.fromSpecDom(
            specDomFun(name),
            defaultTarget,
            eventParam,
          );

          assert.equal(
            Type.mapGet(dispatch, Type.atom("name")),
            Type.atom(name),
          );
        });

        it(`${syntax}, raises SystemLimitError for 256 characters`, () => {
          assertBoxedError(
            () =>
              Dispatch.fromSpecDom(
                specDomFun(nameOfLength(256)),
                defaultTarget,
                eventParam,
              ),
            "SystemLimitError",
            "a system limit has been reached",
          );
        });
      }
    });

    it("single expression chunk, longhand syntax, action with delay", () => {
      // Example: $click={action: :my_action, delay: 750}
      // Spec DOM: [expression: {[action: :my_action, delay: 750]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}, {:delay, 750}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_action")],
              [Type.atom("delay"), Type.integer(750)],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
          delay: Type.integer(750),
        }),
      );
    });

    it("single expression chunk, longhand syntax, action with params, target, and delay", () => {
      // Example: $click={action: :my_action, params: %{a: 1, b: 2}, target: "my_target", delay: 750}
      // Spec DOM: [expression: {[action: :my_action, params: %{a: 1, b: 2}, target: "my_target", delay: 750]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}, {:params, %{a: 1, b: 2}}, {:target, "my_target"}, {:delay, 750}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_action")],
              [
                Type.atom("params"),
                Type.map([[Type.atom("a"), Type.integer(1)]]),
              ],
              [Type.atom("target"), Type.bitstring("my_target")],
              [Type.atom("delay"), Type.integer(750)],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map([
            [Type.atom("event"), eventParam],
            [Type.atom("a"), Type.integer(1)],
          ]),
          target: Type.bitstring("my_target"),
          delay: Type.integer(750),
        }),
      );
    });

    it("single expression chunk, longhand syntax, command with non-zero delay throws error", () => {
      // Example: $click={command: :my_command, delay: 750}
      // Spec DOM: [expression: {[command: :my_command, delay: 750]}]
      // which is equivalent to [{:expression, {[{:command, :my_command}, {:delay, 750}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("command"), Type.atom("my_command")],
              [Type.atom("delay"), Type.integer(750)],
            ]),
          ]),
        ],
      ]);

      assert.throws(() => {
        Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);
      }, "Command delay is not yet implemented in Hologram");
    });

    it("single expression chunk, longhand syntax, command with zero delay works", () => {
      // Example: $click={command: :my_command, delay: 0}
      // Spec DOM: [expression: {[command: :my_command, delay: 0]}]
      // which is equivalent to [{:expression, {[{:command, :my_command}, {:delay, 0}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("command"), Type.atom("my_command")],
              [Type.atom("delay"), Type.integer(0)],
            ]),
          ]),
        ],
      ]);

      const dispatch = Dispatch.fromSpecDom(specDom, defaultTarget, eventParam);

      assert.deepStrictEqual(
        dispatch,
        Type.commandStruct({
          name: Type.atom("my_command"),
          params: Type.map([[Type.atom("event"), eventParam]]),
          target: defaultTarget,
        }),
      );
    });
  });

  describe("isAction()", () => {
    it("action", () => {
      const action = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map(),
        target: Type.bitstring("my_target"),
      });

      assert.isTrue(Dispatch.isAction(action));
    });

    it("command", () => {
      const command = Type.commandStruct({
        name: Type.atom("my_command"),
        params: Type.map(),
        target: Type.bitstring("my_target"),
      });

      assert.isFalse(Dispatch.isAction(command));
    });
  });

  describe("isDisabled()", () => {
    it("shorthand syntax, nil name, no params", () => {
      // Example: $click={nil}
      // Spec DOM: [expression: {nil}]
      // which is equivalent to [{:expression, {nil}}]
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.nil()])],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("shorthand syntax, nil name, with params", () => {
      // Example: $click={nil, a: 1, b: 2}
      // Spec DOM: [expression: {nil, a: 1, b: 2}]
      // which is equivalent to [{:expression, {nil, [{:a, 1}, {:b, 2}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.nil(),
            Type.keywordList([
              [Type.atom("a"), Type.integer(1)],
              [Type.atom("b"), Type.integer(2)],
            ]),
          ]),
        ],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, nil action", () => {
      // Example: $click={action: nil}
      // Spec DOM: [expression: {[action: nil]}]
      // which is equivalent to [{:expression, {[{:action, nil}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([Type.keywordList([[Type.atom("action"), Type.nil()]])]),
        ],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, nil action, with params", () => {
      // Example: $click={action: nil, params: %{a: 1, b: 2}}
      // Spec DOM: [expression: {[action: nil, params: %{a: 1, b: 2}]}]
      // which is equivalent to [{:expression, {[{:action, nil}, {:params, %{a: 1, b: 2}}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.nil()],
              [
                Type.atom("params"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ]),
        ],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, nil command", () => {
      // Example: $click={command: nil}
      // Spec DOM: [expression: {[command: nil]}]
      // which is equivalent to [{:expression, {[{:command, nil}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([Type.keywordList([[Type.atom("command"), Type.nil()]])]),
        ],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, nil command, with params", () => {
      // Example: $click={command: nil, params: %{a: 1, b: 2}}
      // Spec DOM: [expression: {[command: nil, params: %{a: 1, b: 2}]}]
      // which is equivalent to [{:expression, {[{:command, nil}, {:params, %{a: 1, b: 2}}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("command"), Type.nil()],
              [
                Type.atom("params"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ]),
        ],
      ]);

      assert.isTrue(Dispatch.isDisabled(specDom));
    });

    it("shorthand syntax, non-nil name", () => {
      // Example: $click={:my_action}
      // Spec DOM: [expression: {:my_action}]
      // which is equivalent to [{:expression, {:my_action}}]
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.atom("my_action")])],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("shorthand syntax, non-nil name, with params", () => {
      // Example: $click={:my_action, a: 1, b: 2}
      // Spec DOM: [expression: {:my_action, a: 1, b: 2}]
      // which is equivalent to [{:expression, {:my_action, [{:a, 1}, {:b, 2}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.atom("my_action"),
            Type.keywordList([
              [Type.atom("a"), Type.integer(1)],
              [Type.atom("b"), Type.integer(2)],
            ]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, non-nil action", () => {
      // Example: $click={action: :my_action}
      // Spec DOM: [expression: {[action: :my_action]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([[Type.atom("action"), Type.atom("my_action")]]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, non-nil action, with params", () => {
      // Example: $click={action: :my_action, params: %{a: 1, b: 2}}
      // Spec DOM: [expression: {[action: :my_action, params: %{a: 1, b: 2}]}]
      // which is equivalent to [{:expression, {[{:action, :my_action}, {:params, %{a: 1, b: 2}}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_action")],
              [
                Type.atom("params"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, non-nil command", () => {
      // Example: $click={command: :my_command}
      // Spec DOM: [expression: {[command: :my_command]}]
      // which is equivalent to [{:expression, {[{:command, :my_command}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([[Type.atom("command"), Type.atom("my_command")]]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("longhand syntax, non-nil command, with params", () => {
      // Example: $click={command: :my_command, params: %{a: 1, b: 2}}
      // Spec DOM: [expression: {[command: :my_command, params: %{a: 1, b: 2}]}]
      // which is equivalent to [{:expression, {[{:command, :my_command}, {:params, %{a: 1, b: 2}}]}}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("command"), Type.atom("my_command")],
              [
                Type.atom("params"),
                Type.map([
                  [Type.atom("a"), Type.integer(1)],
                  [Type.atom("b"), Type.integer(2)],
                ]),
              ],
            ]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("text syntax", () => {
      // Example: $click="my_action"
      // Spec DOM: [text: "my_action"]
      // which is equivalent to [{:text, "my_action"}]
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("my_action")],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });

    it("multi-chunk syntax", () => {
      // Example: $click="aaa{123}bbb"
      // Spec DOM: [text: "aaa", expression: {123}, text: "bbb"]
      // which is equivalent to [{:text, "aaa"}, {:expression, {123}}, {:text, "bbb"}]
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("aaa")],
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        [Type.atom("text"), Type.bitstring("bbb")],
      ]);

      assert.isFalse(Dispatch.isDisabled(specDom));
    });
  });

  describe("isTrue()", () => {
    it("shorthand syntax, true name", () => {
      // Example: $click={true}
      // Spec DOM: [expression: {true}]
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
      ]);

      assert.isTrue(Dispatch.isTrue(specDom));
    });

    it("shorthand syntax, true name, with params", () => {
      // Example: $click={true, a: 1}
      // Spec DOM: [expression: {true, a: 1}]
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.boolean(true),
            Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
          ]),
        ],
      ]);

      assert.isTrue(Dispatch.isTrue(specDom));
    });

    it("shorthand syntax, false name", () => {
      // Example: $click={false}
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
      ]);

      assert.isFalse(Dispatch.isTrue(specDom));
    });

    it("shorthand syntax, atom name", () => {
      // Example: $click={:my_action}
      const specDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.atom("my_action")])],
      ]);

      assert.isFalse(Dispatch.isTrue(specDom));
    });

    it("text syntax", () => {
      // Example: $click="true"
      const specDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("true")],
      ]);

      assert.isFalse(Dispatch.isTrue(specDom));
    });

    it("longhand syntax", () => {
      // Example: $click={action: :my_action}
      const specDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([[Type.atom("action"), Type.atom("my_action")]]),
          ]),
        ],
      ]);

      assert.isFalse(Dispatch.isTrue(specDom));
    });
  });
});
