// Based on Elixir Hologram.Template.RendererTest

"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildKeyErrorMsg,
  clauseFunFixture,
  componentRegistryEntryFixture,
  contextFixture,
  defineRuntimeGlobals,
  hideFormProperties,
  initComponentRegistryEntry,
  sinon,
  vnode,
} from "./support/helpers.mjs";

import {defineLayoutFixture} from "./support/fixtures/layout_fixture.mjs";
import {defineModule1Fixture} from "./support/fixtures/renderer/module_1.mjs";
import {defineModule10Fixture} from "./support/fixtures/renderer/module_10.mjs";
import {defineModule11Fixture} from "./support/fixtures/renderer/module_11.mjs";
import {defineModule114Fixture} from "./support/fixtures/renderer/module_114.mjs";
import {defineModule115Fixture} from "./support/fixtures/renderer/module_115.mjs";
import {defineModule116Fixture} from "./support/fixtures/renderer/module_116.mjs";
import {defineModule117Fixture} from "./support/fixtures/renderer/module_117.mjs";
import {defineModule118Fixture} from "./support/fixtures/renderer/module_118.mjs";
import {defineModule119Fixture} from "./support/fixtures/renderer/module_119.mjs";
import {defineModule120Fixture} from "./support/fixtures/renderer/module_120.mjs";
import {defineModule122Fixture} from "./support/fixtures/renderer/module_122.mjs";
import {defineModule123Fixture} from "./support/fixtures/renderer/module_123.mjs";
import {defineModule124Fixture} from "./support/fixtures/renderer/module_124.mjs";
import {defineModule125Fixture} from "./support/fixtures/renderer/module_125.mjs";
import {defineModule176Fixture} from "./support/fixtures/renderer/module_176.mjs";
import {defineModule12Fixture} from "./support/fixtures/renderer/module_12.mjs";
import {defineModule133Fixture} from "./support/fixtures/renderer/module_133.mjs";
import {defineModule134Fixture} from "./support/fixtures/renderer/module_134.mjs";
import {defineModule135Fixture} from "./support/fixtures/renderer/module_135.mjs";
import {defineModule136Fixture} from "./support/fixtures/renderer/module_136.mjs";
import {defineModule139Fixture} from "./support/fixtures/renderer/module_139.mjs";
import {defineModule140Fixture} from "./support/fixtures/renderer/module_140.mjs";
import {defineModule141Fixture} from "./support/fixtures/renderer/module_141.mjs";
import {defineModule144Fixture} from "./support/fixtures/renderer/module_144.mjs";
import {defineModule145Fixture} from "./support/fixtures/renderer/module_145.mjs";
import {defineModule146Fixture} from "./support/fixtures/renderer/module_146.mjs";
import {defineModule147Fixture} from "./support/fixtures/renderer/module_147.mjs";
import {defineModule148Fixture} from "./support/fixtures/renderer/module_148.mjs";
import {defineModule214Fixture} from "./support/fixtures/renderer/module_214.mjs";
import {defineModule14Fixture} from "./support/fixtures/renderer/module_14.mjs";
import {defineModule15Fixture} from "./support/fixtures/renderer/module_15.mjs";
import {defineModule16Fixture} from "./support/fixtures/renderer/module_16.mjs";
import {defineModule17Fixture} from "./support/fixtures/renderer/module_17.mjs";
import {defineModule18Fixture} from "./support/fixtures/renderer/module_18.mjs";
import {defineModule2Fixture} from "./support/fixtures/renderer/module_2.mjs";
import {defineModule21Fixture} from "./support/fixtures/renderer/module_21.mjs";
import {defineModule23Fixture} from "./support/fixtures/renderer/module_23.mjs";
import {defineModule24Fixture} from "./support/fixtures/renderer/module_24.mjs";
import {defineModule25Fixture} from "./support/fixtures/renderer/module_25.mjs";
import {defineModule26Fixture} from "./support/fixtures/renderer/module_26.mjs";
import {defineModule27Fixture} from "./support/fixtures/renderer/module_27.mjs";
import {defineModule3Fixture} from "./support/fixtures/renderer/module_3.mjs";
import {defineModule31Fixture} from "./support/fixtures/renderer/module_31.mjs";
import {defineModule32Fixture} from "./support/fixtures/renderer/module_32.mjs";
import {defineModule33Fixture} from "./support/fixtures/renderer/module_33.mjs";
import {defineModule34Fixture} from "./support/fixtures/renderer/module_34.mjs";
import {defineModule35Fixture} from "./support/fixtures/renderer/module_35.mjs";
import {defineModule36Fixture} from "./support/fixtures/renderer/module_36.mjs";
import {defineModule37Fixture} from "./support/fixtures/renderer/module_37.mjs";
import {defineModule38Fixture} from "./support/fixtures/renderer/module_38.mjs";
import {defineModule39Fixture} from "./support/fixtures/renderer/module_39.mjs";
import {defineModule4Fixture} from "./support/fixtures/renderer/module_4.mjs";
import {defineModule40Fixture} from "./support/fixtures/renderer/module_40.mjs";
import {defineModule41Fixture} from "./support/fixtures/renderer/module_41.mjs";
import {defineModule42Fixture} from "./support/fixtures/renderer/module_42.mjs";
import {defineModule43Fixture} from "./support/fixtures/renderer/module_43.mjs";
import {defineModule44Fixture} from "./support/fixtures/renderer/module_44.mjs";
import {defineModule45Fixture} from "./support/fixtures/renderer/module_45.mjs";
import {defineModule46Fixture} from "./support/fixtures/renderer/module_46.mjs";
import {defineModule47Fixture} from "./support/fixtures/renderer/module_47.mjs";
import {defineModule51Fixture} from "./support/fixtures/renderer/module_51.mjs";
import {defineModule52Fixture} from "./support/fixtures/renderer/module_52.mjs";
import {defineModule55Fixture} from "./support/fixtures/renderer/module_55.mjs";
import {defineModule56Fixture} from "./support/fixtures/renderer/module_56.mjs";
import {defineModule57Fixture} from "./support/fixtures/renderer/module_57.mjs";
import {defineModule58Fixture} from "./support/fixtures/renderer/module_58.mjs";
import {defineModule59Fixture} from "./support/fixtures/renderer/module_59.mjs";
import {defineModule60Fixture} from "./support/fixtures/renderer/module_60.mjs";
import {defineModule61Fixture} from "./support/fixtures/renderer/module_61.mjs";
import {defineModule62Fixture} from "./support/fixtures/renderer/module_62.mjs";
import {defineModule63Fixture} from "./support/fixtures/renderer/module_63.mjs";
import {defineModule64Fixture} from "./support/fixtures/renderer/module_64.mjs";
import {defineModule65Fixture} from "./support/fixtures/renderer/module_65.mjs";
import {defineModule66Fixture} from "./support/fixtures/renderer/module_66.mjs";
import {defineModule67Fixture} from "./support/fixtures/renderer/module_67.mjs";
import {defineModule68Fixture} from "./support/fixtures/renderer/module_68.mjs";
import {defineModule7Fixture} from "./support/fixtures/renderer/module_7.mjs";
import {defineModule76Fixture} from "./support/fixtures/renderer/module_76.mjs";
import {defineModule77Fixture} from "./support/fixtures/renderer/module_77.mjs";
import {defineModule78Fixture} from "./support/fixtures/renderer/module_78.mjs";
import {defineModule86Fixture} from "./support/fixtures/renderer/module_86.mjs";
import {defineModule87Fixture} from "./support/fixtures/renderer/module_87.mjs";
import {defineModule8Fixture} from "./support/fixtures/renderer/module_8.mjs";
import {defineModule89Fixture} from "./support/fixtures/renderer/module_89.mjs";
import {defineModule9Fixture} from "./support/fixtures/renderer/module_9.mjs";
import {defineModule94Fixture} from "./support/fixtures/renderer/module_94.mjs";
import {defineModule95Fixture} from "./support/fixtures/renderer/module_95.mjs";
import {defineModule91Fixture} from "./support/fixtures/renderer/module_91.mjs";
import {defineClientOnlyModule1Fixture} from "./support/fixtures/renderer/client_only/module_1.mjs";
import {defineClientOnlyModule2Fixture} from "./support/fixtures/renderer/client_only/module_2.mjs";
import {defineClientOnlyModule3Fixture} from "./support/fixtures/renderer/client_only/module_3.mjs";
import {defineClientOnlyModule4Fixture} from "./support/fixtures/renderer/client_only/module_4.mjs";
import {defineClientOnlyModule5Fixture} from "./support/fixtures/renderer/client_only/module_5.mjs";
import {defineClientOnlyModule6Fixture} from "./support/fixtures/renderer/client_only/module_6.mjs";
import {defineClientOnlyModule7Fixture} from "./support/fixtures/renderer/client_only/module_7.mjs";
import {defineClientOnlyModule8Fixture} from "./support/fixtures/renderer/client_only/module_8.mjs";
import {defineClientOnlyModule9Fixture} from "./support/fixtures/renderer/client_only/module_9.mjs";
import {defineClientOnlyModule10Fixture} from "./support/fixtures/renderer/client_only/module_10.mjs";
import {defineClientOnlyModule11Fixture} from "./support/fixtures/renderer/client_only/module_11.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import ClickHold from "../../assets/js/click_hold.mjs";
import ComponentProcesses from "../../assets/js/component_processes.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Debouncer from "../../assets/js/debouncer.mjs";
import DragEvent from "../../assets/js/events/drag_event.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import Erlang_Ets from "../../assets/js/erlang/ets.mjs";
import ERTS from "../../assets/js/erts.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import FocusEvent from "../../assets/js/events/focus_event.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import Once from "../../assets/js/once.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import Throttler from "../../assets/js/throttler.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";
import Vdom, {TRUSTED_HTML_SEL} from "../../assets/js/vdom.mjs";

import {init} from "../../assets/js/vendor/snabbdom/build/index.js";

defineRuntimeGlobals();

// The entry with the given props put in its struct, as a render puts them.
function entryWithProps(entry, props) {
  const componentStruct = Type.mapGet(entry, Type.atom("struct"));

  return Type.mapPut(
    entry,
    Type.atom("struct"),
    Type.mapPut(componentStruct, Type.atom("props"), props),
  );
}

defineLayoutFixture();
defineModule1Fixture();
defineModule10Fixture();
defineModule11Fixture();
defineModule114Fixture();
defineModule115Fixture();
defineModule116Fixture();
defineModule117Fixture();
defineModule118Fixture();
defineModule119Fixture();
defineModule120Fixture();
defineModule122Fixture();
defineModule123Fixture();
defineModule124Fixture();
defineModule125Fixture();
defineModule176Fixture();
defineModule12Fixture();
defineModule133Fixture();
defineModule134Fixture();
defineModule135Fixture();
defineModule136Fixture();
defineModule139Fixture();
defineModule140Fixture();
defineModule141Fixture();
defineModule144Fixture();
defineModule145Fixture();
defineModule146Fixture();
defineModule147Fixture();
defineModule148Fixture();
defineModule214Fixture();
defineModule14Fixture();
defineModule15Fixture();
defineModule16Fixture();
defineModule17Fixture();
defineModule18Fixture();
defineModule2Fixture();
defineModule21Fixture();
defineModule23Fixture();
defineModule24Fixture();
defineModule25Fixture();
defineModule26Fixture();
defineModule27Fixture();
defineModule3Fixture();
defineModule31Fixture();
defineModule32Fixture();
defineModule33Fixture();
defineModule34Fixture();
defineModule35Fixture();
defineModule36Fixture();
defineModule37Fixture();
defineModule38Fixture();
defineModule39Fixture();
defineModule4Fixture();
defineModule40Fixture();
defineModule41Fixture();
defineModule42Fixture();
defineModule43Fixture();
defineModule44Fixture();
defineModule45Fixture();
defineModule46Fixture();
defineModule47Fixture();
defineModule51Fixture();
defineModule52Fixture();
defineModule55Fixture();
defineModule56Fixture();
defineModule57Fixture();
defineModule58Fixture();
defineModule59Fixture();
defineModule60Fixture();
defineModule61Fixture();
defineModule62Fixture();
defineModule63Fixture();
defineModule64Fixture();
defineModule65Fixture();
defineModule66Fixture();
defineModule67Fixture();
defineModule68Fixture();
defineModule7Fixture();
defineModule76Fixture();
defineModule77Fixture();
defineModule78Fixture();
defineModule86Fixture();
defineModule87Fixture();
defineModule89Fixture();
defineModule8Fixture();
defineModule91Fixture();
defineModule9Fixture();
defineModule94Fixture();
defineModule95Fixture();
defineClientOnlyModule1Fixture();
defineClientOnlyModule2Fixture();
defineClientOnlyModule3Fixture();
defineClientOnlyModule4Fixture();
defineClientOnlyModule5Fixture();
defineClientOnlyModule6Fixture();
defineClientOnlyModule7Fixture();
defineClientOnlyModule8Fixture();
defineClientOnlyModule9Fixture();
defineClientOnlyModule10Fixture();
defineClientOnlyModule11Fixture();

// Records every value written to a real form element, still passing each write on to the element.
// The recorder is the element's own property, so it counts only writes to this element, not the
// ones to the spare element the renderer checks values on.
function recordValueWrites(element) {
  const descriptor = Object.getOwnPropertyDescriptor(
    Object.getPrototypeOf(element),
    "value",
  );

  const writes = [];

  Object.defineProperty(element, "value", {
    configurable: true,
    get: () => descriptor.get.call(element),
    set: (value) => {
      writes.push(value);
      descriptor.set.call(element, value);
    },
  });

  return writes;
}

describe("Renderer", () => {
  beforeEach(() => {
    ComponentRegistry.clear();

    // Tests render with renderDom directly, which collects refs into bindings only renderPage resets.
    Renderer.refBindings = new Map();
  });

  const cid = Type.bitstring("my_component");
  const context = Type.map();
  const defaultTarget = Type.bitstring("my_default_target");
  const parentTagName = "div";
  const slots = Type.keywordList();

  const element = (tagName, childrenDom = []) =>
    Type.tuple([
      Type.atom("element"),
      Type.bitstring(tagName),
      Type.list(),
      Type.list(childrenDom),
    ]);

  // An element carrying the key of its place in the template, as the compiler writes it.
  const keyedElement = (tagName, index, childrenDom = []) =>
    Type.tuple([
      Type.atom("element"),
      Type.bitstring(tagName),
      Type.list([
        Type.tuple([
          Type.bitstring("$key"),
          Type.keywordList([
            [Type.atom("text"), Type.bitstring(`1a2b3c:${index}`)],
          ]),
        ]),
      ]),
      Type.list(childrenDom),
    ]);

  it("text node", () => {
    const node = Type.tuple([Type.atom("text"), Type.bitstring("abc")]);

    const result = Renderer.renderDom(
      node,
      context,
      slots,
      defaultTarget,
      parentTagName,
    );

    assert.equal(result, "abc");
  });

  describe("public comment node", () => {
    it("empty", () => {
      // <!---->
      const node = Type.tuple([Type.atom("public_comment"), Type.list()]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("!", "");

      assert.deepStrictEqual(result, expected);
    });

    it("with single child", () => {
      // <!--abc-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([Type.tuple([Type.atom("text"), Type.bitstring("abc")])]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("!", "abc");

      assert.deepStrictEqual(result, expected);
    });

    it("with multiple children", () => {
      // <!--a & b{"<c>"} "d" {123}-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("a & b")]),
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring("<c>")]),
          ]),
          Type.tuple([Type.atom("text"), Type.bitstring(' "d" ')]),
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.integer(123)]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("!", "a &amp; b&lt;c&gt; &quot;d&quot; 123");

      assert.deepStrictEqual(result, expected);
    });

    // The client would take the comment for one a trusted HTML range is printed between.
    it("spelled like the comment a trusted HTML range starts with", () => {
      // <!--hologram-html-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("hologram-html")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, vnode("!", "hologram&#45;html"));
    });

    it("spelled like the comment a trusted HTML range ends with", () => {
      // <!--/hologram-{"html"}-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("/hologram-")]),
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring("html")]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, vnode("!", "/hologram&#45;html"));
    });

    it("with a value that isn't valid UTF-8", () => {
      // <!--a{<<0xFF>>}b-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("a")]),
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Bitstring.fromBytes([0xff])]),
          ]),
          Type.tuple([Type.atom("text"), Type.bitstring("b")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, vnode("!", "a\uFFFDb"));
    });

    it("numbers a repeated key in one children list", () => {
      // <span><div></div><div></div></span>, both divs written in one place of one template
      const node = element("span", [
        keyedElement("div", 0),
        keyedElement("div", 0),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        result.children.map((child) => child.key),
        ["1a2b3c:0", "1a2b3c:0:1"],
      );
    });

    // A loop's iterations are lists of their own, so each place of the body occurs once in each
    // of them - the repeat only exists in the children list they are spliced into, which is where
    // the numbering has to happen for the keys to come out unique.
    it("numbers the keys a loop repeats", () => {
      // <span>{%for ...}<em></em><div></div>{/for}</span>
      const iteration = () =>
        Type.list([keyedElement("em", 0), keyedElement("div", 1)]);

      const node = element("span", [
        Type.list([iteration(), iteration(), iteration()]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        result.children.map((child) => child.key),
        [
          "1a2b3c:0",
          "1a2b3c:1",
          "1a2b3c:0:1",
          "1a2b3c:1:1",
          "1a2b3c:0:2",
          "1a2b3c:1:2",
        ],
      );
    });
  });

  it("DOCTYPE node", () => {
    const node = Type.tuple([Type.atom("doctype"), Type.bitstring("html")]);

    const result = Renderer.renderDom(
      node,
      context,
      slots,
      defaultTarget,
      null,
    );

    assert.deepStrictEqual(result, Type.nil());
  });

  it("expression node", () => {
    const node = Type.tuple([
      Type.atom("expression"),
      Type.tuple([Type.integer(123)]),
    ]);

    const result = Renderer.renderDom(
      node,
      context,
      slots,
      defaultTarget,
      parentTagName,
    );

    assert.equal(result, "123");
  });

  describe("element node", () => {
    it("non-void element, without attributes or children", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    it("non-void element, with attributes", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr_1"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("aaa")]]),
          ]),
          Type.tuple([
            Type.bitstring("attr_2"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(123)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("attr_3"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("ccc")],
              [Type.atom("expression"), Type.tuple([Type.integer(987)])],
              [Type.atom("text"), Type.bitstring("eee")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "div",
        {attrs: {attr_1: "aaa", attr_2: "123", attr_3: "ccc987eee"}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("non-void element, with children", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("element"),
            Type.bitstring("span"),
            Type.list(),
            Type.keywordList([[Type.atom("text"), Type.bitstring("abc")]]),
          ]),
          Type.tuple([Type.atom("text"), Type.bitstring("xyz")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {}, on: {}}, [
        vnode("span", {attrs: {}, on: {}}, ["abc"]),
        "xyz",
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("void element, without attributes", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("img"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("img", {attrs: {}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    it("void element, with attributes", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("img"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr_1"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("aaa")]]),
          ]),
          Type.tuple([
            Type.bitstring("attr_2"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(123)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("attr_3"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("ccc")],
              [Type.atom("expression"), Type.tuple([Type.integer(987)])],
              [Type.atom("text"), Type.bitstring("eee")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "img",
        {attrs: {attr_1: "aaa", attr_2: "123", attr_3: "ccc987eee"}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("boolean attributes", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("img"),
        Type.list([
          Type.tuple([Type.bitstring("attr_1"), Type.keywordList()]),
          Type.tuple([
            Type.bitstring("attr_2"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "img",
        {attrs: {attr_1: true, attr_2: true}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("attributes that evaluate to nil are not rendered", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("img"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr_1"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.nil()])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("attr_2"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("value_2")]]),
          ]),
          Type.tuple([
            Type.bitstring("attr_3"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.nil()])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("img", {attrs: {attr_2: "value_2"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    it("attributes that evaluate to false are not rendered", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("img"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr_1"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("attr_2"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("value_2")]]),
          ]),
          Type.tuple([
            Type.bitstring("attr_3"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("img", {attrs: {attr_2: "value_2"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    // This test case doesn't apply to the client renderer
    // it("if there are no attributes to render there is no whitespace inside the tag, non-void element")

    // This test case doesn't apply to the client renderer
    // it("if there are no attributes to render there is no whitespace inside the tag, void element")

    it("filters out attributes that specify event handlers (starting with '$' character)", () => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr_1"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("aaa")]]),
          ]),
          Type.tuple([
            Type.bitstring("$attr_2"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("bbb")]]),
          ]),
          Type.tuple([
            Type.bitstring("attr_3"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(111)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("$attr_4"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(222)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("attr_5"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("ccc")],
              [Type.atom("expression"), Type.tuple([Type.integer(999)])],
              [Type.atom("text"), Type.bitstring("ddd")],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("$attr_6"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("eee")],
              [Type.atom("expression"), Type.tuple([Type.integer(888)])],
              [Type.atom("text"), Type.bitstring("fff")],
            ]),
          ]),
          Type.tuple([Type.bitstring("attr_7"), Type.keywordList()]),
          Type.tuple([Type.bitstring("$attr_8"), Type.keywordList()]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(result.data.attrs, {
        attr_1: "aaa",
        attr_3: "111",
        attr_5: "ccc999ddd",
        attr_7: true,
      });
    });

    it("with nested stateful components", () => {
      const cid3 = Type.bitstring("component_3");
      const cid7 = Type.bitstring("component_7");

      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("attr"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("value")]]),
          ]),
        ]),
        Type.list([
          Type.tuple([
            Type.atom("component"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
            Type.list([
              Type.tuple([
                Type.bitstring("cid"),
                Type.keywordList([[Type.atom("text"), cid3]]),
              ]),
            ]),
            Type.list(),
          ]),
          Type.tuple([
            Type.atom("component"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module7"),
            Type.list([
              Type.tuple([
                Type.bitstring("cid"),
                Type.keywordList([[Type.atom("text"), cid7]]),
              ]),
            ]),
            Type.list(),
          ]),
        ]),
      ]);

      const entry3 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
        state: Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      });

      ComponentRegistry.putEntry(cid3, entry3);

      const entry7 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module7"),
        state: Type.map([
          [Type.atom("c"), Type.integer(3)],
          [Type.atom("d"), Type.integer(4)],
        ]),
      });

      ComponentRegistry.putEntry(cid7, entry7);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {attr: "value"}, on: {}}, [
          vnode("div", {attrs: {}, on: {}}, ["state_a = 1, state_b = 2"]),
          vnode("div", {attrs: {}, on: {}}, ["state_c = 3, state_d = 4"]),
        ]),
      );

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [cid3, entryWithProps(entry3, Type.map([[Type.atom("cid"), cid3]]))],
          [cid7, entryWithProps(entry7, Type.map([[Type.atom("cid"), cid7]]))],
        ]),
      );
    });

    describe("client-only behaviour", () => {
      describe("event listeners", () => {
        it("single event listener", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("button"),
            Type.list([
              Type.tuple([
                Type.bitstring("$click"),
                Type.list([
                  Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
                ]),
              ]),
            ]),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("Click me")]),
            ]),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["click"]);

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.click("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "click",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });

        it("$ref binds no listener", () => {
          // <button $ref={:save} $click="my_action">Click me</button>
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("button"),
            Type.list([
              Type.tuple([
                Type.bitstring("$ref"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.atom("save")])],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("$click"),
                Type.list([
                  Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
                ]),
              ]),
            ]),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("Click me")]),
            ]),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["click"]);
        });

        it("multiple event listeners", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("$click"),
                Type.list([
                  Type.tuple([
                    Type.atom("text"),
                    Type.bitstring("my_click_action"),
                  ]),
                ]),
              ]),
              Type.tuple([
                Type.bitstring("$focus"),
                Type.list([
                  Type.tuple([
                    Type.atom("text"),
                    Type.bitstring("my_focus_action"),
                  ]),
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["click", "focus"]);

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.click("dummyClickEvent");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.focus("dummyFocusEvent");

          sinon.assert.calledWith(
            stub,
            "dummyClickEvent",
            "click",
            Type.list([
              Type.tuple([
                Type.atom("text"),
                Type.bitstring("my_click_action"),
              ]),
            ]),
            defaultTarget,
          );

          sinon.assert.calledWith(
            stub,
            "dummyFocusEvent",
            "focus",
            Type.list([
              Type.tuple([
                Type.atom("text"),
                Type.bitstring("my_focus_action"),
              ]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });

        it("multiple handlers for the same event name", () => {
          // <input $key_down="my_action_a" $key_down="my_action_b" />
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("$key_down"),
                Type.list([
                  Type.tuple([
                    Type.atom("text"),
                    Type.bitstring("my_action_a"),
                  ]),
                ]),
              ]),
              Type.tuple([
                Type.bitstring("$key_down"),
                Type.list([
                  Type.tuple([
                    Type.atom("text"),
                    Type.bitstring("my_action_b"),
                  ]),
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["keydown"]);

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.keydown("dummyEvent");

          sinon.assert.calledTwice(stub);

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "keydown",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action_a")]),
            ]),
            defaultTarget,
          );

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "keydown",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action_b")]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });

        describe("event name mapping", () => {
          it("maps $mouse_move to mousemove", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("div"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$mouse_move"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              null,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["mousemove"]);
          });

          it("maps $change event to $input event for text input element", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("text")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("$change"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["input"]);

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake((..._args) => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.input("dummyEvent");

            sinon.assert.calledWith(
              stub,
              "dummyEvent",
              "input",
              Type.list([
                Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });

          it("keeps $change event for checkbox element", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("checkbox")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("$change"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["change"]);

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake((..._args) => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.change("dummyEvent");

            sinon.assert.calledWith(
              stub,
              "dummyEvent",
              "change",
              Type.list([
                Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });

          // The browser reads a type value in any case.
          it("keeps $change event for checkbox element whose type value is upper case", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("CHECKBOX")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("$change"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["change"]);
          });

          it("maps $change event to $input event for textarea element", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$change"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["input"]);

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake((..._args) => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.input("dummyEvent");

            sinon.assert.calledWith(
              stub,
              "dummyEvent",
              "input",
              Type.list([
                Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });

          it("maps $change event to $input event for input element without type attribute", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$change"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(Object.keys(vdom.data.on), ["input"]);

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake((..._args) => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.input("dummyEvent");

            sinon.assert.calledWith(
              stub,
              "dummyEvent",
              "input",
              Type.list([
                Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });
        });

        describe("allow default", () => {
          const buildNode = (modifiers) =>
            Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

          it("passes allowDefault true when the modifier is present", () => {
            const vdom = Renderer.renderDom(
              buildNode(
                Type.map([[Type.atom("allow_default"), Type.boolean(true)]]),
              ),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isTrue(stub.getCall(0).args[4]);

            UiEvents.handle.restore();
          });

          it("passes allowDefault false when the modifier is absent", () => {
            const vdom = Renderer.renderDom(
              buildNode(Type.map()),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isFalse(stub.getCall(0).args[4]);

            UiEvents.handle.restore();
          });

          it("composes with a key filter", () => {
            // <input $key_down.enter.allow_default="my_action" />
            const modifiers = Type.map([
              [Type.atom("allow_default"), Type.boolean(true)],
              [
                Type.atom("key"),
                Type.list([Type.list([Type.bitstring("enter")])]),
              ],
            ]);

            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // The key filter gates - a non-matching key never reaches UiEvents.handle.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape", currentTarget: {}});
            sinon.assert.notCalled(stub);

            // A matching key reaches UiEvents.handle synchronously with allowDefault set.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: {}});
            sinon.assert.calledOnce(stub);
            assert.isTrue(stub.getCall(0).args[4]);

            UiEvents.handle.restore();
          });
        });

        describe("debounce", () => {
          let clock;

          beforeEach(() => {
            clock = sinon.useFakeTimers();
          });

          afterEach(() => {
            clock.restore();
          });

          it("dispatches once after the window rather than on each event", () => {
            // <button $click.debounce(250)="my_action"></button>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  Type.map([[Type.atom("debounce"), Type.integer(250)]]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Each event returns its own dispatch so the trailing edge can be identified.
            const dispatches = [];
            const stub = sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};
            const firstEvent = {currentTarget: element};
            const lastEvent = {currentTarget: element};

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click(firstEvent);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click(lastEvent);

            // UiEvents.handle runs synchronously on every event (so preventDefault is never
            // deferred), but no dispatch has fired yet - only the timer is pending.
            sinon.assert.calledTwice(stub);
            assert.strictEqual(stub.getCall(0).args[0], firstEvent);
            assert.strictEqual(stub.getCall(1).args[0], lastEvent);
            sinon.assert.notCalled(dispatches[0]);
            sinon.assert.notCalled(dispatches[1]);

            clock.tick(250);

            // Trailing edge: only the final event's dispatch runs.
            sinon.assert.notCalled(dispatches[0]);
            sinon.assert.calledOnce(dispatches[1]);

            UiEvents.handle.restore();
          });

          it("composes a key filter with a debounce window", () => {
            // <div $key_down.enter.debounce(200)="my_action"></div>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("div"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  Type.map([
                    [Type.atom("debounce"), Type.integer(200)],
                    [
                      Type.atom("key"),
                      Type.list([Type.list([Type.bitstring("enter")])]),
                    ],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            let dispatch;
            sinon.stub(UiEvents, "handle").callsFake(() => {
              dispatch = sinon.spy();
              return dispatch;
            });

            // A non-matching key is gated out before anything is scheduled.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape", currentTarget: {}});
            sinon.assert.notCalled(UiEvents.handle);

            // A matching key schedules a debounced dispatch.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: {}});
            sinon.assert.notCalled(dispatch);

            clock.tick(200);
            sinon.assert.calledOnce(dispatch);

            UiEvents.handle.restore();
          });

          it("keeps a stable slot across re-renders when action params change", () => {
            // The same binding re-rendered with a different evaluated param must still coalesce -
            // the slot key must not depend on the action spec, only on the static name/modifiers.
            const buildNode = (paramValue) =>
              Type.tuple([
                Type.atom("element"),
                Type.bitstring("button"),
                Type.list([
                  Type.tuple([
                    Type.bitstring("$click"),
                    Type.list([
                      Type.tuple([
                        Type.atom("expression"),
                        Type.tuple([
                          Type.atom("my_action"),
                          Type.keywordList([
                            [Type.atom("n"), Type.integer(paramValue)],
                          ]),
                        ]),
                      ]),
                    ]),
                    Type.map([[Type.atom("debounce"), Type.integer(250)]]),
                  ]),
                ]),
                Type.list(),
              ]);

            const dispatches = [];
            sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};

            // First render (param 1) schedules a debounce timer for the element.
            const vdom1 = Renderer.renderDom(
              buildNode(1),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom1.data.on.click({currentTarget: element});

            // A re-render with a changed param must reuse the same slot, so the next event
            // cancels the pending timer instead of scheduling a second one.
            const vdom2 = Renderer.renderDom(
              buildNode(2),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom2.data.on.click({currentTarget: element});

            clock.tick(250);

            // Both events share one slot, so the second cancels the first's timer -
            // only the later dispatch survives.
            sinon.assert.notCalled(dispatches[0]);
            sinon.assert.calledOnce(dispatches[1]);

            UiEvents.handle.restore();
          });
        });

        describe("key filters", () => {
          it("fires only on the matching key", () => {
            // <div $key_down.enter="my_action"></div>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("div"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  Type.map([
                    [
                      Type.atom("key"),
                      Type.list([Type.list([Type.bitstring("enter")])]),
                    ],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake(
                (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
              );

            // A non-matching key is gated out - the handler never dispatches.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape"});
            sinon.assert.notCalled(stub);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter"});
            sinon.assert.calledOnce(stub);

            sinon.assert.calledWith(
              stub,
              {key: "Enter"},
              "keydown",
              Type.list([
                Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });

          it("grouped bindings each fire only on their own key", () => {
            // <div $key_down.enter="my_enter_action" $key_down.escape="my_escape_action"></div>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("div"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_enter_action"),
                    ]),
                  ]),
                  Type.map([
                    [
                      Type.atom("key"),
                      Type.list([Type.list([Type.bitstring("enter")])]),
                    ],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_escape_action"),
                    ]),
                  ]),
                  Type.map([
                    [
                      Type.atom("key"),
                      Type.list([Type.list([Type.bitstring("escape")])]),
                    ],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon
              .stub(UiEvents, "handle")
              .callsFake(
                (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
              );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter"});
            sinon.assert.calledOnce(stub);

            sinon.assert.calledWith(
              stub,
              {key: "Enter"},
              "keydown",
              Type.list([
                Type.tuple([
                  Type.atom("text"),
                  Type.bitstring("my_enter_action"),
                ]),
              ]),
              defaultTarget,
            );

            stub.resetHistory();

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape"});
            sinon.assert.calledOnce(stub);

            sinon.assert.calledWith(
              stub,
              {key: "Escape"},
              "keydown",
              Type.list([
                Type.tuple([
                  Type.atom("text"),
                  Type.bitstring("my_escape_action"),
                ]),
              ]),
              defaultTarget,
            );

            UiEvents.handle.restore();
          });
        });

        describe("once", () => {
          let clock;

          beforeEach(() => {
            clock = sinon.useFakeTimers();
          });

          afterEach(() => {
            clock.restore();
          });

          const buildNode = (modifiers) =>
            Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

          it("dispatches the action only on the first event, then stops", () => {
            const vdom = Renderer.renderDom(
              buildNode(Type.map([[Type.atom("once"), Type.boolean(true)]])),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatches = [];
            const stub = sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});

            // UiEvents.handle runs on both events, so a spent binding still applies preventDefault /
            // stop_propagation - only the re-dispatch is suppressed.
            sinon.assert.calledTwice(stub);
            sinon.assert.calledOnce(dispatches[0]);
            sinon.assert.notCalled(dispatches[1]);

            UiEvents.handle.restore();
          });

          it("stays armed when the first event's dispatch is ignored", () => {
            const vdom = Renderer.renderDom(
              buildNode(Type.map([[Type.atom("once"), Type.boolean(true)]])),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatch = sinon.spy();
            const stub = sinon.stub(UiEvents, "handle");
            stub.onCall(0).returns(null);
            stub.onCall(1).returns(dispatch);

            const element = {};

            // The first event is ignored (null dispatch), so once is not consumed.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            // The second event dispatches and spends the binding.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});

            sinon.assert.calledOnce(dispatch);

            UiEvents.handle.restore();
          });

          it("fires once on the trailing edge when composed with debounce", () => {
            const vdom = Renderer.renderDom(
              buildNode(
                Type.map([
                  [Type.atom("debounce"), Type.integer(250)],
                  [Type.atom("once"), Type.boolean(true)],
                ]),
              ),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatches = [];
            sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            clock.tick(250);

            // Trailing edge: only the last event in the burst dispatches.
            sinon.assert.notCalled(dispatches[0]);
            sinon.assert.calledOnce(dispatches[1]);

            // A later event finds the binding spent, so nothing further is scheduled or dispatched.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            clock.tick(250);
            assert.strictEqual(dispatches.length, 3);
            sinon.assert.notCalled(dispatches[2]);

            UiEvents.handle.restore();
          });

          it("fires once on the leading edge when composed with throttle", () => {
            const vdom = Renderer.renderDom(
              buildNode(
                Type.map([
                  [Type.atom("once"), Type.boolean(true)],
                  [Type.atom("throttle"), Type.integer(100)],
                ]),
              ),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatches = [];
            sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};

            // Leading edge dispatches and spends the binding.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            sinon.assert.calledOnce(dispatches[0]);

            // A second event within the window finds the binding spent, so nothing is held.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click({currentTarget: element});
            sinon.assert.notCalled(dispatches[1]);

            // The window closes with nothing held, so the trailing edge never fires.
            clock.tick(100);
            sinon.assert.calledOnce(dispatches[0]);
            sinon.assert.notCalled(dispatches[1]);

            UiEvents.handle.restore();
          });
        });

        describe("prevent default", () => {
          const buildNode = (modifiers) =>
            Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

          it("passes forcePreventDefault true when the modifier is present", () => {
            const vdom = Renderer.renderDom(
              buildNode(
                Type.map([[Type.atom("prevent_default"), Type.boolean(true)]]),
              ),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isTrue(stub.getCall(0).args[6]);

            UiEvents.handle.restore();
          });

          it("passes forcePreventDefault false when the modifier is absent", () => {
            const vdom = Renderer.renderDom(
              buildNode(Type.map()),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isFalse(stub.getCall(0).args[6]);

            UiEvents.handle.restore();
          });

          it("composes with a key filter", () => {
            // <input $key_down.enter.prevent_default="my_action" />
            const modifiers = Type.map([
              [
                Type.atom("key"),
                Type.list([Type.list([Type.bitstring("enter")])]),
              ],
              [Type.atom("prevent_default"), Type.boolean(true)],
            ]);

            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // The key filter gates - a non-matching key never reaches UiEvents.handle.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape", currentTarget: {}});
            sinon.assert.notCalled(stub);

            // A matching key reaches UiEvents.handle synchronously with forcePreventDefault set.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: {}});
            sinon.assert.calledOnce(stub);
            assert.isTrue(stub.getCall(0).args[6]);

            UiEvents.handle.restore();
          });
        });

        describe("stop propagation", () => {
          const buildNode = (modifiers) =>
            Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

          it("passes stopPropagation true when the modifier is present", () => {
            const vdom = Renderer.renderDom(
              buildNode(
                Type.map([[Type.atom("stop_propagation"), Type.boolean(true)]]),
              ),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isTrue(stub.getCall(0).args[5]);

            UiEvents.handle.restore();
          });

          it("passes stopPropagation false when the modifier is absent", () => {
            const vdom = Renderer.renderDom(
              buildNode(Type.map()),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click("dummyEvent");

            assert.isFalse(stub.getCall(0).args[5]);

            UiEvents.handle.restore();
          });

          it("composes with a key filter and allow_default", () => {
            // <input $key_down.enter.allow_default.stop_propagation="my_action" />
            const modifiers = Type.map([
              [Type.atom("allow_default"), Type.boolean(true)],
              [
                Type.atom("key"),
                Type.list([Type.list([Type.bitstring("enter")])]),
              ],
              [Type.atom("stop_propagation"), Type.boolean(true)],
            ]);

            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  modifiers,
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const stub = sinon.stub(UiEvents, "handle").callsFake(() => null);

            // The key filter gates - a non-matching key never reaches UiEvents.handle.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape", currentTarget: {}});
            sinon.assert.notCalled(stub);

            // A matching key reaches UiEvents.handle synchronously with both flags set.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: {}});
            sinon.assert.calledOnce(stub);
            assert.isTrue(stub.getCall(0).args[4]);
            assert.isTrue(stub.getCall(0).args[5]);

            UiEvents.handle.restore();
          });
        });

        describe("throttle", () => {
          let clock;

          beforeEach(() => {
            clock = sinon.useFakeTimers();
          });

          afterEach(() => {
            clock.restore();
          });

          it("dispatches on the leading edge and again on the trailing edge", () => {
            // <button $click.throttle(100)="my_action"></button>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("button"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$click"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  Type.map([[Type.atom("throttle"), Type.integer(100)]]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatches = [];
            const stub = sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};
            const firstEvent = {currentTarget: element};
            const lastEvent = {currentTarget: element};

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click(firstEvent);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.click(lastEvent);

            // UiEvents.handle runs synchronously on every event. The first dispatches immediately
            // (leading edge); the second is held.
            sinon.assert.calledTwice(stub);
            sinon.assert.calledOnce(dispatches[0]);
            sinon.assert.notCalled(dispatches[1]);

            clock.tick(100);

            // Trailing edge: the latest held event dispatches.
            sinon.assert.calledOnce(dispatches[0]);
            sinon.assert.calledOnce(dispatches[1]);

            UiEvents.handle.restore();
          });

          it("composes a key filter with a throttle window", () => {
            // <div $key_down.enter.throttle(100)="my_action"></div>
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("div"),
              Type.list([
                Type.tuple([
                  Type.bitstring("$key_down"),
                  Type.list([
                    Type.tuple([
                      Type.atom("text"),
                      Type.bitstring("my_action"),
                    ]),
                  ]),
                  Type.map([
                    [
                      Type.atom("key"),
                      Type.list([Type.list([Type.bitstring("enter")])]),
                    ],
                    [Type.atom("throttle"), Type.integer(100)],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const vdom = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const dispatches = [];
            sinon.stub(UiEvents, "handle").callsFake(() => {
              const dispatch = sinon.spy();
              dispatches.push(dispatch);
              return dispatch;
            });

            const element = {};

            // A non-matching key is gated out before anything is scheduled.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Escape", currentTarget: element});
            sinon.assert.notCalled(UiEvents.handle);

            // Matching keys are throttled: the first dispatches on the leading edge, a second is
            // held and dispatches on the trailing edge.
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: element});
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            vdom.data.on.keydown({key: "Enter", currentTarget: element});
            sinon.assert.calledOnce(dispatches[0]);
            sinon.assert.notCalled(dispatches[1]);

            clock.tick(100);
            sinon.assert.calledOnce(dispatches[1]);

            UiEvents.handle.restore();
          });
        });
      });

      describe("default dispatch target", () => {
        it("current stateful component", () => {
          const node = Type.tuple([
            Type.atom("component"),
            Type.atom(
              "Elixir.Hologram.Test.Fixtures.Template.Renderer.Module55",
            ),
            Type.list([
              Type.tuple([
                Type.bitstring("cid"),
                Type.list([Type.tuple([Type.atom("text"), cid])]),
              ]),
            ]),
            Type.list(),
          ]);

          initComponentRegistryEntry(
            cid,
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module55"),
          );

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom[0].children[1].data.on.click("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "click",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            cid,
          );

          UiEvents.handle.restore();
        });

        it("parent stateful component", () => {
          const node = Type.tuple([
            Type.atom("component"),
            Type.atom(
              "Elixir.Hologram.Test.Fixtures.Template.Renderer.Module55",
            ),
            Type.list(),
            Type.list(),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom[0].children[1].data.on.click("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "click",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });

        it("page", () => {
          initComponentRegistryEntry(
            Type.bitstring("page"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module56"),
          );
          initComponentRegistryEntry(
            Type.bitstring("layout"),
            Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
          );

          const vdom = Renderer.renderPage(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module56"),
            Type.map(),
          );

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.children[0].children[0].children[1].data.on.click("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "click",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            Type.bitstring("page"),
          );

          UiEvents.handle.restore();
        });

        it("layout", () => {
          initComponentRegistryEntry(
            Type.bitstring("page"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module57"),
          );
          initComponentRegistryEntry(
            Type.bitstring("layout"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module58"),
          );

          const vdom = Renderer.renderPage(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module57"),
            Type.map(),
          );

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.children[0].children[0].children[1].data.on.click("dummyEvent");

          sinon.assert.calledOnce(stub);
          const call = stub.getCall(0);

          assert.equal(call.args[0], "dummyEvent");
          assert.equal(call.args[1], "click");
          assert.isTrue(Type.isList(call.args[2]));
          assert.equal(Type.listLength(call.args[2]), 1);
          assert.isTrue(Type.isTuple(Type.listHead(call.args[2])));
          assert.equal(Type.tupleSize(Type.listHead(call.args[2])), 2);

          assert.deepStrictEqual(
            Type.tupleGet(Type.listHead(call.args[2]), 0),
            Type.atom("text"),
          );

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              Type.tupleGet(Type.listHead(call.args[2]), 1),
              Type.bitstring("my_action"),
            ),
          );

          assert.isTrue(
            Interpreter.isStrictlyEqual(call.args[3], Type.bitstring("layout")),
          );

          UiEvents.handle.restore();
        });

        it("slot of a stateful component nested in another stateful component", () => {
          const node = Type.tuple([
            Type.atom("component"),
            Type.atom(
              "Elixir.Hologram.Test.Fixtures.Template.Renderer.Module59",
            ),
            Type.list([
              Type.tuple([
                Type.bitstring("cid"),
                Type.list([
                  Type.tuple([
                    Type.atom("text"),
                    Type.bitstring("component_59"),
                  ]),
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          initComponentRegistryEntry(
            Type.bitstring("component_59"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module59"),
          );
          initComponentRegistryEntry(
            Type.bitstring("component_60"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module60"),
          );
          initComponentRegistryEntry(
            Type.bitstring("component_61"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module61"),
          );

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake(
              (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
            );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom[0].children[1].children[1].data.on.click("dummyEvent");

          sinon.assert.calledOnce(stub);
          const call = stub.getCall(0);

          assert.equal(call.args[0], "dummyEvent");
          assert.equal(call.args[1], "click");
          assert.isTrue(Type.isList(call.args[2]));
          assert.equal(Type.listLength(call.args[2]), 1);
          assert.isTrue(Type.isTuple(Type.listHead(call.args[2])));
          assert.equal(Type.tupleSize(Type.listHead(call.args[2])), 2);

          assert.deepStrictEqual(
            Type.tupleGet(Type.listHead(call.args[2]), 0),
            Type.atom("text"),
          );

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              Type.tupleGet(Type.listHead(call.args[2]), 1),
              Type.bitstring("my_action"),
            ),
          );

          assert.isTrue(
            Interpreter.isStrictlyEqual(
              call.args[3],
              Type.bitstring("component_61"),
            ),
          );

          UiEvents.handle.restore();
        });
      });

      describe("link element vnode key", () => {
        it("not a link element", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("a"),
            Type.list([
              Type.tuple([
                Type.bitstring("href"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("my_href")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode("a", {attrs: {href: "my_href"}, on: {}}, []);

          assert.deepStrictEqual(result, expected);
        });

        it("link element without href attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("link"),
            Type.list([
              Type.tuple([
                Type.bitstring("rel"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("stylesheet")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "link",
            {attrs: {rel: "stylesheet"}, on: {}},
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("link element with empty string href attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("link"),
            Type.list([
              Type.tuple([
                Type.bitstring("href"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode("link", {attrs: {href: true}, on: {}}, []);

          assert.deepStrictEqual(result, expected);
        });

        it("link element with boolean href attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("link"),
            Type.list([
              Type.tuple([Type.bitstring("href"), Type.keywordList()]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode("link", {attrs: {href: true}, on: {}}, []);

          assert.deepStrictEqual(result, expected);
        });

        it("link element with non-empty href attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("link"),
            Type.list([
              Type.tuple([
                Type.bitstring("href"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("my_href")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "link",
            {
              key: "__hologramLink__:my_href",
              attrs: {href: "my_href"},
              on: {},
            },
            [],
          );

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("script element vnode key", () => {
        it("not a script element", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("img"),
            Type.list([
              Type.tuple([
                Type.bitstring("src"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("my_src")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode("img", {attrs: {src: "my_src"}, on: {}}, []);

          assert.deepStrictEqual(result, expected);
        });

        it("script element without src attribute (inline script)", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("text/javascript")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {
              attrs: {type: "text/javascript"},
              hologramScript: {code: null, src: null},
              on: {},
            },
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("script element with empty string src attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list([
              Type.tuple([
                Type.bitstring("src"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {attrs: {}, hologramScript: {code: null, src: ""}, on: {}},
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("script element with boolean src attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list([
              Type.tuple([Type.bitstring("src"), Type.keywordList()]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {attrs: {}, hologramScript: {code: null, src: ""}, on: {}},
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("script element with non-empty src attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list([
              Type.tuple([
                Type.bitstring("src"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("my_src")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {
              key: "__hologramScript__:my_src",
              attrs: {},
              hologramScript: {code: null, src: "my_src"},
              on: {},
            },
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("script element with non-empty text content", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list(),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("const x = 123;")]),
            ]),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {
              key: "__hologramScript__:const x = 123;",
              attrs: {},
              hologramScript: {code: "const x = 123;", src: null},
              on: {},
            },
            [],
          );

          assert.deepStrictEqual(result, expected);
        });

        it("script element with empty text content", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list(),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          const expected = vnode(
            "script",
            {attrs: {}, hologramScript: {code: null, src: null}, on: {}},
            [],
          );

          assert.deepStrictEqual(result, expected);
        });
      });

      describe("slot key", () => {
        const keyAttr = (value) =>
          Type.tuple([
            Type.bitstring("$key"),
            Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
          ]);

        const elementWithKey = (tagName, attrs) =>
          Type.tuple([
            Type.atom("element"),
            Type.bitstring(tagName),
            Type.list(attrs),
            Type.list(),
          ]);

        const render = (node) =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

        it("becomes the vnode key and never an attribute", () => {
          const result = render(elementWithKey("div", [keyAttr("t7:4")]));

          assert.deepStrictEqual(
            result,
            vnode("div", {key: "t7:4", attrs: {}, on: {}}, []),
          );
        });

        it("binds no event listener", () => {
          const result = render(elementWithKey("div", [keyAttr("t7:4")]));

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(result.data.on, {});
        });

        it("element without a key carries none", () => {
          const result = render(elementWithKey("div", []));

          assert.isUndefined(result.key);
        });

        // What an element loads names it better than where it sits, so a stylesheet keeps its
        // href key and does not get re-fetched for having moved in the template.
        it("does not displace a link element's resource key", () => {
          const node = elementWithKey("link", [
            Type.tuple([
              Type.bitstring("href"),
              Type.keywordList([
                [Type.atom("text"), Type.bitstring("my_href")],
              ]),
            ]),
            keyAttr("t7:4"),
          ]);

          assert.equal(render(node).key, "__hologramLink__:my_href");
        });

        it("does not displace a script element's resource key", () => {
          const node = elementWithKey("script", [
            Type.tuple([
              Type.bitstring("src"),
              Type.keywordList([[Type.atom("text"), Type.bitstring("my_src")]]),
            ]),
            keyAttr("t7:4"),
          ]);

          assert.equal(render(node).key, "__hologramScript__:my_src");
        });

        // An inline script is keyed by its own code, and the live node is keyed by its
        // textContent, so the two agree only while the whole body renders as one child. Everything
        // a script can hold renders to text and adjacent text is merged, which is what makes that
        // true - if it stopped being true, the boot patch would rebuild every inline script and
        // the page would re-run its own code.
        it("keys an inline script by the whole of its body", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("script"),
            Type.list(),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("let x = ")]),
              Type.tuple([
                Type.atom("expression"),
                Type.tuple([Type.integer(123)]),
              ]),
              Type.tuple([Type.atom("text"), Type.bitstring("; go();")]),
            ]),
          ]);

          const result = render(node);

          assert.equal(result.children.length, 0);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.equal(result.data.hologramScript.code, "let x = 123; go();");
          assert.equal(result.key, "__hologramScript__:let x = 123; go();");
        });

        // The key is found without expanding the spread, so a tag carrying one has to keep
        // reaching its key.
        it("is found on a tag that also carries a spread", () => {
          const node = elementWithKey("div", [
            Type.tuple([
              Type.atom("spread"),
              Type.tuple([
                Type.map([
                  [Type.bitstring("class"), Type.bitstring("my_class")],
                ]),
              ]),
            ]),
            keyAttr("t7:4"),
          ]);

          assert.equal(render(node).key, "t7:4");
        });

        it("a spread on its own carries no key", () => {
          const node = elementWithKey("div", [
            Type.tuple([
              Type.atom("spread"),
              Type.tuple([
                Type.map([
                  [Type.bitstring("class"), Type.bitstring("my_class")],
                ]),
              ]),
            ]),
          ]);

          assert.isUndefined(render(node).key);
        });
      });

      describe("input element value handling", () => {
        it("text input element with value attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("test_value")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        it("non-text (but text-based) input element with value attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("email")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("test@example.com")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute (controlled)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "email");

          // Should have hooks for handling the value property
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        it("input element without value attribute does not set up value hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("text")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the type attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "text");

          // Should not have hooks since there's no value attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        it("non-input element with value attribute treats value as regular attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("div"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("test_value")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the value as a normal attribute for non-input elements
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.value, "test_value");

          // Should not have hooks since it's not an input
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        it("input element with empty string value attribute preserves empty string", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute (it gets removed after creating hooks)
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property (empty string is still a valid value)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        // nil or false value or attribute not present
        it("input element with undefined value does not set up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.nil()])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should not have hooks
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        describe("input value handling during updates", () => {
          let input;

          beforeEach(() => {
            input = document.createElement("input");
          });

          it("sets initial value on create hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("initial_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Call the create hook with mock vnode
            const mockVnode = {elm: input};
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, mockVnode);

            // Should set the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "initial_value");
          });

          it("always updates value on postpatch hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("new_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that we previously set a value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "old_value";

            // Call the postpatch hook
            const mockVnode = {
              elm: input,
              data: {hologramFormInputValue: "new_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "new_value");
          });

          it("always overrides user input when value changes", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [
                      Type.atom("text"),
                      Type.bitstring("new_programmatic_value"),
                    ],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that user has typed something different
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "user_typed_text";

            // Call the postpatch hook with a new programmatic value
            const mockVnode = {
              elm: input,
              data: {hologramFormInputValue: "new_programmatic_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "new_programmatic_value");
          });

          it("updates value regardless of current input value", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("new_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that current value is something else
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "current_value";

            // Call the postpatch hook
            const mockVnode = {
              elm: input,
              data: {hologramFormInputValue: "new_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "new_value");
          });

          it("sets value on any input element", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("first_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate input with any current value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "whatever";

            // Call the postpatch hook
            const mockVnode = {
              elm: input,
              data: {hologramFormInputValue: "first_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "first_value");
          });

          it("does not update value when it hasn't changed", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("same_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Set input to the same value as what will be set
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "same_value";

            // Spy on the value setter to verify it's not called
            let setterCallCount = 0;
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            const originalValue = input.value;
            Object.defineProperty(input, "value", {
              get: () => originalValue,
              set: () => {
                setterCallCount++;
              },
              configurable: true,
            });

            // Call the postpatch hook with same value (to test no change)
            const oldVnode = {data: {hologramFormInputValue: "same_value"}};
            const mockVnode = {
              elm: input,
              data: {hologramFormInputValue: "same_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(oldVnode, mockVnode);

            // Should not have called the setter since value didn't change
            assert.strictEqual(setterCallCount, 0);
          });

          it("does not write a value the browser stores in another form when the input holds that form", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("color")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("#FF0000")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "color";
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "#FF0000";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "#FF0000"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "#ff0000");
          });

          it("writes a value the browser stores in another form when the input holds something else", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("color")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("#FF0000")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "color";
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "#00ff00";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "#FF0000"},
            });

            assert.deepStrictEqual(writes, ["#FF0000"]);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "#ff0000");
          });

          it("does not write a value the input clamps to the bound it already holds", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("range")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("max"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("50")]]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("80")]]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "range";
            input.setAttribute("max", "50");
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "80";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "80"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "50");
          });

          it("does not write U+FFFD over the lone surrogate the input holds", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("text")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("a")]]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "text";
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "a\uD83D";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "a\uFFFD"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "a\uD83D");
          });

          it("sets the value on an input in the SVG namespace, which has no value property", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("text")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("a")]]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const svgInput = document.createElementNS(
              "http://www.w3.org/2000/svg",
              "input",
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.isUndefined(svgInput.value);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, {elm: svgInput});

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(svgInput.value, "a");
          });

          it("updates an input in the SVG namespace that holds a value which isn't a string", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("text")],
                  ]),
                ]),
                Type.tuple([Type.bitstring("value"), Type.list()]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            const svgInput = document.createElementNS(
              "http://www.w3.org/2000/svg",
              "input",
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, {elm: svgInput});

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.isTrue(svgInput.value);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: svgInput,
              data: {hologramFormInputValue: "b"},
            });

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(svgInput.value, "b");
          });

          it("does not write a value the input clamps to the lower bound it already holds", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("range")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("min"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("20")]]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("5")]]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "range";
            input.setAttribute("min", "20");
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "5";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "5"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "20");
          });

          it("writes a value an earlier range clamped when the range has no max", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("range")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("80")]]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // A range with max="50" checked first, which holds 50 for 80
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "range";
            input.setAttribute("max", "50");
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "80";

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "80"},
            });

            // A range without a max, moved to 50, where 80 fits
            const otherInput = document.createElement("input");
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            otherInput.type = "range";
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            otherInput.value = "50";

            const writes = recordValueWrites(otherInput);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: otherInput,
              data: {hologramFormInputValue: "80"},
            });

            assert.deepStrictEqual(writes, ["80"]);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(otherInput.value, "80");
          });

          it("does not write an address list the input trims when it holds the trimmed list", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("email")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("multiple"),
                  Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("a@b.c , d@e.f")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.type = "email";
            input.setAttribute("multiple", "");
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            input.value = "a@b.c , d@e.f";

            const writes = recordValueWrites(input);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: input,
              data: {hologramFormInputValue: "a@b.c , d@e.f"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(input.value, "a@b.c,d@e.f");
          });

          it("does not write a value the browser stores in another form when the input has an attribute only the HTML parser accepts", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("color")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("#FF0000")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // The HTML parser keeps attribute names that setAttribute() throws on
            const container = document.createElement("div");
            container.innerHTML = '<input type="color" @click="go" />';
            const parsedInput = container.firstChild;

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            parsedInput.value = "#FF0000";

            const writes = recordValueWrites(parsedInput);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: parsedInput,
              data: {hologramFormInputValue: "#FF0000"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(parsedInput.value, "#ff0000");
          });
        });
      });

      describe("textarea value handling", () => {
        it("textarea element with value attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("textarea"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("test_value")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        it("textarea element without value attribute does not set up value hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("textarea"),
            Type.list([
              Type.tuple([
                Type.bitstring("rows"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("10")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the rows attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.rows, "10");

          // Should not have hooks since there's no value attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        it("non-textarea element with value attribute treats value as regular attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("div"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("test_value")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the value as a normal attribute for non-textarea elements
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.value, "test_value");

          // Should not have hooks since it's not a textarea
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        it("textarea element with empty string value attribute preserves empty string", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("textarea"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute (it gets removed after creating hooks)
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property (empty string is still a valid value)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        // nil or false value or attribute not present
        it("textarea element with undefined value does not set up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("textarea"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.nil()])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should not have hooks
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        describe("textarea value handling during updates", () => {
          let textarea;

          beforeEach(() => {
            textarea = document.createElement("textarea");
          });

          it("sets initial value on create hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("initial_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Call the create hook with mock vnode
            const mockVnode = {elm: textarea};
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, mockVnode);

            // Should set the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "initial_value");
          });

          it("always updates value on postpatch hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("new_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that we previously set a value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "old_value";

            // Call the postpatch hook
            const mockVnode = {
              elm: textarea,
              data: {hologramFormInputValue: "new_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "new_value");
          });

          it("always overrides user input when value changes", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [
                      Type.atom("text"),
                      Type.bitstring("new_programmatic_value"),
                    ],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that user has typed something different
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "user_typed_text";

            // Call the postpatch hook with a new programmatic value
            const mockVnode = {
              elm: textarea,
              data: {hologramFormInputValue: "new_programmatic_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "new_programmatic_value");
          });

          it("updates value regardless of current textarea value", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("new_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that current value is something else
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "current_value";

            // Call the postpatch hook
            const mockVnode = {
              elm: textarea,
              data: {hologramFormInputValue: "new_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "new_value");
          });

          it("sets value on any textarea element", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("first_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate textarea with any current value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "whatever";

            // Call the postpatch hook
            const mockVnode = {
              elm: textarea,
              data: {hologramFormInputValue: "first_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "first_value");
          });

          it("does not update value when it hasn't changed", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("same_value")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Set textarea to the same value as what will be set
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "same_value";

            // Spy on the value setter to verify it's not called
            let setterCallCount = 0;
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            const originalValue = textarea.value;
            Object.defineProperty(textarea, "value", {
              get: () => originalValue,
              set: () => {
                setterCallCount++;
              },
              configurable: true,
            });

            // Call the postpatch hook with same value (to test no change)
            const oldVnode = {data: {hologramFormInputValue: "same_value"}};
            const mockVnode = {
              elm: textarea,
              data: {hologramFormInputValue: "same_value"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(oldVnode, mockVnode);

            // Should not have called the setter since value didn't change
            assert.strictEqual(setterCallCount, 0);
          });

          it("does not write a value the browser stores in another form when the textarea holds that form", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("textarea"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("line 1\r\nline 2")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            textarea.value = "line 1\r\nline 2";

            const writes = recordValueWrites(textarea);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, {
              elm: textarea,
              data: {hologramFormInputValue: "line 1\r\nline 2"},
            });

            assert.deepStrictEqual(writes, []);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(textarea.value, "line 1\nline 2");
          });
        });
      });

      describe("checkbox element checked handling", () => {
        it("checkbox element with checked attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("checkbox")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the checked as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.checked);

          // Should not have the temporary data-hologram-form-input-checked attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-checked"],
          );

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "checkbox");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(result.data.on, {});

          // Should have hooks set up
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isObject(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.create);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.update);

          // Should have hologramFormInputChecked data
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, true);
        });

        it("checkbox element without checked attribute does not set up checked hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("checkbox")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have hooks
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hologramFormInputChecked);
        });

        it("checkbox with true checked value", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("checkbox")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have hologramFormInputChecked data set to false
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, true);
        });

        it("checkbox with false checked value", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("checkbox")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have hologramFormInputChecked data set to false
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, false);
        });

        it("checkbox with nil checked value", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("checkbox")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.nil()])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have hologramFormInputChecked data set to false for nil
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, false);
        });

        it("checkbox with non-empty string checked value", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("abc")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should convert string "true" to boolean true
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, true);
        });

        it("checkbox with empty string checked value", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should convert string "true" to boolean true
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, true);
        });

        describe("checkbox checked handling during updates", () => {
          let mockInput;

          beforeEach(() => {
            mockInput = {
              tagName: "INPUT",
              type: "checkbox",
              checked: false,
            };
          });

          it("sets initial checked state on create hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("checkbox")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("checked"),
                  Type.keywordList([
                    [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Call the create hook
            const mockVnode = {
              elm: mockInput,
              data: {hologramFormInputChecked: true},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, mockVnode);

            // Should set the checked property
            assert.strictEqual(mockInput.checked, true);
          });

          it("always updates checked when checked changes", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("checkbox")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("checked"),
                  Type.keywordList([
                    [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate input with any current checked state
            mockInput.checked = false;

            // Call the update hook
            const mockVnode = {
              elm: mockInput,
              data: {hologramFormInputChecked: true},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.update(null, mockVnode);

            // Should always update the checked state
            assert.strictEqual(mockInput.checked, true);
          });

          it("does not update checked when it hasn't changed", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("input"),
              Type.list([
                Type.tuple([
                  Type.bitstring("type"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("checkbox")],
                  ]),
                ]),
                Type.tuple([
                  Type.bitstring("checked"),
                  Type.keywordList([
                    [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Set input to the same checked state as what will be set
            mockInput.checked = true;

            // Spy on the checked setter to verify it's not called
            let setterCallCount = 0;
            const originalChecked = mockInput.checked;
            Object.defineProperty(mockInput, "checked", {
              get: () => originalChecked,
              set: () => {
                setterCallCount++;
              },
              configurable: true,
            });

            // Call the update hook with same checked state (to test no change)
            const oldVnode = {data: {hologramFormInputChecked: true}};
            const mockVnode = {
              elm: mockInput,
              data: {hologramFormInputChecked: true},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.update(oldVnode, mockVnode);

            // Should not have called the setter since checked didn't change
            assert.strictEqual(setterCallCount, 0);
          });
        });
      });

      describe("radio element handling", () => {
        it("radio element with value attribute treats value as regular attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("radio")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("option1")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the value as a regular attribute (not controlled)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.value, "option1");

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "radio");

          // Should not have hooks for value (since value is not controlled for radio)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hologramFormInputValue);
        });

        // The browser reads a type value in any case.
        it("radio element whose type value is upper case treats value as regular attribute", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("RADIO")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("option1")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(result.data.attrs, {
            type: "RADIO",
            value: "option1",
          });

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hologramFormInputValue);
        });

        it("radio element with checked attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("radio")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the checked as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.checked);

          // Should not have the temporary data-hologram-form-input-checked attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-checked"],
          );

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "radio");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(result.data.on, {});

          // Should have hooks set up
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isObject(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.create);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.update);

          // Should have hologramFormInputChecked data
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, true);
        });

        it("radio element with both value and checked attributes handles them correctly", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("radio")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("option2")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("checked"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the value as a regular attribute (not controlled)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.value, "option2");

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "radio");

          // Should not have the checked as an attribute (controlled)
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.checked);

          // Should have hooks set up for checked handling
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isObject(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.create);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isFunction(result.data.hook.update);

          // Should have hologramFormInputChecked data set to false
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.hologramFormInputChecked, false);
        });

        it("radio element without checked attribute does not set up checked hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("radio")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("option3")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the value as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.value, "option3");

          // Should have the type attribute as a regular attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.type, "radio");

          // Should not have hooks
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hologramFormInputChecked);
        });

        it("keeps $change event for radio element", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.list([
              Type.tuple([
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("radio")],
                ]),
              ]),
              Type.tuple([
                Type.bitstring("$change"),
                Type.list([
                  Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["change"]);

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake((..._args) => null);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.change("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "change",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });
      });

      describe("select element value handling", () => {
        it("select element with value attribute sets up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("option2")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-input-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        it("select element without value attribute does not set up value hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.list([
              Type.tuple([
                Type.bitstring("name"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("choices")],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should have the name attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(result.data.attrs.name, "choices");

          // Should not have hooks since there's no value attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        it("select element with empty string value attribute preserves empty string", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("")]]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-input-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should have hooks for handling the value property
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook, "object");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.create, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.strictEqual(typeof result.data.hook.postpatch, "function");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook.update);
        });

        it("select element with undefined value does not set up hooks", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.list([
              Type.tuple([
                Type.bitstring("value"),
                Type.keywordList([
                  [Type.atom("expression"), Type.tuple([Type.nil()])],
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // Should not have the value as an attribute
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.attrs.value);

          // Should not have the temporary data-hologram-form-input-value attribute
          assert.isUndefined(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
          );

          // Should not have hooks
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.isUndefined(result.data.hook);
        });

        describe("select value handling during updates", () => {
          let mockSelect;

          beforeEach(() => {
            mockSelect = {
              localName: "select",
              tagName: "SELECT",
              value: "",
            };
          });

          it("sets initial value on create hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("select"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("option1")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Call the create hook with mock vnode
            const mockVnode = {elm: mockSelect};
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.create(null, mockVnode);

            // Should set the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(mockSelect.value, "option1");
          });

          it("always updates value on postpatch hook", () => {
            const node = Type.tuple([
              Type.atom("element"),
              Type.bitstring("select"),
              Type.list([
                Type.tuple([
                  Type.bitstring("value"),
                  Type.keywordList([
                    [Type.atom("text"), Type.bitstring("option2")],
                  ]),
                ]),
              ]),
              Type.list(),
            ]);

            const result = Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

            // Simulate that we previously set a value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            mockSelect.value = "option1";

            // Call the postpatch hook
            const mockVnode = {
              elm: mockSelect,
              data: {hologramFormInputValue: "option2"},
            };
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hook.postpatch(null, mockVnode);

            // Should always update the value
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(mockSelect.value, "option2");
          });
        });

        it("keeps $change event for select element", () => {
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.list([
              Type.tuple([
                Type.bitstring("$change"),
                Type.list([
                  Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
                ]),
              ]),
            ]),
            Type.list(),
          ]);

          const vdom = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(Object.keys(vdom.data.on), ["change"]);

          const stub = sinon
            .stub(UiEvents, "handle")
            .callsFake((..._args) => null);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          vdom.data.on.change("dummyEvent");

          sinon.assert.calledWith(
            stub,
            "dummyEvent",
            "change",
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            defaultTarget,
          );

          UiEvents.handle.restore();
        });

        describe("select value handling across patches", () => {
          const patch = init(Vdom.patchModules, Vdom.domApi);

          const textAttribute = (name, value) =>
            Type.tuple([
              Type.bitstring(name),
              Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
            ]);

          const element = (tagName, attributes, children) =>
            Type.tuple([
              Type.atom("element"),
              Type.bitstring(tagName),
              Type.list(attributes),
              Type.list(children),
            ]);

          const option = (value) =>
            element(
              "option",
              [textAttribute("value", value)],
              [Type.tuple([Type.atom("text"), Type.bitstring(value)])],
            );

          const renderSelect = (value, children) =>
            Renderer.renderDom(
              element("select", [textAttribute("value", value)], children),
              context,
              slots,
              defaultTarget,
              parentTagName,
            );

          // Creates the first render on a placeholder in the document, then patches the second
          // render onto it, the way a page update does.
          const patchSelect = (firstVnode, secondVnode) => {
            const placeholder = document.createElement("div");
            document.body.appendChild(placeholder);

            patch(placeholder, firstVnode);
            patch(firstVnode, secondVnode);

            return secondVnode.elm;
          };

          afterEach(() => {
            document.body.innerHTML = "";
          });

          it("select keeps its value when the matching option is added by a later patch", () => {
            const select = patchSelect(
              renderSelect("PL", [option("")]),
              renderSelect("PL", [option(""), option("DE"), option("PL")]),
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(select.value, "PL");
          });

          it("select takes a new value whose option is added in the same patch", () => {
            const select = patchSelect(
              renderSelect("PL", [option(""), option("PL")]),
              renderSelect("IT", [option(""), option("FR"), option("IT")]),
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(select.value, "IT");
          });

          it("select keeps its value when its options swap values in place", () => {
            const select = patchSelect(
              renderSelect("PL", [option(""), option("DE"), option("PL")]),
              renderSelect("PL", [option(""), option("PL"), option("DE")]),
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(select.value, "PL");
          });

          it("select keeps its value when another option before it is removed", () => {
            const select = patchSelect(
              renderSelect("PL", [option(""), option("DE"), option("PL")]),
              renderSelect("PL", [option(""), option("PL")]),
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(select.value, "PL");
          });

          it("select keeps its value when the matching option is added inside an optgroup", () => {
            const select = patchSelect(
              renderSelect("PL", [element("optgroup", [], [option("")])]),
              renderSelect("PL", [
                element(
                  "optgroup",
                  [],
                  [option(""), option("DE"), option("PL")],
                ),
              ]),
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.strictEqual(select.value, "PL");
          });

          it("select whose value matches no option stays blank when options are added", () => {
            const select = patchSelect(
              renderSelect("XX", [option("")]),
              renderSelect("XX", [option(""), option("DE")]),
            );

            assert.strictEqual(select.selectedIndex, -1);
          });
        });
      });
    });
  });

  describe("nonce attribute", () => {
    const elementWithNonce = (tagName, nonceAttrName = "nonce") =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list([
          Type.tuple([
            Type.bitstring(nonceAttrName),
            Type.keywordList([[Type.atom("text"), Type.bitstring("written")]]),
          ]),
          Type.tuple([
            Type.bitstring("rel"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("stylesheet")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    it("dropped from a link element", () => {
      const result = render(elementWithNonce("link"));

      const expected = vnode("link", {attrs: {rel: "stylesheet"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    it("dropped from a script element", () => {
      const result = render(elementWithNonce("script"));

      const expected = vnode(
        "script",
        {
          attrs: {rel: "stylesheet"},
          hologramScript: {code: null, src: null},
          on: {},
        },
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("dropped from a style element", () => {
      const result = render(elementWithNonce("style"));

      const expected = vnode("style", {attrs: {rel: "stylesheet"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    it("kept on another element", () => {
      const result = render(elementWithNonce("div"));

      const expected = vnode(
        "div",
        {attrs: {nonce: "written", rel: "stylesheet"}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("element spread", () => {
    const spread = (value) =>
      Type.tuple([Type.atom("spread"), Type.tuple([value])]);

    const namedAttr = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), valueDom]);

    const textValue = (text) =>
      Type.keywordList([[Type.atom("text"), Type.bitstring(text)]]);

    const renderElement = (tagName, attrsDom) =>
      Renderer.renderDom(
        Type.tuple([
          Type.atom("element"),
          Type.bitstring(tagName),
          Type.list(attrsDom),
          Type.list(),
        ]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

    const assertRaises = (attrsDom, errorType, message) =>
      assertBoxedError(
        () => renderElement("div", attrsDom),
        errorType,
        message,
      );

    it("map value", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_id")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_id"}, on: {}}, []),
      );
    });

    it("keyword list value", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [Type.atom("id"), Type.bitstring("my_id")],
            [Type.atom("class"), Type.bitstring("my_class")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {class: "my_class", id: "my_id"}, on: {}}, []),
      );
    });

    it("map value with multiple entries", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Type.atom("id"), Type.bitstring("my_id")],
            [Type.atom("class"), Type.bitstring("my_class")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {class: "my_class", id: "my_id"}, on: {}}, []),
      );
    });

    it("string keys", () => {
      const attrsDom = [
        spread(Type.map([[Type.bitstring("id"), Type.bitstring("my_id")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_id"}, on: {}}, []),
      );
    });

    it("entries are sorted by name, regardless of key type", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Type.atom("my_key_3"), Type.bitstring("c")],
            [Type.bitstring("my_key_1"), Type.bitstring("a")],
            [Type.atom("my_key_2"), Type.bitstring("b")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode(
          "div",
          {
            attrs: {"my-key-1": "a", "my-key-2": "b", "my-key-3": "c"},
            on: {},
          },
          [],
        ),
      );
    });

    it("entries are sorted by code point", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Type.atom("😀"), Type.bitstring("my_value_1")],
            [Type.atom("\uFFFD"), Type.bitstring("my_value_2")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Object.keys(renderElement("div", attrsDom).data.attrs),
        ["\uFFFD", "😀"],
      );
    });

    it("entries are sorted by the composed name, so nested ones stay next to their siblings", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [Type.atom("my_key_2"), Type.bitstring("b")],
            [
              Type.atom("data"),
              Type.keywordList([
                [Type.atom("user_id"), Type.integer(1)],
                [Type.atom("role"), Type.bitstring("admin")],
              ]),
            ],
            [Type.atom("my_key_1"), Type.bitstring("a")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode(
          "div",
          {
            attrs: {
              "data-role": "admin",
              "data-user-id": "1",
              "my-key-1": "a",
              "my-key-2": "b",
            },
            on: {},
          },
          [],
        ),
      );
    });

    it("underscores in an atom key are converted to hyphens", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("my_key"), Type.bitstring("my_value")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"my-key": "my_value"}, on: {}}, []),
      );
    });

    it("underscores in a string key are converted to hyphens", () => {
      const attrsDom = [
        spread(
          Type.map([[Type.bitstring("my_key"), Type.bitstring("my_value")]]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"my-key": "my_value"}, on: {}}, []),
      );
    });

    it("nested map value composes a dash-joined name", () => {
      const attrsDom = [
        spread(
          Type.map([
            [
              Type.atom("data"),
              Type.map([[Type.atom("user_id"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"data-user-id": "1"}, on: {}}, []),
      );
    });

    it("nested keyword list value composes a dash-joined name", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [
              Type.atom("data"),
              Type.keywordList([[Type.atom("user_id"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"data-user-id": "1"}, on: {}}, []),
      );
    });

    it("map nested in a keyword list", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [
              Type.atom("data"),
              Type.map([[Type.atom("user_id"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"data-user-id": "1"}, on: {}}, []),
      );
    });

    it("keyword list nested in a map", () => {
      const attrsDom = [
        spread(
          Type.map([
            [
              Type.atom("data"),
              Type.keywordList([[Type.atom("user_id"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"data-user-id": "1"}, on: {}}, []),
      );
    });

    it("nesting at multiple levels", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [
              Type.atom("data"),
              Type.keywordList([
                [
                  Type.atom("my_group"),
                  Type.map([[Type.atom("my_key"), Type.bitstring("my_value")]]),
                ],
              ]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"data-my-group-my-key": "my_value"}, on: {}}, []),
      );
    });

    // Sorting is stable, so a keyword list's order still decides which duplicate key wins.
    it("duplicate keys in a keyword list, later wins", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [Type.atom("id"), Type.bitstring("my_value_1")],
            [Type.atom("id"), Type.bitstring("my_value_2")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_value_2"}, on: {}}, []),
      );
    });

    it("entry with nil value is not rendered", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [Type.atom("id"), Type.nil()],
            [Type.atom("class"), Type.bitstring("my_class")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {class: "my_class"}, on: {}}, []),
      );
    });

    it("entry with false value is not rendered", () => {
      const attrsDom = [
        spread(
          Type.keywordList([
            [Type.atom("id"), Type.boolean(false)],
            [Type.atom("class"), Type.bitstring("my_class")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {class: "my_class"}, on: {}}, []),
      );
    });

    it("entry with true value is stringified, same as a named attribute", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.boolean(true)]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "true"}, on: {}}, []),
      );
    });

    it("entry with empty string value renders the bare name, same as a named attribute", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.bitstring("")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: true}, on: {}}, []),
      );
    });

    // Only maps and keyword lists recurse, so a non-keyword list nested inside a spread is a value.
    it("nested list which is not a keyword list is a leaf and is stringified", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("my_key"), Type.charlist("abc")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"my-key": "abc"}, on: {}}, []),
      );
    });

    it("empty map value renders no attributes", () => {
      assert.deepStrictEqual(
        renderElement("div", [spread(Type.map())]),
        vnode("div", {attrs: {}, on: {}}, []),
      );
    });

    it("empty keyword list value renders no attributes", () => {
      assert.deepStrictEqual(
        renderElement("div", [spread(Type.keywordList())]),
        vnode("div", {attrs: {}, on: {}}, []),
      );
    });

    it("void element", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_id")]])),
      ];

      assert.deepStrictEqual(
        renderElement("img", attrsDom),
        vnode("img", {attrs: {id: "my_id"}, on: {}}, []),
      );
    });

    it("named attribute before the spread is overridden", () => {
      const attrsDom = [
        namedAttr("id", textValue("my_value_1")),
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_value_2")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_value_2"}, on: {}}, []),
      );
    });

    it("named attribute after the spread wins", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_value_1")]])),
        namedAttr("id", textValue("my_value_2")),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_value_2"}, on: {}}, []),
      );
    });

    it("later spread wins over an earlier one", () => {
      const attrsDom = [
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_value_1")]])),
        spread(Type.map([[Type.atom("id"), Type.bitstring("my_value_2")]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {id: "my_value_2"}, on: {}}, []),
      );
    });

    it("names that differ only in invalid bytes in one spread, last by name wins", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Bitstring.fromBytes([0x61, 0xff]), Type.bitstring("my_value_2")],
            [Bitstring.fromBytes([0x61, 0xfe]), Type.bitstring("my_value_1")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"a\uFFFD": "my_value_2"}, on: {}}, []),
      );
    });

    it("names that differ only in invalid bytes, later spread wins", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Bitstring.fromBytes([0x61, 0xff]), Type.bitstring("my_value_1")],
          ]),
        ),
        spread(
          Type.map([
            [Bitstring.fromBytes([0x61, 0xfe]), Type.bitstring("my_value_2")],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {"a\uFFFD": "my_value_2"}, on: {}}, []),
      );
    });

    // A named attribute which is overridden by a spread must not survive as a leftover, even when
    // the winning entry renders nothing.
    it("named attribute overridden by a nil spread entry is dropped", () => {
      const attrsDom = [
        namedAttr("id", textValue("my_value")),
        spread(Type.map([[Type.atom("id"), Type.nil()]])),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode("div", {attrs: {}, on: {}}, []),
      );
    });

    // Only the block a single spread expands to is sorted.
    it("sorting doesn't move attributes written literally", () => {
      const attrsDom = [
        namedAttr("zzz", textValue("my_value_1")),
        spread(
          Type.map([
            [Type.atom("bbb"), Type.bitstring("my_value_2")],
            [Type.atom("aaa"), Type.bitstring("my_value_3")],
          ]),
        ),
        namedAttr("yyy", textValue("my_value_4")),
      ];

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Object.keys(renderElement("div", attrsDom).data.attrs),
        ["zzz", "aaa", "bbb", "yyy"],
      );
    });

    it("each spread is sorted on its own", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Type.atom("zzz"), Type.bitstring("my_value_1")],
            [Type.atom("aaa"), Type.bitstring("my_value_2")],
          ]),
        ),
        spread(Type.map([[Type.atom("bbb"), Type.bitstring("my_value_3")]])),
      ];

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Object.keys(renderElement("div", attrsDom).data.attrs),
        ["aaa", "zzz", "bbb"],
      );
    });

    it("interleaved with named attributes", () => {
      const attrsDom = [
        namedAttr("attr_1", textValue("my_value_1")),
        spread(Type.map([[Type.atom("attr_2"), Type.bitstring("my_value_2")]])),
        namedAttr(
          "attr_3",
          Type.keywordList([
            [
              Type.atom("expression"),
              Type.tuple([Type.bitstring("my_value_3")]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderElement("div", attrsDom),
        vnode(
          "div",
          {
            attrs: {
              attr_1: "my_value_1",
              "attr-2": "my_value_2",
              attr_3: "my_value_3",
            },
            on: {},
          },
          [],
        ),
      );
    });

    // Client-only: the controlled-input path reads the type and value attributes back out of the
    // expanded list, so a spread has to reach it the same way a named attribute does.
    it("controlled input value supplied through a spread", () => {
      const attrsDom = [
        spread(
          Type.map([
            [Type.atom("type"), Type.bitstring("email")],
            [Type.atom("value"), Type.bitstring("my_value")],
          ]),
        ),
      ];

      const result = renderElement("input", attrsDom);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isUndefined(result.data.attrs.value);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isUndefined(result.data.attrs["data-hologram-form-input-value"]);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(result.data.hologramFormInputValue, "my_value");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(typeof result.data.hook, "object");
    });

    it("raises for a nil value", () => {
      assertRaises(
        [spread(Type.nil())],
        "ArgumentError",
        "spread value must be a map or a keyword list, got: nil",
      );
    });

    it("raises for a string value", () => {
      assertRaises(
        [spread(Type.bitstring("my_string"))],
        "ArgumentError",
        'spread value must be a map or a keyword list, got: "my_string"',
      );
    });

    it("raises for a list which is not a keyword list", () => {
      assertRaises(
        [
          spread(
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ),
        ],
        "ArgumentError",
        "spread value must be a map or a keyword list, got: [1, 2, 3]",
      );
    });

    it("raises for a struct value", () => {
      const structDom = Type.map([
        [Type.atom("__struct__"), Type.alias("Aaa.Bbb")],
        [Type.atom("my_key"), Type.integer(1)],
      ]);

      assertRaises(
        [spread(structDom)],
        "ArgumentError",
        `spread value must be a map or a keyword list, got: ${Interpreter.inspect(structDom)}`,
      );
    });

    it("raises for a '$'-prefixed atom key", () => {
      assertRaises(
        [spread(Type.map([[Type.atom("$click"), Type.atom("my_command")]]))],
        "ArgumentError",
        `event bindings can't be set through a spread, got the "$click" key`,
      );
    });

    it("raises for a '$'-prefixed string key", () => {
      assertRaises(
        [
          spread(
            Type.map([[Type.bitstring("$click"), Type.atom("my_command")]]),
          ),
        ],
        "ArgumentError",
        `event bindings can't be set through a spread, got the "$click" key`,
      );
    });

    it("raises for a '$'-prefixed nested key", () => {
      assertRaises(
        [
          spread(
            Type.map([
              [
                Type.atom("data"),
                Type.map([[Type.bitstring("$click"), Type.atom("my_command")]]),
              ],
            ]),
          ),
        ],
        "ArgumentError",
        `event bindings can't be set through a spread, got the "$click" key`,
      );
    });

    it("raises for a '$'-prefixed key with a quote in it", () => {
      assertRaises(
        [spread(Type.map([[Type.bitstring('$a"b'), Type.bitstring("x")]]))],
        "ArgumentError",
        String.raw`event bindings can't be set through a spread, got the "$a\"b" key`,
      );
    });

    it("raises for a '$'-prefixed key that isn't valid UTF-8", () => {
      assertRaises(
        [
          spread(
            Type.map([[Bitstring.fromBytes([36, 255]), Type.bitstring("x")]]),
          ),
        ],
        "ArgumentError",
        "event bindings can't be set through a spread, got the <<36, 255>> key",
      );
    });
  });

  // Some client tests are different than server tests.
  describe("node list", () => {
    it("multiple nodes without merging", () => {
      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("aaa")]),
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("div"),
          Type.list(),
          Type.list(),
        ]),
        Type.tuple([Type.atom("text"), Type.bitstring("bbb")]),
      ]);

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = ["aaa", vnode("div", {attrs: {}, on: {}}, []), "bbb"];

      assert.deepStrictEqual(result, expected);
    });

    it("multiple nodes with merging", () => {
      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("aaa")]),
        Type.tuple([Type.atom("expression"), Type.tuple([Type.integer(111)])]),
        Type.tuple([Type.atom("text"), Type.bitstring("bbb")]),
        Type.tuple([Type.atom("expression"), Type.tuple([Type.integer(222)])]),
      ]);

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["aaa111bbb222"]);
    });

    it("nil nodes", () => {
      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("aaa")]),
        Type.nil(),
        Type.tuple([Type.atom("text"), Type.bitstring("bbb")]),
        Type.nil(),
      ]);

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["aaabbb"]);
    });

    it("drops nil results rendered by window and document nodes", () => {
      // aaa<window $key_down="my_action" />bbb<document $key_up="my_action" />
      const actionSpecDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
      ]);

      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("aaa")]),
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("window"),
          Type.list([Type.tuple([Type.bitstring("$key_down"), actionSpecDom])]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("text"), Type.bitstring("bbb")]),
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("document"),
          Type.list([Type.tuple([Type.bitstring("$key_up"), actionSpecDom])]),
          Type.list(),
        ]),
      ]);

      Renderer.listenerBindings = [];

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["aaabbb"]);
    });

    it("with components having a root node", () => {
      const cid3 = Type.bitstring("component_3");
      const cid7 = Type.bitstring("component_7");

      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("abc")]),
        Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid3]]),
            ]),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("text"), Type.bitstring("xyz")]),
        Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module7"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid7]]),
            ]),
          ]),
          Type.list(),
        ]),
      ]);

      const entry3 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
        state: Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      });

      ComponentRegistry.putEntry(cid3, entry3);

      const entry7 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module7"),
        state: Type.map([
          [Type.atom("c"), Type.integer(3)],
          [Type.atom("d"), Type.integer(4)],
        ]),
      });

      ComponentRegistry.putEntry(cid7, entry7);

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "abc",
        vnode("div", {attrs: {}, on: {}}, ["state_a = 1, state_b = 2"]),
        "xyz",
        vnode("div", {attrs: {}, on: {}}, ["state_c = 3, state_d = 4"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [cid3, entryWithProps(entry3, Type.map([[Type.atom("cid"), cid3]]))],
          [cid7, entryWithProps(entry7, Type.map([[Type.atom("cid"), cid7]]))],
        ]),
      );
    });

    it("with components not having a root node", () => {
      const cid51 = Type.bitstring("component_51");
      const cid52 = Type.bitstring("component_52");

      const nodes = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("abc")]),
        Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module51"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid51]]),
            ]),
          ]),
          Type.list(),
        ]),
        Type.tuple([Type.atom("text"), Type.bitstring("xyz")]),
        Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module52"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid52]]),
            ]),
          ]),
          Type.list(),
        ]),
      ]);

      const entry51 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module51"),
        state: Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      });

      ComponentRegistry.putEntry(cid51, entry51);

      const entry52 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module52"),
        state: Type.map([
          [Type.atom("c"), Type.integer(3)],
          [Type.atom("d"), Type.integer(4)],
        ]),
      });

      ComponentRegistry.putEntry(cid52, entry52);

      const result = Renderer.renderDom(
        nodes,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "abc",
        vnode("div", {attrs: {}, on: {}}, ["state_a = 1"]),
        vnode("div", {attrs: {}, on: {}}, ["state_b = 2"]),
        "xyz",
        vnode("div", {attrs: {}, on: {}}, ["state_c = 3"]),
        vnode("div", {attrs: {}, on: {}}, ["state_d = 4"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid51,
            entryWithProps(entry51, Type.map([[Type.atom("cid"), cid51]])),
          ],
          [
            cid52,
            entryWithProps(entry52, Type.map([[Type.atom("cid"), cid52]])),
          ],
        ]),
      );
    });
  });

  describe("component props", () => {
    it("single-valued", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
        Type.list([
          Type.tuple([
            Type.bitstring("my_prop"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(123)])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = ["my_prop = 123"];

      assert.deepStrictEqual(result, expected);
    });

    it("multi-valued", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
        Type.list([
          Type.tuple([
            Type.bitstring("my_prop"),
            Type.keywordList([
              [
                Type.atom("expression"),
                Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
              ],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = ["my_prop = {1, 2, 3}"];

      assert.deepStrictEqual(result, expected);
    });

    it("default value specified", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module65"),
        Type.list([
          Type.tuple([
            Type.bitstring("prop_2"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("xyz")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = [
        'component vars = %{__hologram_vars__: true, prop_1: "abc", prop_2: :xyz, prop_3: 123}',
      ];

      assert.deepStrictEqual(result, expected);
    });

    it("default value not specified", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module66"),
        Type.list([
          Type.tuple([
            Type.bitstring("prop_2"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("xyz")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = [
        "component vars = %{__hologram_vars__: true, prop_2: :xyz}",
      ];

      assert.deepStrictEqual(result, expected);
    });

    it("declared to take value from context, value in context", () => {
      const context = Type.map([
        [
          Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
          Type.integer(123),
        ],
      ]);

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module37"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("component_37")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        Type.bitstring("component_37"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module37"),
      );

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = ["prop_aaa = 123"];

      assert.deepStrictEqual(result, expected);
    });

    it("declared to take value from context, value not in context, default value not specified", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module76"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("component_76")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        Type.bitstring("component_76"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module76"),
      );

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.MisuseError",
        'undefined var @aaa in the template of "Hologram.Test.Fixtures.Template.Renderer.Module38", ' +
          "no vars are available",
      );
    });

    it("declared to take value from context, value not in context, default value specified", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module77"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("component_77")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        Type.bitstring("component_77"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module77"),
      );

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = ["prop_aaa = 987"];

      assert.deepStrictEqual(result, expected);
    });

    it("required prop given", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module89"),
        Type.list([
          Type.tuple([
            Type.bitstring("aaa"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("my_value")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["prop_aaa = my_value"]);
    });

    it("required prop missing", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module89"),
        Type.list(),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.PropError",
        'component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa"',
      );
    });

    it("required prop missing, rendered from a parent template", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module89"),
        Type.list(),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
            null,
          ),
        "Hologram.PropError",
        'component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", ' +
          'rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"',
      );
    });

    it("prop value in the :values list", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module91"),
        Type.list([
          Type.tuple([
            Type.bitstring("aaa"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("small")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "component vars = %{__hologram_vars__: true, aaa: :small}",
      ]);
    });

    it("prop value not in the :values list", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module91"),
        Type.list([
          Type.tuple([
            Type.bitstring("aaa"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("huge")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.PropError",
        'prop "aaa" of component "Hologram.Test.Fixtures.Template.Renderer.Module91" ' +
          "must be one of [:small, :large], got: :huge",
      );
    });

    it("absent prop with a :values list doesn't raise", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module91"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "component vars = %{__hologram_vars__: true}",
      ]);
    });

    it("recorded prop reads change nothing", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
        Type.list([
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(1)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("b"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(2)])],
            ]),
            Type.list([Type.atom("x")]),
          ]),
          Type.tuple([
            Type.bitstring("c"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(3)])],
            ]),
            Type.atom("all"),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = 1, prop_b = 2, prop_c = 3",
        ]),
      ]);
    });
  });

  describe("component prop spread", () => {
    const module16 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module16",
    );

    const module86 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module86",
    );

    const spread = (value) =>
      Type.tuple([Type.atom("spread"), Type.tuple([value])]);

    const namedProp = (name, text) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(text)]]),
      ]);

    const renderComponent = (moduleAlias, propsDom) =>
      Renderer.renderDom(
        Type.tuple([
          Type.atom("component"),
          moduleAlias,
          Type.list(propsDom),
          Type.list(),
        ]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

    const assertRaises = (propsDom, errorType, message) =>
      assertBoxedError(
        () => renderComponent(module16, propsDom),
        errorType,
        message,
      );

    it("map value", () => {
      const propsDom = [
        spread(
          Type.map([
            [Type.atom("prop_1"), Type.bitstring("my_value_1")],
            [Type.atom("prop_2"), Type.integer(2)],
          ]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1", prop_2: 2}',
      ]);
    });

    it("keyword list value", () => {
      const propsDom = [
        spread(
          Type.keywordList([
            [Type.atom("prop_1"), Type.bitstring("my_value_1")],
            [Type.atom("prop_2"), Type.integer(2)],
          ]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1", prop_2: 2}',
      ]);
    });

    it("string keys", () => {
      const propsDom = [
        spread(
          Type.map([[Type.bitstring("prop_1"), Type.bitstring("my_value_1")]]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1"}',
      ]);
    });

    // Prop names live in the Elixir namespace, so they are not dasherized the way attributes are.
    it("underscores in names are kept verbatim", () => {
      const propsDom = [
        spread(
          Type.map([[Type.atom("my_prop_1"), Type.bitstring("my_value_1")]]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module86, propsDom), [
        'component vars = %{__hologram_vars__: true, my_prop_1: "my_value_1"}',
      ]);
    });

    it("undeclared keys are filtered out", () => {
      const propsDom = [
        spread(
          Type.map([
            [Type.atom("prop_1"), Type.bitstring("my_value_1")],
            [Type.atom("undeclared"), Type.bitstring("my_value_2")],
          ]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1"}',
      ]);
    });

    it("values are passed as raw terms", () => {
      const propsDom = [
        spread(
          Type.map([
            [
              Type.atom("my_prop"),
              Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(
        renderComponent(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
          propsDom,
        ),
        ["my_prop = {1, 2, 3}"],
      );
    });

    // Unlike the element branch, a map value doesn't recurse into composed names.
    it("map value of an entry is a raw prop value", () => {
      const propsDom = [
        spread(
          Type.map([
            [
              Type.atom("my_prop_2"),
              Type.map([[Type.atom("my_nested_key"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module86, propsDom), [
        "component vars = %{__hologram_vars__: true, my_prop_2: %{my_nested_key: 1}}",
      ]);
    });

    it("keyword list value of an entry is a raw prop value", () => {
      const propsDom = [
        spread(
          Type.map([
            [
              Type.atom("my_prop_3"),
              Type.keywordList([[Type.atom("my_nested_key"), Type.integer(1)]]),
            ],
          ]),
        ),
      ];

      assert.deepStrictEqual(renderComponent(module86, propsDom), [
        "component vars = %{__hologram_vars__: true, my_prop_3: [my_nested_key: 1]}",
      ]);
    });

    it("nil value is passed as-is", () => {
      const propsDom = [
        spread(Type.map([[Type.atom("my_prop_1"), Type.nil()]])),
      ];

      assert.deepStrictEqual(renderComponent(module86, propsDom), [
        "component vars = %{__hologram_vars__: true, my_prop_1: nil}",
      ]);
    });

    it("false value is passed as-is", () => {
      const propsDom = [
        spread(Type.map([[Type.atom("my_prop_1"), Type.boolean(false)]])),
      ];

      assert.deepStrictEqual(renderComponent(module86, propsDom), [
        "component vars = %{__hologram_vars__: true, my_prop_1: false}",
      ]);
    });

    it("named prop before the spread is overridden", () => {
      const propsDom = [
        namedProp("prop_1", "my_value_1"),
        spread(Type.map([[Type.atom("prop_1"), Type.bitstring("my_value_2")]])),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_2"}',
      ]);
    });

    it("named prop after the spread wins", () => {
      const propsDom = [
        spread(Type.map([[Type.atom("prop_1"), Type.bitstring("my_value_1")]])),
        namedProp("prop_1", "my_value_2"),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_2"}',
      ]);
    });

    it("later spread wins over an earlier one", () => {
      const propsDom = [
        spread(Type.map([[Type.atom("prop_1"), Type.bitstring("my_value_1")]])),
        spread(Type.map([[Type.atom("prop_1"), Type.bitstring("my_value_2")]])),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_2"}',
      ]);
    });

    it("cid supplied through a spread initializes a stateful component", () => {
      const propsDom = [
        spread(
          Type.map([
            [Type.atom("cid"), Type.bitstring("my_component")],
            [Type.atom("prop_1"), Type.bitstring("my_value")],
          ]),
        ),
      ];

      initComponentRegistryEntry(
        Type.bitstring("my_component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module16"),
      );

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, cid: "my_component", prop_1: "my_value"}',
      ]);
    });

    // Module3 is uninitialized here and declares no props, so its state can only reach the template
    // through the stateful path, which the cid arriving via the spread is what selects.
    it("cid supplied through a spread runs init and merges the resulting state into vars", () => {
      const module3 = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.Module3",
      );

      const cid = Type.bitstring("my_component");
      const propsDom = [spread(Type.map([[Type.atom("cid"), cid]]))];

      assert.deepStrictEqual(renderComponent(module3, propsDom), [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 11, state_b = 22"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: module3,
              props: Type.map([[Type.atom("cid"), cid]]),
              state: Type.map([
                [Type.atom("a"), Type.integer(11)],
                [Type.atom("b"), Type.integer(22)],
              ]),
            }),
          ],
        ]),
      );
    });

    it("declared default value is applied for a key not supplied by the spread", () => {
      const propsDom = [
        spread(Type.map([[Type.atom("prop_2"), Type.atom("my_value")]])),
      ];

      assert.deepStrictEqual(
        renderComponent(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module65"),
          propsDom,
        ),
        [
          'component vars = %{__hologram_vars__: true, prop_1: "abc", prop_2: :my_value, prop_3: 123}',
        ],
      );
    });

    it("empty map value supplies no props", () => {
      const propsDom = [namedProp("prop_1", "my_value_1"), spread(Type.map())];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1"}',
      ]);
    });

    it("raises for a nil value", () => {
      assertRaises(
        [spread(Type.nil())],
        "ArgumentError",
        "spread value must be a map or a keyword list, got: nil",
      );
    });

    it("raises for a string value", () => {
      assertRaises(
        [spread(Type.bitstring("my_string"))],
        "ArgumentError",
        'spread value must be a map or a keyword list, got: "my_string"',
      );
    });

    it("raises for a list which is not a keyword list", () => {
      assertRaises(
        [
          spread(
            Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
          ),
        ],
        "ArgumentError",
        "spread value must be a map or a keyword list, got: [1, 2, 3]",
      );
    });

    it("raises for a struct value", () => {
      const structDom = Type.map([
        [Type.atom("__struct__"), Type.alias("Aaa.Bbb")],
        [Type.atom("my_key"), Type.integer(1)],
      ]);

      assertRaises(
        [spread(structDom)],
        "ArgumentError",
        `spread value must be a map or a keyword list, got: ${Interpreter.inspect(structDom)}`,
      );
    });

    it("raises for a '$'-prefixed key", () => {
      assertRaises(
        [
          spread(
            Type.map([[Type.bitstring("$click"), Type.atom("my_command")]]),
          ),
        ],
        "ArgumentError",
        `event bindings can't be set through a spread, got the "$click" key`,
      );
    });

    it("raises for a '$'-prefixed key with a quote in it", () => {
      assertRaises(
        [spread(Type.map([[Type.bitstring('$a"b'), Type.bitstring("x")]]))],
        "ArgumentError",
        String.raw`event bindings can't be set through a spread, got the "$a\"b" key`,
      );
    });

    it("raises for a '$'-prefixed key that isn't valid UTF-8", () => {
      assertRaises(
        [
          spread(
            Type.map([[Bitstring.fromBytes([36, 255]), Type.bitstring("x")]]),
          ),
        ],
        "ArgumentError",
        "event bindings can't be set through a spread, got the <<36, 255>> key",
      );
    });

    it("recorded prop reads change nothing", () => {
      const propsDom = [
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([
            Type.map([[Type.atom("prop_1"), Type.bitstring("my_value_1")]]),
          ]),
          Type.list([Type.atom("x")]),
        ]),
        Type.tuple([
          Type.bitstring("prop_2"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(2)])],
          ]),
          Type.list([Type.atom("x")]),
        ]),
      ];

      assert.deepStrictEqual(renderComponent(module16, propsDom), [
        'component vars = %{__hologram_vars__: true, prop_1: "my_value_1", prop_2: 2}',
      ]);
    });
  });

  describe("stateless component", () => {
    it("without props", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = [vnode("div", {attrs: {}, on: {}}, ["abc"])];

      assert.deepStrictEqual(result, expected);

      assert.deepStrictEqual(ComponentRegistry.entries, Type.map());
    });

    it("with props", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
        Type.list([
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("ddd")]]),
          ]),
          Type.tuple([
            Type.bitstring("b"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(222)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("c"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("fff")],
              [Type.atom("expression"), Type.tuple([Type.integer(333)])],
              [Type.atom("text"), Type.bitstring("hhh")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = ddd, prop_b = 222, prop_c = fff333hhh",
        ]),
      ];

      assert.deepStrictEqual(result, expected);

      assert.deepStrictEqual(ComponentRegistry.entries, Type.map());
    });

    it("with unregistered var used", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module17"),
        Type.list([
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("111")]]),
          ]),
          Type.tuple([
            Type.bitstring("b"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("222")]]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.MisuseError",
        'undefined var @b in the template of "Hologram.Test.Fixtures.Template.Renderer.Module17", ' +
          "available vars: @a",
      );
    });

    it("with a missing key read from a var's value", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module123"),
        Type.list([
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.map()])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "KeyError",
        buildKeyErrorMsg(Type.atom("b"), Type.map()),
      );
    });

    it("with a missing key read from a map the template builds, template without vars", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module176"),
        Type.list(),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "KeyError",
        buildKeyErrorMsg(Type.atom("b"), Type.map()),
      );
    });

    it("with a missing key read by a helper the template calls, template without vars", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module125"),
        Type.list(),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "KeyError",
        buildKeyErrorMsg(Type.atom("b"), Type.map()),
      );
    });
  });

  // Some client tests are different than server tests.
  describe("stateful component", () => {
    it("without props or state", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
      );

      const resultVDom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expectedVdom = [vnode("div", {attrs: {}, on: {}}, ["abc"])];
      assert.deepStrictEqual(resultVDom, expectedVdom);

      const expectedComponentRegistryEntries = Type.map([
        [
          cid,
          componentRegistryEntryFixture({
            module: Type.alias(
              "Hologram.Test.Fixtures.Template.Renderer.Module1",
            ),
            props: Type.map([[Type.atom("cid"), cid]]),
          }),
        ],
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        expectedComponentRegistryEntries,
      );
    });

    it("with props", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("ddd")]]),
          ]),
          Type.tuple([
            Type.bitstring("b"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(222)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("c"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("fff")],
              [Type.atom("expression"), Type.tuple([Type.integer(333)])],
              [Type.atom("text"), Type.bitstring("hhh")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
      );

      const resultVDom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expectedVdom = [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = ddd, prop_b = 222, prop_c = fff333hhh",
        ]),
      ];

      assert.deepStrictEqual(resultVDom, expectedVdom);

      const expectedComponentRegistryEntries = Type.map([
        [
          cid,
          componentRegistryEntryFixture({
            module: Type.alias(
              "Hologram.Test.Fixtures.Template.Renderer.Module2",
            ),
            props: Type.map([
              [Type.atom("a"), Type.bitstring("ddd")],
              [Type.atom("b"), Type.integer(222)],
              [Type.atom("c"), Type.bitstring("fff333hhh")],
              [Type.atom("cid"), cid],
            ]),
          }),
        ],
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        expectedComponentRegistryEntries,
      );
    });

    it("with state, component has already been initialized", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const entry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
        state: Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      });

      ComponentRegistry.putEntry(cid, entry);

      const resultVDom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expectedVdom = [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 1, state_b = 2"]),
      ];

      assert.deepStrictEqual(resultVDom, expectedVdom);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [cid, entryWithProps(entry, Type.map([[Type.atom("cid"), cid]]))],
        ]),
      );
    });

    it("with state, component hasn't been initialized yet", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.Module3",
      );
      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const resultVDom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expectedVdom = [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 11, state_b = 22"]),
      ];

      assert.deepStrictEqual(resultVDom, expectedVdom);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: module,
              props: Type.map([[Type.atom("cid"), cid]]),
              state: Type.map([
                [Type.atom("a"), Type.integer(11)],
                [Type.atom("b"), Type.integer(22)],
              ]),
            }),
          ],
        ]),
      );
    });

    it("with declared state defaults, component hasn't been initialized yet", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module7",
      );

      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: module,
              props: Type.map([[Type.atom("cid"), cid]]),
              state: Type.map([
                [Type.atom("a"), Type.integer(1)],
                [Type.atom("b"), Type.bitstring("abc")],
              ]),
            }),
          ],
        ]),
      );
    });

    it("with declared state defaults, which init/2 sees and can override", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module8",
      );

      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: module,
              props: Type.map([[Type.atom("cid"), cid]]),
              state: Type.map([
                [Type.atom("a"), Type.integer(1)],
                [Type.atom("b"), Type.bitstring("xyz")],
                [
                  Type.atom("c"),
                  Type.map([
                    [Type.atom("a"), Type.integer(1)],
                    [Type.atom("b"), Type.bitstring("abc")],
                  ]),
                ],
              ]),
            }),
          ],
        ]),
      );
    });

    it("refreshes the props of an already-initialized component on every render", () => {
      // Module2 declares props but no init/2, so it can only be rendered already registered -
      // which is exactly the path that used to leave the props at whatever init put there.
      function module2Node(propAValue) {
        return Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid]]),
            ]),
            Type.tuple([
              Type.bitstring("a"),
              Type.keywordList([
                [Type.atom("text"), Type.bitstring(propAValue)],
              ]),
            ]),
            Type.tuple([
              Type.bitstring("b"),
              Type.keywordList([
                [Type.atom("expression"), Type.tuple([Type.integer(222)])],
              ]),
            ]),
            Type.tuple([
              Type.bitstring("c"),
              Type.keywordList([[Type.atom("text"), Type.bitstring("ccc")]]),
            ]),
          ]),
          Type.list(),
        ]);
      }

      function expectedProps(propAValue) {
        return Type.map([
          [Type.atom("a"), Type.bitstring(propAValue)],
          [Type.atom("b"), Type.integer(222)],
          [Type.atom("c"), Type.bitstring("ccc")],
          [Type.atom("cid"), cid],
        ]);
      }

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
      );

      Renderer.renderDom(
        module2Node("first"),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](
          Type.atom("props"),
          ComponentRegistry.getComponentStruct(cid),
        ),
        expectedProps("first"),
      );

      Renderer.renderDom(
        module2Node("second"),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](
          Type.atom("props"),
          ComponentRegistry.getComponentStruct(cid),
        ),
        expectedProps("second"),
      );
    });

    it("init/2 is given a struct that already carries the props", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module3",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("label"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("Save")]]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // The fixture's init/2 copies component.props into state, so what it stored is what the
      // struct it was handed held.
      assert.deepStrictEqual(
        ComponentRegistry.getComponentState(cid),
        Type.map([
          [
            Type.atom("props_seen_by_init"),
            Type.map([
              [Type.atom("cid"), cid],
              [Type.atom("label"), Type.bitstring("Save")],
            ]),
          ],
        ]),
      );
    });

    it("with props and state", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module4"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("b"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("prop_b")]]),
          ]),
          Type.tuple([
            Type.bitstring("c"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("prop_c")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const entry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module4"),
        state: Type.map([[Type.atom("a"), Type.bitstring("state_a")]]),
      });

      ComponentRegistry.putEntry(cid, entry);

      const resultVDom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expectedVdom = [
        vnode("div", {attrs: {}, on: {}}, [
          "var_a = state_a, var_b = prop_b, var_c = prop_c",
        ]),
      ];

      assert.deepStrictEqual(resultVDom, expectedVdom);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            entryWithProps(
              entry,
              Type.map([
                [Type.atom("cid"), cid],
                [Type.atom("b"), Type.bitstring("prop_b")],
                [Type.atom("c"), Type.bitstring("prop_c")],
              ]),
            ),
          ],
        ]),
      );
    });

    it("cast props", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module16"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("prop_1"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("value_1")]]),
          ]),
          Type.tuple([
            Type.bitstring("prop_2"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.integer(2)])],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("prop_3"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("aaa")],
              [Type.atom("expression"), Type.tuple([Type.integer(2)])],
              [Type.atom("text"), Type.bitstring("bbb")],
            ]),
          ]),
          Type.tuple([
            Type.bitstring("prop_4"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("value_4")]]),
          ]),
        ]),
        Type.list(),
      ]);

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module16"),
      );

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected =
        'component vars = %{__hologram_vars__: true, cid: "my_component", prop_1: "value_1", prop_2: 2, prop_3: "aaa2bbb"}';

      assert.equal(result, expected);
    });

    it("with state that init/2 put without declaring it", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.StateError",
        'state "b" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9", but init/2 put it - declare it with state/2 or state/3',
      );

      assert.deepStrictEqual(ComponentRegistry.entries, Type.map());
    });

    it("with unregistered var used", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module18"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("111")]]),
          ]),
          Type.tuple([
            Type.bitstring("c"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("333")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const entry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module18"),
        state: Type.map([[Type.atom("b"), Type.integer(222)]]),
      });

      ComponentRegistry.putEntry(cid, entry);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.MisuseError",
        'undefined var @c in the template of "Hologram.Test.Fixtures.Template.Renderer.Module18", ' +
          "available vars: @a, @b, @cid",
      );
    });

    it("with unregistered var used, state with nil and non-atom keys", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module124"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const entry = componentRegistryEntryFixture({
        module: Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.Module124",
        ),
        state: Type.map([
          [Type.atom("b"), Type.integer(222)],
          [Type.bitstring("c"), Type.integer(333)],
          [Type.nil(), Type.integer(444)],
        ]),
      });

      ComponentRegistry.putEntry(cid, entry);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          ),
        "Hologram.MisuseError",
        'undefined var @c in the template of "Hologram.Test.Fixtures.Template.Renderer.Module124", ' +
          "available vars: @b, @cid, @nil",
      );
    });

    it("with unregistered var used, when the KeyError can't be normalized", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.Module124",
      );

      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const state = Type.map([[Type.atom("b"), Type.integer(222)]]);
      const entry = componentRegistryEntryFixture({module, state});

      ComponentRegistry.putEntry(cid, entry);

      const normalizeError = sinon
        .stub(Interpreter, "normalizeError")
        .throws(new TypeError("my fault"));

      // Raises as a compiled template does, with the map in the reason.
      const dotOperator = sinon
        .stub(Interpreter, "dotOperator")
        .callsFake((map, key) =>
          Erlang["error/1"](Type.tuple([Type.atom("badkey"), key, map])),
        );

      let caught;

      try {
        Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);
      } catch (error) {
        caught = error;
      } finally {
        dotOperator.restore();
        normalizeError.restore();
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(caught.type, "Hologram.MisuseError");

      assert.include(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        caught.text,
        'undefined var @c in the template of "Hologram.Test.Fixtures.Template.Renderer.Module124"',
      );
    });

    it("with unregistered var used, the error carries the stacktrace of the KeyError it replaces", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.Module124",
      );

      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const state = Type.map([[Type.atom("b"), Type.integer(222)]]);
      const entry = componentRegistryEntryFixture({module, state});

      ComponentRegistry.putEntry(cid, entry);

      const vars = Type.map([
        [Type.atom("__hologram_vars__"), Type.boolean(true)],
        [Type.atom("b"), Type.integer(222)],
        [Type.atom("cid"), cid],
      ]);

      CallStack.reset();
      globalThis.Hologram.config.stacktraces = true;

      let keyError;
      let misuseError;

      try {
        try {
          Interpreter.callAnonymousFunction(
            Interpreter.moduleProxy(module)["template/0"](),
            [vars],
          );
        } catch (error) {
          keyError = error;
        }

        try {
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );
        } catch (error) {
          misuseError = error;
        }
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(misuseError.type, "Hologram.MisuseError");
      assert.deepStrictEqual(misuseError.stacktrace, keyError.stacktrace);
    });

    it("with unregistered var used, the error carries the trace depth of the KeyError it replaces", () => {
      const module = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.Module124",
      );

      const node = Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const state = Type.map([[Type.atom("b"), Type.integer(222)]]);
      const entry = componentRegistryEntryFixture({module, state});

      ComponentRegistry.putEntry(cid, entry);

      const callAnonymousFunction = Interpreter.callAnonymousFunction;

      // The KeyError is raised with a depth other than the one the error that replaces it starts with.
      const stub = sinon
        .stub(Interpreter, "callAnonymousFunction")
        .callsFake((...args) => {
          try {
            return callAnonymousFunction(...args);
          } catch (error) {
            error.maxTraceDepth = 3;
            throw error;
          }
        });

      let misuseError;

      try {
        Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);
      } catch (error) {
        misuseError = error;
      } finally {
        stub.restore();
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(misuseError.type, "Hologram.MisuseError");
      assert.equal(misuseError.maxTraceDepth, 3);
    });
  });

  // A stateful component's identity is {module, cid}, so a cid rendered by a different module than
  // the registered one is a different component - it must not inherit the previous module's state.
  describe("module swap under a cid", () => {
    const module3 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module3",
    );
    const module4 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module4",
    );

    const componentNode = (module) =>
      Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

    const registeredState = Type.map([
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
    ]);

    it("different module under the same cid re-initializes the component", () => {
      ComponentRegistry.putEntry(
        cid,
        componentRegistryEntryFixture({
          module: module4,
          state: registeredState,
        }),
      );

      const resultVdom = Renderer.renderDom(
        componentNode(module3),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Module3's init/2 puts %{a: 11, b: 22}, so the state of the swapped-out module is gone.
      assert.deepStrictEqual(resultVdom, [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 11, state_b = 22"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: module3,
              props: Type.map([[Type.atom("cid"), cid]]),
              state: Type.map([
                [Type.atom("a"), Type.integer(11)],
                [Type.atom("b"), Type.integer(22)],
              ]),
            }),
          ],
        ]),
      );
    });

    it("same module under the same cid keeps the state", () => {
      const entry = componentRegistryEntryFixture({
        module: module3,
        state: registeredState,
      });

      ComponentRegistry.putEntry(cid, entry);

      const resultVdom = Renderer.renderDom(
        componentNode(module3),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(resultVdom, [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 1, state_b = 2"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [cid, entryWithProps(entry, Type.map([[Type.atom("cid"), cid]]))],
        ]),
      );
    });

    it("different module under the same cid re-emits the context of the new module", () => {
      ComponentRegistry.putEntry(
        cid,
        componentRegistryEntryFixture({
          module: module4,
          emittedContext: Type.map([
            [Type.atom("my_key"), Type.bitstring("swapped_out_value")],
          ]),
          state: registeredState,
        }),
      );

      Renderer.renderDom(
        componentNode(module3),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        ComponentRegistry.getComponentEmittedContext(cid),
        Type.map(),
      );
    });

    it("a dynamic tag swapping the module under a cid re-initializes the component", () => {
      ComponentRegistry.putEntry(
        cid,
        componentRegistryEntryFixture({
          module: module4,
          state: registeredState,
        }),
      );

      const node = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([module3]),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const resultVdom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(resultVdom, [
        vnode("div", {attrs: {}, on: {}}, ["state_a = 11, state_b = 22"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.getComponentModule(cid),
        module3,
      );
    });

    describe("with a process of the component's actions", () => {
      const epoch = 7;
      let originalEpoch, process;

      const renderWithRegistered = (module) => {
        ComponentRegistry.putEntry(
          cid,
          componentRegistryEntryFixture({module, state: registeredState}),
        );

        process = ComponentProcesses.take(epoch, cid, module);

        Renderer.renderDom(
          componentNode(module3),
          context,
          slots,
          defaultTarget,
          parentTagName,
        );
      };

      beforeEach(() => {
        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = Scheduler;

        originalEpoch = PageEpochs.componentsEpoch;
        PageEpochs.componentsEpoch = epoch;
      });

      afterEach(() => {
        PageEpochs.componentsEpoch = originalEpoch;
        Renderer.isServedStateRender = false;

        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = null;
      });

      it("different module under the same cid ends the process", () => {
        renderWithRegistered(module4);

        assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
      });

      it("different module under the same cid can take the name of the process's ETS table in init/2", () => {
        const tableName = Type.atom("my_table");

        const createTable = () =>
          Erlang_Ets["new/2"](tableName, Type.list([Type.atom("named_table")]));

        ComponentRegistry.putEntry(
          cid,
          componentRegistryEntryFixture({
            module: module4,
            state: registeredState,
          }),
        );

        process = ComponentProcesses.take(epoch, cid, module4);
        Scheduler.runIn(process, createTable, []);

        const moduleProxy =
          globalThis.Elixir_Hologram_Test_Fixtures_Template_Renderer_Module3;

        const originalInit = moduleProxy["init/2"];
        let createdTable;

        const stub = sinon
          .stub(moduleProxy, "init/2")
          .callsFake((props, component) => {
            createdTable = createTable();
            return originalInit(props, component);
          });

        try {
          Renderer.renderDom(
            componentNode(module3),
            context,
            slots,
            defaultTarget,
            parentTagName,
          );
        } finally {
          stub.restore();
        }

        assert.deepStrictEqual(createdTable, tableName);
      });

      it("same module under the same cid keeps the process", () => {
        renderWithRegistered(module3);

        assert.isNull(process.exitReason);
      });

      it("different module in the served state's render keeps the process", () => {
        Renderer.isServedStateRender = true;
        renderWithRegistered(module4);

        // The component did run its init/2.
        assert.deepStrictEqual(
          ComponentRegistry.getComponentModule(cid),
          module3,
        );

        assert.isNull(process.exitReason);
      });
    });
  });

  describe("default slot", () => {
    it("with single node", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
        Type.list(),
        Type.keywordList([[Type.atom("text"), Type.bitstring("123")]]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["abc123xyz"]);
    });

    it("with multiple nodes", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
        Type.list(),
        Type.keywordList([
          [Type.atom("text"), Type.bitstring("123")],
          [Type.atom("expression"), Type.tuple([Type.integer(456)])],
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["abc123456xyz"]);
    });

    // A template that puts its own <slot /> inside a component usage passes the content on, and the
    // content is still the writer's, however many templates pass it on.
    it("a prop error in slot content passed on through a nested slot names the template that wrote it", () => {
      for (const passingModule of ["Module114", "Module115"]) {
        const node = Type.tuple([
          Type.atom("component"),
          Type.alias(
            `Hologram.Test.Fixtures.Template.Renderer.${passingModule}`,
          ),
          Type.list(),
          Type.list([
            Type.tuple([
              Type.atom("component"),
              Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module89"),
              Type.list(),
              Type.list(),
            ]),
          ]),
        ]);

        assertBoxedError(
          () =>
            Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
              Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
              null,
            ),
          "Hologram.PropError",
          'component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", ' +
            'rendered from "Hologram.Test.Fixtures.Template.Renderer.Module64"',
        );
      }
    });

    it("slot content passed on through a nested slot renders in its place", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module115"),
        Type.list(),
        Type.keywordList([[Type.atom("text"), Type.bitstring("123")]]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["abc123xyz"]);
    });

    it("nested components with slots, no slot tag in the top component template, not using vars", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("component"),
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module9"),
            Type.list(),
            Type.keywordList([[Type.atom("text"), Type.bitstring("789")]]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["abcdef789uvwxyz"]);
    });

    it("nested components with slots, no slot tag in the top component template, using vars", () => {
      const cid10 = Type.bitstring("component_10");
      const cid11 = Type.bitstring("component_11");
      const cid12 = Type.bitstring("component_12");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module10"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid10]]),
          ]),
        ]),
        Type.list(),
      ]);

      const entry10 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module10"),
        state: Type.map([[Type.atom("a"), Type.integer(10)]]),
      });

      ComponentRegistry.putEntry(cid10, entry10);

      const entry11 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module11"),
        state: Type.map([[Type.atom("a"), Type.integer(11)]]),
      });

      ComponentRegistry.putEntry(cid11, entry11);

      const entry12 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module12"),
        state: Type.map([[Type.atom("a"), Type.integer(12)]]),
      });

      ComponentRegistry.putEntry(cid12, entry12);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["10,11,10,12,10"]);

      assertBoxedStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid10,
            entryWithProps(entry10, Type.map([[Type.atom("cid"), cid10]])),
          ],
          [
            cid11,
            entryWithProps(entry11, Type.map([[Type.atom("cid"), cid11]])),
          ],
          [
            cid12,
            entryWithProps(entry12, Type.map([[Type.atom("cid"), cid12]])),
          ],
        ]),
      );
    });

    it("nested components with slots, slot tag in the top component template, not using vars", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module31"),
        Type.list(),
        Type.keywordList([[Type.atom("text"), Type.bitstring("abc")]]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "31a,32a,31b,33a,31c,abc,31x,33z,31y,32z,31z",
      ]);
    });

    it("nested components with slots, slot tag in the top component template, using vars", () => {
      const cid34 = Type.bitstring("component_34");
      const cid35 = Type.bitstring("component_35");
      const cid36 = Type.bitstring("component_36");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module34"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid34]]),
          ]),
          Type.tuple([
            Type.bitstring("a"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("34a_prop")]]),
          ]),
        ]),
        Type.keywordList([[Type.atom("text"), Type.bitstring("abc")]]),
      ]);

      const entry34 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module34"),
        state: Type.map([
          [Type.atom("b"), Type.bitstring("34b_state")],
          [Type.atom("c"), Type.bitstring("34c_state")],
          [Type.atom("x"), Type.bitstring("34x_state")],
          [Type.atom("y"), Type.bitstring("34y_state")],
          [Type.atom("z"), Type.bitstring("34z_state")],
        ]),
      });

      ComponentRegistry.putEntry(cid34, entry34);

      const entry35 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module35"),
        state: Type.map([[Type.atom("z"), Type.bitstring("35z_state")]]),
      });

      ComponentRegistry.putEntry(cid35, entry35);

      const entry36 = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module36"),
        state: Type.map([[Type.atom("z"), Type.bitstring("36z_state")]]),
      });

      ComponentRegistry.putEntry(cid36, entry36);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "34a_prop,35a_prop,34b_state,36a_prop,34c_state,abc,34x_state,36z_state,34y_state,35z_state,34z_state",
      ]);

      assertBoxedStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid34,
            entryWithProps(
              entry34,
              Type.map([
                [Type.atom("cid"), cid34],
                [Type.atom("a"), Type.bitstring("34a_prop")],
              ]),
            ),
          ],
          [
            cid35,
            entryWithProps(
              entry35,
              Type.map([
                [Type.atom("cid"), cid35],
                [Type.atom("a"), Type.bitstring("35a_prop")],
              ]),
            ),
          ],
          [
            cid36,
            entryWithProps(
              entry36,
              Type.map([
                [Type.atom("cid"), cid36],
                [Type.atom("a"), Type.bitstring("36a_prop")],
              ]),
            ),
          ],
        ]),
      );
    });

    it("with nested nil node resulting from if block", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module67"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["\n  \n"]);
    });
  });

  describe("dynamic tag node, element branch", () => {
    const dynamicTag = (
      value,
      attrsDom = Type.list(),
      childrenDom = Type.list(),
    ) =>
      Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([value]),
        attrsDom,
        childrenDom,
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    it("without attributes or children", () => {
      // <{"div"}></{"div"}>
      const result = render(dynamicTag(Type.bitstring("div")));

      assert.deepStrictEqual(result, vnode("div", {attrs: {}, on: {}}, []));
    });

    it("with attributes", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("attr_1"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("aaa")]]),
        ]),
        Type.tuple([
          Type.bitstring("attr_2"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(123)])],
          ]),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("div"), attrsDom));

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {attr_1: "aaa", attr_2: "123"}, on: {}}, []),
      );
    });

    it("with children", () => {
      const childrenDom = Type.list([
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("span"),
          Type.list(),
          Type.list([Type.tuple([Type.atom("text"), Type.bitstring("abc")])]),
        ]),
        Type.tuple([Type.atom("text"), Type.bitstring("xyz")]),
      ]);

      const result = render(
        dynamicTag(Type.bitstring("div"), Type.list(), childrenDom),
      );

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {}, on: {}}, [
          vnode("span", {attrs: {}, on: {}}, ["abc"]),
          "xyz",
        ]),
      );
    });

    it("void element", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("attr_1"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("aaa")]]),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("img"), attrsDom));

      assert.deepStrictEqual(
        result,
        vnode("img", {attrs: {attr_1: "aaa"}, on: {}}, []),
      );
    });

    it("custom element", () => {
      const childrenDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("abc")]),
      ]);

      const result = render(
        dynamicTag(Type.bitstring("my-widget"), Type.list(), childrenDom),
      );

      assert.deepStrictEqual(
        result,
        vnode("my-widget", {attrs: {}, on: {}}, ["abc"]),
      );
    });

    it("named slot, window or document, with children", () => {
      for (const tagName of ["slot", "window", "document"]) {
        // <{"slot"}><span>abc</span></{"slot"}>
        const childrenDom = Type.list([
          Type.tuple([
            Type.atom("element"),
            Type.bitstring("span"),
            Type.list(),
            Type.list([Type.tuple([Type.atom("text"), Type.bitstring("abc")])]),
          ]),
        ]);

        const result = render(
          dynamicTag(Type.bitstring(tagName), Type.list(), childrenDom),
        );

        assert.deepStrictEqual(
          result,
          vnode(tagName, {attrs: {}, on: {}}, [
            vnode("span", {attrs: {}, on: {}}, ["abc"]),
          ]),
        );
      }
    });

    it("named slot, without children", () => {
      // <{"slot"}></{"slot"}>
      const slotsWithContent = Type.keywordList([
        [
          Type.atom("default"),
          Type.list([Type.tuple([Type.atom("text"), Type.bitstring("abc")])]),
        ],
      ]);

      const result = Renderer.renderDom(
        dynamicTag(Type.bitstring("slot")),
        context,
        slotsWithContent,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["abc"]);
    });

    it("named window or document, without children", () => {
      for (const tagName of ["window", "document"]) {
        // <{"window"}></{"window"}>
        const result = render(dynamicTag(Type.bitstring(tagName)));

        assert.deepStrictEqual(result, Type.nil());
      }
    });

    it("cid attribute is rendered as a plain HTML attribute", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("cid"),
          Type.keywordList([
            [Type.atom("text"), Type.bitstring("my_component")],
          ]),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("div"), attrsDom));

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {cid: "my_component"}, on: {}}, []),
      );
    });

    it("event attribute binds an event listener", () => {
      const actionSpecDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
      ]);

      const attrsDom = Type.list([
        Type.tuple([Type.bitstring("$click"), actionSpecDom]),
      ]);

      const result = render(dynamicTag(Type.bitstring("button"), attrsDom));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(Object.keys(result.data.on), ["click"]);

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      result.data.on.click("dummyEvent");

      sinon.assert.calledWith(
        stub,
        "dummyEvent",
        "click",
        actionSpecDom,
        defaultTarget,
      );

      UiEvents.handle.restore();
    });

    it("with spread", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([
            Type.map([
              [Type.atom("id"), Type.bitstring("my_id")],
              [Type.atom("class"), Type.bitstring("my_class")],
            ]),
          ]),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("div"), attrsDom));

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {class: "my_class", id: "my_id"}, on: {}}, []),
      );
    });

    it("with nested stateful component", () => {
      const childrenDom = Type.list([
        Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid]]),
            ]),
          ]),
          Type.list(),
        ]),
      ]);

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
      );

      const result = render(
        dynamicTag(Type.bitstring("div"), Type.list(), childrenDom),
      );

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {}, on: {}}, [
          vnode("div", {attrs: {}, on: {}}, ["abc"]),
        ]),
      );

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: Type.alias(
                "Hologram.Test.Fixtures.Template.Renderer.Module1",
              ),
              props: Type.map([[Type.atom("cid"), cid]]),
            }),
          ],
        ]),
      );
    });

    it("tag name with uppercase chars", () => {
      // <{"DIV"}></{"DIV"}>
      assertBoxedError(
        () => render(dynamicTag(Type.bitstring("DIV"))),
        "Hologram.MisuseError",
        "<DIV> rendered by a template has to be written <div> in HTML",
      );
    });

    it("tag name with mixed case chars", () => {
      // <{"dIV"}></{"dIV"}>
      assertBoxedError(
        () => render(dynamicTag(Type.bitstring("dIV"))),
        "Hologram.MisuseError",
        "<dIV> rendered by a template has to be written <div> in HTML",
      );
    });

    it("SVG tag name spelled the way the parser spells it, inside SVG", () => {
      // <svg><{"linearGradient"}></{"linearGradient"}></svg>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("svg"),
        Type.list(),
        Type.list([dynamicTag(Type.bitstring("linearGradient"))]),
      ]);

      assert.deepStrictEqual(
        render(node),
        vnode("svg", {attrs: {}, on: {}}, [
          vnode("linearGradient", {attrs: {}, on: {}}, []),
        ]),
      );
    });

    it("feDropShadow tag name, inside SVG", () => {
      // <svg><{"feDropShadow"}></{"feDropShadow"}></svg>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("svg"),
        Type.list(),
        Type.list([dynamicTag(Type.bitstring("feDropShadow"))]),
      ]);

      assert.deepStrictEqual(
        render(node),
        vnode("svg", {attrs: {}, on: {}}, [
          vnode("feDropShadow", {attrs: {}, on: {}}, []),
        ]),
      );
    });

    it("SVG tag name that lost its case, inside SVG", () => {
      // <svg><{"lineargradient"}></{"lineargradient"}></svg>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("svg"),
        Type.list(),
        Type.list([dynamicTag(Type.bitstring("lineargradient"))]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<lineargradient> rendered by a template has to be written <linearGradient> in SVG",
      );
    });

    it("SVG tag name spelled the way the parser spells it in SVG, outside SVG", () => {
      // <{"linearGradient"}></{"linearGradient"}>
      assertBoxedError(
        () => render(dynamicTag(Type.bitstring("linearGradient"))),
        "Hologram.MisuseError",
        "<linearGradient> rendered by a template has to be written <lineargradient> in HTML",
      );
    });

    it("attribute name with uppercase chars", () => {
      // <{"div"} tabIndex="1"></{"div"}>
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("tabIndex"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("1")]]),
        ]),
      ]);

      assertBoxedError(
        () => render(dynamicTag(Type.bitstring("div"), attrsDom)),
        "Hologram.MisuseError",
        "the tabIndex attribute on the <div> rendered by a template has to be written tabindex in HTML",
      );
    });

    it("tag name that names an Object.prototype member", () => {
      // <{"constructor"}></{"constructor"}>
      const result = render(dynamicTag(Type.bitstring("constructor")));

      assert.deepStrictEqual(
        result,
        vnode("constructor", {attrs: {}, on: {}}, []),
      );
    });

    it("recorded prop reads change nothing", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("title"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(123)])],
          ]),
          Type.list([Type.atom("x")]),
        ]),
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([Type.map([[Type.atom("lang"), Type.bitstring("aaa")]])]),
          Type.atom("all"),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("div"), attrsDom));

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {title: "123", lang: "aaa"}, on: {}}, []),
      );
    });

    it("a recorded spread next to an event and a key", () => {
      const attrsDom = Type.list([
        Type.tuple([
          Type.bitstring("$key"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("abc:0")]]),
        ]),
        Type.tuple([
          Type.bitstring("$click"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("my_action")]]),
        ]),
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([Type.map([[Type.atom("title"), Type.bitstring("aaa")]])]),
          Type.list([Type.atom("x")]),
        ]),
      ]);

      const result = render(dynamicTag(Type.bitstring("div"), attrsDom));

      assert.equal(result.key, "abc:0");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(result.data.attrs, {title: "aaa"});
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(typeof result.data.on.click, "function");
    });

    it("tag name made of script and another word", () => {
      // <{"script json"}><!DOCTYPE html>{"abc"}</{"script json"}>
      const childrenDom = Type.list([
        Type.tuple([Type.atom("doctype"), Type.bitstring("html")]),
        Type.tuple([
          Type.atom("expression"),
          Type.tuple([Type.bitstring("abc")]),
        ]),
      ]);

      const result = render(
        dynamicTag(Type.bitstring("script json"), Type.list(), childrenDom),
      );

      assert.deepStrictEqual(
        result,
        vnode("script json", {attrs: {}, on: {}}, ["abc"]),
      );
    });
  });

  describe("dynamic tag node, line break right after the start tag", () => {
    const dynamicTag = (tagName, children) =>
      Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring(tagName)]),
        Type.list(),
        Type.list(children),
      ]);

    const expression = (value) =>
      Type.tuple([
        Type.atom("expression"),
        Type.tuple([Type.bitstring(value)]),
      ]);

    const text = (value) =>
      Type.tuple([Type.atom("text"), Type.bitstring(value)]);

    const render = (node, ancestors = []) =>
      Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
        null,
        null,
        null,
        ancestors,
      );

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const childTexts = (vnode) => vnode.children.map((child) => child.text);

    const renderedTexts = (tagName, children) =>
      childTexts(render(dynamicTag(tagName, children)));

    it("dropped from the text", () => {
      // <{"pre"}>\nx</{"pre"}>
      for (const tagName of ["listing", "pre", "textarea"]) {
        for (const lineBreak of ["\n", "\r\n", "\r"]) {
          assert.deepStrictEqual(
            render(dynamicTag(tagName, [text(`${lineBreak}x`)])),
            vnode(tagName, {attrs: {}, on: {}}, ["x"]),
          );
        }
      }
    });

    it("only the first one is dropped", () => {
      assert.deepStrictEqual(renderedTexts("pre", [text("\n\nx\n")]), [
        "\nx\n",
      ]);

      assert.deepStrictEqual(renderedTexts("pre", [text("\r\n\r\nx")]), [
        "\r\nx",
      ]);

      assert.deepStrictEqual(renderedTexts("pre", [text("\n"), text("\nx")]), [
        "\nx",
      ]);
    });

    it("text that is only a line break leaves no node", () => {
      // <{"pre"}>\n</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [text("\n")]), []);

      // <{"pre"}>\n{"\nx"}</{"pre"}>
      assert.deepStrictEqual(
        renderedTexts("pre", [text("\n"), expression("\nx")]),
        ["\nx"],
      );
    });

    it("dropped before characters of several bytes", () => {
      // <{"pre"}>\né€😀</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [text("\né€😀")]), ["é€😀"]);
    });

    it("empty text leaves no node", () => {
      assert.deepStrictEqual(renderedTexts("pre", [text("")]), []);
    });

    it("no children", () => {
      // <{"pre"}></{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", []), []);
    });

    it("kept in a value", () => {
      // <{"pre"}>{"\nx"}</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [expression("\nx")]), [
        "\nx",
      ]);
    });

    it("kept after other content", () => {
      // <{"pre"}> \nx</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [text(" \nx")]), [" \nx"]);

      // <{"pre"}>{%if false}{/if}\nx</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [Type.nil(), text("\nx")]), [
        "\nx",
      ]);
    });

    it("kept in an element other than pre, textarea and listing", () => {
      // <{"div"}>\nx</{"div"}>
      assert.deepStrictEqual(renderedTexts("div", [text("\nx")]), ["\nx"]);
    });

    it("kept in textarea in SVG", () => {
      // <svg><{"textarea"}>\nx</{"textarea"}></svg>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("svg"),
        Type.list(),
        Type.list([dynamicTag("textarea", [text("\nx")])]),
      ]);

      assert.deepStrictEqual(childTexts(render(node).children[0]), ["\nx"]);
    });

    it("dropped when the elements it sits in aren't known", () => {
      // <hologram-fill><{"pre"}>\nx</{"pre"}></hologram-fill>
      const result = render(dynamicTag("pre", [text("\nx")]), null);

      assert.deepStrictEqual(childTexts(result), ["x"]);
    });

    it("kept in a tree the server rendered", () => {
      const node = Type.tuple([
        Type.atom("tree_element"),
        Type.bitstring("pre"),
        Type.list(),
        Type.list([text("\nx")]),
      ]);

      assert.deepStrictEqual(childTexts(render(node)), ["\nx"]);
    });

    // The name isn't known when the template compiles, so these three differ from a static tag.

    it("an if block's text loses it in slot content, and keeps it elsewhere", () => {
      // <{"pre"}>{%if true}\nx{/if}</{"pre"}>
      const node = dynamicTag("pre", [Type.list([text("\nx")])]);

      assert.deepStrictEqual(childTexts(render(node)), ["\nx"]);

      // <Module8><{"pre"}>{%if true}\nx{/if}</{"pre"}></Module8>
      const componentNode = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
        Type.list(),
        Type.list([node]),
      ]);

      assert.deepStrictEqual(render(componentNode), [
        "abc",
        vnode("pre", {attrs: {}, on: {}}, ["x"]),
        "xyz",
      ]);
    });

    it("text after an empty block loses it in slot content, and keeps it elsewhere", () => {
      // <{"pre"}>{%for item <- []}{item}{/for}\nx</{"pre"}>
      const node = dynamicTag("pre", [Type.list(), text("\nx")]);

      assert.deepStrictEqual(childTexts(render(node)), ["\nx"]);

      // <Module8><{"pre"}>{%for item <- []}{item}{/for}\nx</{"pre"}></Module8>
      const componentNode = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
        Type.list(),
        Type.list([node]),
      ]);

      assert.deepStrictEqual(render(componentNode), [
        "abc",
        vnode("pre", {attrs: {}, on: {}}, ["x"]),
        "xyz",
      ]);
    });

    it("an encoded carriage return is dropped, since the compiled template holds it decoded", () => {
      // <{"pre"}>&#13;x</{"pre"}>
      assert.deepStrictEqual(renderedTexts("pre", [text("\rx")]), ["x"]);
    });
  });

  describe("dynamic tag node, component branch", () => {
    const dynamicTag = (
      value,
      attrsDom = Type.list(),
      childrenDom = Type.list(),
    ) =>
      Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([value]),
        attrsDom,
        childrenDom,
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    it("stateless component without props", () => {
      // <{Module1} />
      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, ["abc"]),
      ]);
      assert.deepStrictEqual(ComponentRegistry.entries, Type.map());
    });

    it("stateless component with props", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.bitstring("a"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("ddd")]]),
        ]),
        Type.tuple([
          Type.bitstring("b"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(222)])],
          ]),
        ]),
        Type.tuple([
          Type.bitstring("c"),
          Type.keywordList([
            [Type.atom("text"), Type.bitstring("fff")],
            [Type.atom("expression"), Type.tuple([Type.integer(333)])],
            [Type.atom("text"), Type.bitstring("hhh")],
          ]),
        ]),
      ]);

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
          propsDom,
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = ddd, prop_b = 222, prop_c = fff333hhh",
        ]),
      ]);
    });

    it("stateful component", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.bitstring("cid"),
          Type.keywordList([[Type.atom("text"), cid]]),
        ]),
      ]);

      initComponentRegistryEntry(
        cid,
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
      );

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
          propsDom,
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, ["abc"]),
      ]);

      assert.deepStrictEqual(
        ComponentRegistry.entries,
        Type.map([
          [
            cid,
            componentRegistryEntryFixture({
              module: Type.alias(
                "Hologram.Test.Fixtures.Template.Renderer.Module1",
              ),
              props: Type.map([[Type.atom("cid"), cid]]),
            }),
          ],
        ]),
      );
    });

    it("undeclared props are dropped", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.bitstring("my_undeclared_prop"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("my_value")]]),
        ]),
      ]);

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
          propsDom,
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, ["abc"]),
      ]);
    });

    it("event attributes are not passed as props", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.bitstring("$click"),
          Type.keywordList([[Type.atom("text"), Type.bitstring("my_action")]]),
        ]),
      ]);

      const node = dynamicTag(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
        propsDom,
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        'undefined var @a in the template of "Hologram.Test.Fixtures.Template.Renderer.Module2", ' +
          "no vars are available",
      );
    });

    it("with slot content", () => {
      const childrenDom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("123")],
      ]);

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module8"),
          Type.list(),
          childrenDom,
        ),
      );

      assert.deepStrictEqual(result, ["abc123xyz"]);
    });

    it("with prop spread", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([
            Type.map([
              [Type.atom("a"), Type.bitstring("ddd")],
              [Type.atom("b"), Type.integer(222)],
              [Type.atom("c"), Type.bitstring("fff")],
            ]),
          ]),
        ]),
      ]);

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
          propsDom,
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = ddd, prop_b = 222, prop_c = fff",
        ]),
      ]);
    });

    it("recorded prop reads change nothing", () => {
      const propsDom = Type.list([
        Type.tuple([
          Type.bitstring("a"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(1)])],
          ]),
        ]),
        Type.tuple([
          Type.bitstring("b"),
          Type.keywordList([
            [Type.atom("expression"), Type.tuple([Type.integer(2)])],
          ]),
          Type.list([Type.atom("x")]),
        ]),
        Type.tuple([
          Type.atom("spread"),
          Type.tuple([Type.map([[Type.atom("c"), Type.integer(3)]])]),
          Type.atom("all"),
        ]),
      ]);

      const result = render(
        dynamicTag(
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module2"),
          propsDom,
        ),
      );

      assert.deepStrictEqual(result, [
        vnode("div", {attrs: {}, on: {}}, [
          "prop_a = 1, prop_b = 2, prop_c = 3",
        ]),
      ]);
    });
  });

  describe("dynamic tag node, slots", () => {
    it("slot content is expanded through dynamic tag children", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module87"),
        Type.list(),
        Type.keywordList([[Type.atom("text"), Type.bitstring("abc")]]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, [
        "87a,32a,87b,",
        vnode("div", {attrs: {}, on: {}}, ["abc"]),
        ",87x,32z,87z",
      ]);
    });
  });

  describe("dynamic tag node, invalid tag name value", () => {
    const render = (value) =>
      Renderer.renderDom(
        Type.tuple([
          Type.atom("dynamic_tag"),
          Type.tuple([value]),
          Type.list(),
          Type.list(),
        ]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

    const assertNotAComponent = (value, inspectedValue) =>
      assertBoxedError(
        () => render(value),
        "ArgumentError",
        `dynamic tag expression must evaluate to a component module or an HTML tag name string, got: ${inspectedValue}, which is not a component module`,
      );

    it("non-component atom", () => {
      assertNotAComponent(Type.atom("div"), ":div");
    });

    it("page module", () => {
      assertNotAComponent(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module14"),
        "Hologram.Test.Fixtures.Template.Renderer.Module14",
      );
    });

    it("nil", () => {
      assertNotAComponent(Type.nil(), "nil");
    });

    it("integer", () => {
      assertBoxedError(
        () => render(Type.integer(123)),
        "ArgumentError",
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: 123",
      );
    });

    it("non-binary bitstring", () => {
      assertBoxedError(
        () => render(Type.bitstring([1, 1])),
        "ArgumentError",
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: <<3::size(2)>>",
      );
    });

    it("map", () => {
      assertBoxedError(
        () => render(Type.map([[Type.atom("a"), Type.integer(1)]])),
        "ArgumentError",
        "dynamic tag expression must evaluate to a component module or an HTML tag name string, got: %{a: 1}",
      );
    });

    it("component module missing from the page bundle", () => {
      assert.throw(
        () =>
          render(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module999"),
          ),
        HologramRuntimeError,
        "module Hologram.Test.Fixtures.Template.Renderer.Module999 is not available on the client, because it was not reachable from client code at compile time",
      );
    });
  });

  describe("window node", () => {
    beforeEach(() => {
      Renderer.listenerBindings = [];
    });

    // The once tests below mark the real window, which is never collected, so the fired-state would
    // otherwise persist into later tests. Reset it after each so the suite stays order-independent.
    afterEach(() => {
      Once.reset();
    });

    it("renders nil and collects the binding scoped to the enclosing component", () => {
      // <window $key_down="my_action" />
      const actionSpecDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
      ]);

      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("window"),
        Type.list([Type.tuple([Type.bitstring("$key_down"), actionSpecDom])]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, Type.nil());
      assert.equal(Renderer.listenerBindings.length, 1);
      assert.equal(Renderer.listenerBindings[0].key, "bubble:keydown");
      assert.equal(Renderer.listenerBindings[0].target, window);

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      Renderer.listenerBindings[0].handler("dummyEvent");

      sinon.assert.calledWith(
        stub,
        "dummyEvent",
        "keydown",
        actionSpecDom,
        defaultTarget,
      );

      UiEvents.handle.restore();
    });

    it("collects a binding per window event", () => {
      // <window $key_down="my_down_action" $key_up="my_up_action" />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("window"),
        Type.list([
          Type.tuple([
            Type.bitstring("$key_down"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_down_action")]),
            ]),
          ]),
          Type.tuple([
            Type.bitstring("$key_up"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_up_action")]),
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      assert.deepStrictEqual(
        Renderer.listenerBindings.map((binding) => binding.key),
        ["bubble:keydown", "bubble:keyup"],
      );
    });

    it("collects nothing for a bare window tag", () => {
      // <window />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("window"),
        Type.list(),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, Type.nil());
      assert.equal(Renderer.listenerBindings.length, 0);
    });

    it("drops a binding whose once modifier has fired", () => {
      // <window $key_down.once="my_action" />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("window"),
        Type.list([
          Type.tuple([
            Type.bitstring("$key_down"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // Before firing, the binding resolves into the desired set.
      assert.equal(Renderer.resolveListenerBindings().length, 1);

      // A window binding keys once on the window target and its push position.
      const {target, slotKey} = Renderer.listenerBindings[0];
      Once.markFired(target, slotKey);

      // Now it is dropped, so reconcile detaches its real listener.
      assert.equal(Renderer.resolveListenerBindings().length, 0);
    });

    it("keeps a non-once binding that reuses a spent once binding's slot", () => {
      // A listener slot is positional across a render's listener bindings, so when the binding set
      // changes a non-once binding can inherit the slot a spent once binding held. A throwaway
      // stand-in for the shared window/document target keeps this fired-state from leaking to other
      // tests; a prior render's spent once binding marked this (target, slot).
      const target = {};
      Once.markFired(target, 0);

      // This render, a non-once binding takes the same slot on the same target. The drop is gated on
      // the binding's own once flag, so the inherited fired-state must not suppress it.
      Renderer.listenerBindings = [
        {
          target,
          key: "bubble:keyup",
          attach: () => {},
          handler: () => {},
          slotKey: 0,
          once: false,
        },
      ];

      assert.equal(Renderer.resolveListenerBindings().length, 1);
    });
  });

  describe("document node", () => {
    beforeEach(() => {
      Renderer.listenerBindings = [];
    });

    it("renders nil and collects the binding with the document target", () => {
      // <document $key_down="my_action" />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("document"),
        Type.list([
          Type.tuple([
            Type.bitstring("$key_down"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, Type.nil());
      assert.equal(Renderer.listenerBindings.length, 1);
      assert.equal(Renderer.listenerBindings[0].key, "bubble:keydown");
      assert.equal(Renderer.listenerBindings[0].target, document);
    });
  });

  describe("click_outside binding", () => {
    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    const clickOutsideElement = (specDom, children = Type.list()) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([Type.tuple([Type.bitstring("$click_outside"), specDom])]),
        children,
      ]);

    beforeEach(() => {
      Renderer.listenerBindings = [];
    });

    afterEach(() => {
      sinon.restore();
    });

    it("attaches no per-element listener and collects a document-level click binding", () => {
      // <div $click_outside="my_action"></div>
      const vdom = Renderer.renderDom(
        clickOutsideElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(vdom.data.on, {});

      assert.equal(Renderer.listenerBindings.length, 1);
      assert.equal(Renderer.listenerBindings[0].target, document);

      // Capture phase (key prefix) so the opening click - which renders the element synchronously,
      // mid-bubble - is not seen as an outside click by the listener it installs.
      assert.equal(Renderer.listenerBindings[0].key, "capture:click");
    });

    it("dispatches only when the click lands outside the bound element", () => {
      const vdom = Renderer.renderDom(
        clickOutsideElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Snabbdom sets `.elm` during patch; emulate the bound element's containment here.
      const insideTarget = {};
      const outsideTarget = {};
      vdom.elm = {contains: (target) => target === insideTarget};

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      const handler = Renderer.listenerBindings[0].handler;

      handler({target: insideTarget});
      sinon.assert.notCalled(stub);

      const outsideEvent = {target: outsideTarget};
      handler(outsideEvent);

      sinon.assert.calledOnceWithExactly(
        stub,
        outsideEvent,
        "click_outside",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        false,
      );

      UiEvents.handle.restore();
    });

    it("tells a click inside a form with a field named contains", () => {
      const vdom = Renderer.renderDom(
        clickOutsideElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const form = document.createElement("form");
      form.innerHTML = '<input name="contains">';
      hideFormProperties(form);
      vdom.elm = form;

      const stub = sinon.stub(UiEvents, "handle").returns(null);
      const handler = Renderer.listenerBindings[0].handler;

      handler({target: form.firstChild});
      sinon.assert.notCalled(stub);

      handler({target: document.body});
      sinon.assert.calledOnce(stub);
    });

    it("nested bindings each gate on their own subtree", () => {
      // <div $click_outside="outer_action"><div $click_outside="inner_action"></div></div>
      const outerSpecDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("outer_action")]),
      ]);

      const innerSpecDom = Type.list([
        Type.tuple([Type.atom("text"), Type.bitstring("inner_action")]),
      ]);

      const outerVdom = Renderer.renderDom(
        clickOutsideElement(
          outerSpecDom,
          Type.list([clickOutsideElement(innerSpecDom)]),
        ),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const innerVdom = outerVdom.children[0];

      // A click inside the outer element but outside the inner one.
      outerVdom.elm = {contains: () => true};
      innerVdom.elm = {contains: () => false};

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      const event = {target: {}};
      Renderer.listenerBindings.forEach((binding) => binding.handler(event));

      // Only the inner binding (whose subtree excludes the target) dispatches.
      sinon.assert.calledOnceWithExactly(
        stub,
        event,
        "click_outside",
        innerSpecDom,
        defaultTarget,
        false,
        false,
        false,
      );

      UiEvents.handle.restore();
    });

    it("with a once modifier fires once across repeated outside clicks, then re-arms on a re-created element", () => {
      // <div $click_outside.once="my_action"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$click_outside"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
        Type.list(),
      ]);

      const vdom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Every click lands outside the bound element. once keys on the element, read live from `.elm`.
      vdom.elm = {contains: () => false};

      const dispatch = sinon.spy();
      sinon.stub(UiEvents, "handle").returns(dispatch);
      const holdStub = sinon.stub(ClickHold, "hold");

      const handler = Renderer.listenerBindings[0].handler;

      handler({target: {}});
      handler({target: {}});
      handler({target: {}});

      // Spent after the first outside click; later ones are no-ops, which hold nothing.
      sinon.assert.calledOnce(dispatch);
      sinon.assert.calledOnce(holdStub);

      // A re-created element is a new node with no fired-state, so the binding re-arms.
      vdom.elm = {contains: () => false};
      handler({target: {}});

      sinon.assert.calledTwice(dispatch);
    });

    describe("hold on the dispatches of the click", () => {
      let dispatch, handleStub, handler, holdStub, insideTarget, vdom;

      beforeEach(() => {
        vdom = Renderer.renderDom(
          clickOutsideElement(actionSpecDom),
          context,
          slots,
          defaultTarget,
          parentTagName,
        );

        insideTarget = {};
        vdom.elm = {contains: (target) => target === insideTarget};

        dispatch = sinon.spy();

        handleStub = sinon.stub(UiEvents, "handle").returns(dispatch);

        holdStub = sinon.stub(ClickHold, "hold");
        handler = Renderer.listenerBindings[0].handler;
      });

      it("is made by an outside click before it dispatches", () => {
        const event = {target: {}};
        handler(event);

        sinon.assert.calledOnceWithExactly(holdStub, event, vdom.elm, 0);
        sinon.assert.calledOnce(dispatch);
        sinon.assert.callOrder(holdStub, dispatch);
      });

      it("keeps a binding that dispatched in it from dispatching again", () => {
        const hasDispatchedStub = sinon
          .stub(ClickHold, "hasDispatched")
          .returns(true);

        handler({target: {}});

        sinon.assert.calledOnceWithExactly(hasDispatchedStub, vdom.elm, 0);
        sinon.assert.notCalled(holdStub);
        sinon.assert.notCalled(dispatch);
      });

      it("isn't made by an inside click", () => {
        handler({target: insideTarget});

        sinon.assert.notCalled(holdStub);
      });

      it("isn't made by a disabled binding", () => {
        handleStub.returns(null);
        handler({target: {}});

        sinon.assert.notCalled(holdStub);
      });
    });

    describe("with the markup in the document", () => {
      const patch = init(Vdom.patchModules, Vdom.domApi);

      let clock, container, executeActionStub, vdom;

      const textSpecDom = (text) =>
        Type.keywordList([[Type.atom("text"), Type.bitstring(text)]]);

      const modifiersDom = (modifiers) =>
        Type.map(
          Object.entries(modifiers).map(([name, value]) => [
            Type.atom(name),
            value === true ? Type.boolean(true) : Type.integer(value),
          ]),
        );

      const element = (tagName, attrs, children = []) =>
        Type.tuple([
          Type.atom("element"),
          Type.bitstring(tagName),
          Type.list(
            attrs.map(([name, specDom, modifiers]) =>
              Type.tuple(
                modifiers
                  ? [Type.bitstring(name), specDom, modifiersDom(modifiers)]
                  : [Type.bitstring(name), specDom],
              ),
            ),
          ),
          Type.list(children),
        ]);

      const render = (children) => {
        Renderer.listenerBindings = [];

        const newVdom = Renderer.renderDom(
          element("div", [], children),
          context,
          slots,
          defaultTarget,
          parentTagName,
        );

        patch(vdom, newVdom);
        vdom = newVdom;
        EventListenerRegistry.reconcile(Renderer.listenerBindings);
      };

      // The bound element next to a button with an action of its own.
      const renderWithButton = (modifiers) =>
        render([
          element("button", [["$click", textSpecDom("clicked")]]),
          element("div", [["$click_outside", actionSpecDom, modifiers]]),
        ]);

      const clickButton = () => container.querySelector("button").click();

      const executedActions = () =>
        executeActionStub
          .getCalls()
          .map((call) =>
            Type.atomToString(
              Erlang_Maps["get/2"](Type.atom("name"), call.args[0]),
            ),
          );

      // Clicks the element and returns whether the click's default was prevented.
      const isClickPrevented = (selector) => {
        const event = new window.MouseEvent("click", {
          bubbles: true,
          cancelable: true,
        });

        container.querySelector(selector).dispatchEvent(event);

        return event.defaultPrevented;
      };

      beforeEach(() => {
        clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
        ActionQueue.entries = [];
        executeActionStub = sinon.stub(ActionRunner, "execute");

        container = document.createElement("div");
        vdom = document.createElement("div");
        container.appendChild(vdom);
        document.body.appendChild(container);
      });

      afterEach(() => {
        ClickHold.release();
        Debouncer.cancelAll();
        Throttler.cancelAll();
        EventListenerRegistry.reconcile([]);
        container.remove();
        ActionQueue.entries = [];
        clock.restore();
      });

      it("runs the clicked element's action with the values of the markup that was clicked", () => {
        // <button $click={:set_open, value: !@open?}></button>
        // {%if @open?}<ul $click_outside="my_action"></ul>{/if}
        const renderMenu = (isOpen) =>
          render([
            element("button", [
              [
                "$click",
                Type.keywordList([
                  [
                    Type.atom("expression"),
                    Type.tuple([
                      Type.atom("set_open"),
                      Type.keywordList([
                        [Type.atom("value"), Type.boolean(!isOpen)],
                      ]),
                    ]),
                  ],
                ]),
              ],
            ]),
            ...(isOpen
              ? [element("ul", [["$click_outside", actionSpecDom]])]
              : []),
          ]);

        // The $click_outside action closes the menu.
        executeActionStub.onFirstCall().callsFake(() => renderMenu(false));
        renderMenu(true);

        container.querySelector("button").click();

        sinon.assert.calledTwice(executeActionStub);
        assert.isNull(container.querySelector("ul"));

        const params = Erlang_Maps["get/2"](
          Type.atom("params"),
          executeActionStub.secondCall.args[0],
        );

        assert.deepStrictEqual(
          Erlang_Maps["get/2"](Type.atom("value"), params),
          Type.boolean(false),
        );
      });

      it("runs the actions of a clicked element that its action removes", () => {
        // {%if @open?}
        //   <div $click_outside="my_action"></div>
        //   <ul $click="ancestor"><input type="checkbox" $change="change" /></ul>
        // {/if}
        const renderList = (isOpen) =>
          render(
            isOpen
              ? [
                  element("div", [["$click_outside", actionSpecDom]]),
                  element(
                    "ul",
                    [["$click", textSpecDom("ancestor")]],
                    [
                      element("input", [
                        ["type", textSpecDom("checkbox")],
                        ["$change", textSpecDom("change")],
                      ]),
                    ],
                  ),
                ]
              : [],
          );

        executeActionStub.onFirstCall().callsFake(() => renderList(false));
        renderList(true);

        container.querySelector("input").click();
        clock.tick(0);

        assert.isNull(container.querySelector("ul"));

        assert.deepStrictEqual(executedActions(), [
          "my_action",
          "ancestor",
          "change",
        ]);
      });

      it("dispatches once for a click on a label, which clicks its input too", () => {
        // <label><input type="checkbox" /></label><div $click_outside="my_action"></div>
        render([
          element(
            "label",
            [],
            [element("input", [["type", textSpecDom("checkbox")]])],
          ),
          element("div", [["$click_outside", actionSpecDom]]),
        ]);

        container.querySelector("label").click();
        clock.tick(0);

        assert.isTrue(container.querySelector("input").checked);
        sinon.assert.calledOnce(executeActionStub);

        container.querySelector("label").click();
        clock.tick(0);

        sinon.assert.calledTwice(executeActionStub);
      });

      describe("debounce", () => {
        it("dispatches once after the window, behind the clicked element's action, and doesn't hold the click", () => {
          // <button $click="clicked"></button><div $click_outside.debounce(300)="my_action"></div>
          renderWithButton({debounce: 300});

          const holdSpy = sinon.spy(ClickHold, "hold");

          clickButton();
          clock.tick(299);
          clickButton();
          clock.tick(299);

          assert.deepStrictEqual(executedActions(), ["clicked", "clicked"]);

          clock.tick(1);

          assert.deepStrictEqual(executedActions(), [
            "clicked",
            "clicked",
            "my_action",
          ]);

          clock.tick(1000);

          assert.equal(executeActionStub.callCount, 3);
          sinon.assert.notCalled(holdSpy);
        });

        describe("in a form that is submitted", () => {
          // <form $submit="{name}_submitted">
          //   <button type="button"></button>
          //   <button type="submit"></button>
          //   {%if @open?}
          //     <div $click_outside.debounce(300)="my_action"><input name="{name}" value="abc" /></div>
          //   {/if}
          // </form>
          const form = (name, isOpen, modifiers) =>
            element(
              "form",
              [
                ["id", textSpecDom(name)],
                ["$submit", textSpecDom(`${name}_submitted`)],
              ],
              [
                element("button", [["type", textSpecDom("button")]]),
                element("button", [["type", textSpecDom("submit")]]),
                ...(isOpen
                  ? [
                      element(
                        "div",
                        [["$click_outside", actionSpecDom, modifiers]],
                        [
                          element("input", [
                            ["name", textSpecDom(name)],
                            ["value", textSpecDom("abc")],
                          ]),
                        ],
                      ),
                    ]
                  : []),
              ],
            );

          const renderForm = (isOpen, modifiers = {debounce: 300}) =>
            render([form("f", isOpen, modifiers)]);

          // The executed actions, each with the names of the form fields it got, if any.
          const executedWithFields = () =>
            executeActionStub.getCalls().map(({args: [action]}) => {
              const name = Type.atomToString(
                Erlang_Maps["get/2"](Type.atom("name"), action),
              );

              if (!name.endsWith("_submitted")) {
                return name;
              }

              const params = Erlang_Maps["get/2"](Type.atom("params"), action);
              const event = Erlang_Maps["get/2"](Type.atom("event"), params);

              return [
                name,
                Array.from(Type.mapEntries(event), ([key]) =>
                  Bitstring.toText(key),
                ),
              ];
            });

          beforeEach(() => {
            document.addEventListener("submit", ClickHold.flushForm, true);

            // The $click_outside action closes the panel.
            executeActionStub.callsFake((action) => {
              const name = Erlang_Maps["get/2"](Type.atom("name"), action);

              if (Type.atomToString(name) === "my_action") {
                renderForm(false);
              }
            });
          });

          afterEach(() => {
            document.removeEventListener("submit", ClickHold.flushForm, true);
          });

          it("runs before the $submit action, which gets the fields it removes, when the click submits", () => {
            renderForm(true);

            container.querySelector("button[type=submit]").click();
            clock.tick(0);

            assert.isNull(container.querySelector("input"));

            assert.deepStrictEqual(executedWithFields(), [
              "my_action",
              ["f_submitted", ["f"]],
            ]);

            clock.tick(1000);

            assert.equal(executeActionStub.callCount, 2);
          });

          it("runs before the $submit action, which gets the fields it removes, when an earlier click armed it", () => {
            renderForm(true);

            container.querySelector("button[type=button]").click();
            clock.tick(100);

            sinon.assert.notCalled(executeActionStub);

            // No click comes with this submit, so no click holds anything.
            container.querySelector("form").requestSubmit();
            clock.tick(0);

            assert.isNull(container.querySelector("input"));

            assert.deepStrictEqual(executedWithFields(), [
              "my_action",
              ["f_submitted", ["f"]],
            ]);

            clock.tick(1000);

            assert.equal(executeActionStub.callCount, 2);
          });

          it("runs before the $submit action when both an earlier click and the submitting one armed it", () => {
            renderForm(true);

            container.querySelector("button[type=button]").click();
            clock.tick(100);
            container.querySelector("button[type=submit]").click();
            clock.tick(0);

            assert.deepStrictEqual(executedWithFields(), [
              "my_action",
              ["f_submitted", ["f"]],
            ]);
          });

          it("runs before the $submit action when a listener of the click submits the form", () => {
            renderForm(true);

            // The browser does nothing after a click on a plain element, so the hold ends with the
            // click, not in a timer.
            container.addEventListener("click", () =>
              container.querySelector("form").requestSubmit(),
            );

            container.click();

            assert.deepStrictEqual(executedWithFields(), [
              "my_action",
              ["f_submitted", ["f"]],
            ]);
          });

          it("runs once with once, also when the form is submitted again", () => {
            // Keeps the panel, whose element holds the state of once.
            executeActionStub.callsFake(() => {});
            renderForm(true, {debounce: 300, once: true});

            const submitButton = container.querySelector("button[type=submit]");

            submitButton.click();
            clock.tick(1000);
            submitButton.click();
            clock.tick(1000);

            assert.deepStrictEqual(executedWithFields(), [
              "my_action",
              ["f_submitted", ["f"]],
              ["f_submitted", ["f"]],
            ]);
          });

          it("leaves each $submit action the fields it removes when a flushed dispatch submits another form", () => {
            const renderForms = (isOpen) =>
              render([
                form("f", isOpen, {debounce: 300}),
                form("g", isOpen, {debounce: 300}),
              ]);

            executeActionStub.callsFake((action) => {
              const name = Erlang_Maps["get/2"](Type.atom("name"), action);

              if (Type.atomToString(name) === "my_action") {
                renderForms(false);
              }
            });

            renderForms(true);

            Debouncer.run(container.querySelector("#f"), "other", 300, () =>
              container.querySelector("#g").requestSubmit(),
            );

            // Outside both panels, so it arms the debounce of both.
            container.querySelector("#f button[type=button]").click();
            container.querySelector("#f").requestSubmit();
            clock.tick(0);

            // The other form's $submit action isn't held, as it runs inside the flush of the first.
            assert.deepStrictEqual(executedWithFields(), [
              ["g_submitted", ["g"]],
              "my_action",
              "my_action",
              ["f_submitted", ["f"]],
            ]);
          });
        });

        it("runs a waiting dispatch whose element was removed", () => {
          renderWithButton({debounce: 300});

          clickButton();
          render([]);

          assert.deepStrictEqual(executedActions(), ["clicked"]);

          clock.tick(300);

          assert.deepStrictEqual(executedActions(), ["clicked", "my_action"]);
        });
      });

      describe("throttle", () => {
        it("dispatches at once, before the clicked element's action, then once after the window with no hold", () => {
          // <button $click="clicked"></button><div $click_outside.throttle(300)="my_action"></div>
          renderWithButton({throttle: 300});

          const holdSpy = sinon.spy(ClickHold, "hold");

          clickButton();

          assert.deepStrictEqual(executedActions(), ["my_action", "clicked"]);

          clickButton();
          clickButton();

          assert.deepStrictEqual(executedActions(), [
            "my_action",
            "clicked",
            "clicked",
            "clicked",
          ]);

          clock.tick(300);

          assert.deepStrictEqual(executedActions(), [
            "my_action",
            "clicked",
            "clicked",
            "clicked",
            "my_action",
          ]);

          clock.tick(1000);

          assert.equal(executeActionStub.callCount, 5);
          sinon.assert.calledOnce(holdSpy);
        });

        it("dispatches once for a click on a label, also after the window", () => {
          // <label><input type="checkbox" /></label>
          // <button></button>
          // <div $click_outside.throttle(300)="my_action"></div>
          render([
            element(
              "label",
              [],
              [element("input", [["type", textSpecDom("checkbox")]])],
            ),
            element("button", []),
            element("div", [
              ["$click_outside", actionSpecDom, {throttle: 300}],
            ]),
          ]);

          container.querySelector("label").click();
          clock.tick(0);

          assert.isTrue(container.querySelector("input").checked);
          sinon.assert.calledOnce(executeActionStub);

          clock.tick(1000);

          sinon.assert.calledOnce(executeActionStub);

          // Two separate clicks, unlike the label's two, do reach the trailing edge.
          clickButton();
          clickButton();

          sinon.assert.calledTwice(executeActionStub);

          clock.tick(300);

          sinon.assert.calledThrice(executeActionStub);
        });
      });

      describe("prevent_default", () => {
        it("prevents the default of an outside click, but not of an inside one", () => {
          // <button $click="clicked"></button><div $click_outside.prevent_default="my_action"></div>
          renderWithButton({prevent_default: true});

          assert.isTrue(isClickPrevented("button"));
          assert.deepStrictEqual(executedActions(), ["my_action", "clicked"]);

          assert.isFalse(isClickPrevented("button + div"));
        });

        it("prevents the default of every outside click when the dispatch is debounced", () => {
          renderWithButton({debounce: 300, prevent_default: true});

          assert.isTrue(isClickPrevented("button"));
          assert.isTrue(isClickPrevented("button"));
          assert.deepStrictEqual(executedActions(), ["clicked", "clicked"]);
        });
      });

      describe("once", () => {
        const renderBound = (modifiers) =>
          render([
            element("button", []),
            element("div", [["$click_outside", actionSpecDom, modifiers]]),
          ]);

        it("with debounce fires once, after the first burst", () => {
          renderBound({debounce: 300, once: true});

          clickButton();
          clickButton();

          sinon.assert.notCalled(executeActionStub);

          clock.tick(300);

          sinon.assert.calledOnce(executeActionStub);

          clickButton();
          clock.tick(1000);

          sinon.assert.calledOnce(executeActionStub);
        });

        it("with throttle fires once, on the first click", () => {
          renderBound({once: true, throttle: 300});

          clickButton();

          sinon.assert.calledOnce(executeActionStub);

          clickButton();
          clock.tick(1000);
          clickButton();
          clock.tick(1000);

          sinon.assert.calledOnce(executeActionStub);
        });
      });
    });
  });

  describe("reach binding", () => {
    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    const reachElement = (attrName, specDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([Type.tuple([Type.bitstring(attrName), specDom])]),
        Type.list(),
      ]);

    beforeEach(() => {
      Renderer.listenerBindings = [];
      Renderer.reachBindings = [];
    });

    it("adds no per-element listener and collects a deferred binding carrying the vnode and edge", () => {
      // <div $reach_bottom="my_action"></div>
      const vdom = Renderer.renderDom(
        reachElement("$reach_bottom", actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // A reach is delivered by a scroll listener, so nothing is added to the element's "on" map.
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(vdom.data.on, {});

      assert.equal(Renderer.reachBindings.length, 1);
      assert.equal(Renderer.reachBindings[0].vnode, vdom);
      assert.equal(Renderer.reachBindings[0].edge, "bottom");
    });

    it("dispatches the event through the bound element's handler under the edge-typed event", () => {
      Renderer.renderDom(
        reachElement("$reach_bottom", actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      const event = {target: {}};

      Renderer.reachBindings[0].handler(event);

      sinon.assert.calledOnceWithExactly(
        stub,
        event,
        "reach_bottom",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        false,
      );

      UiEvents.handle.restore();
    });

    it("resolves into a registry binding targeting the container", () => {
      const vdom = Renderer.renderDom(
        reachElement("$reach_bottom", actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Snabbdom sets `.elm` during patch; emulate the container here.
      const container = {};
      vdom.elm = container;

      const resolved = Renderer.resolveReachBindings();

      assert.equal(resolved.length, 1);
      assert.equal(resolved[0].target, container);
      assert.equal(resolved[0].key, "scroll-edge:bottom:100%");
      assert.equal(resolved[0].handler, Renderer.reachBindings[0].handler);
      assert.isFunction(resolved[0].attach);
    });

    it("threads the within modifier's distance into the scroll-edge listener", () => {
      // <div $reach_bottom.within(200px)="my_action"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$reach_bottom"),
            actionSpecDom,
            Type.map([[Type.atom("within"), Type.bitstring("200px")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const vdom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const container = {};
      vdom.elm = container;

      const stub = sinon
        .stub(EventListeners, "scrollEdge")
        .returns({key: "scroll-edge:bottom", attach: () => {}});

      try {
        Renderer.resolveReachBindings();
      } finally {
        EventListeners.scrollEdge.restore();
      }

      sinon.assert.calledOnceWithExactly(stub, container, "bottom", "200px");
    });

    it("drops a binding whose once modifier has fired, then re-arms on a re-created element", () => {
      // <div $reach_bottom.once="my_action"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$reach_bottom"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
        Type.list(),
      ]);

      const vdom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const container = {};
      vdom.elm = container;

      // Before firing, the binding resolves into the desired set.
      assert.equal(Renderer.resolveReachBindings().length, 1);

      // The reach handler keys once on the dispatched event's target, the container.
      Once.markFired(container, 0);

      // Now it is dropped, so reconcile detaches its scroll listener.
      assert.equal(Renderer.resolveReachBindings().length, 0);

      // A re-created element is a new node with no fired-state, so the binding re-arms.
      vdom.elm = {};
      assert.equal(Renderer.resolveReachBindings().length, 1);
    });
  });

  describe("resize binding", () => {
    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    const resizeElement = (specDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([Type.tuple([Type.bitstring("$resize"), specDom])]),
        Type.list(),
      ]);

    beforeEach(() => {
      Renderer.listenerBindings = [];
      Renderer.resizeBindings = [];
    });

    it("adds no per-element listener and collects a deferred binding carrying the vnode", () => {
      // <div $resize="my_action"></div>
      const vdom = Renderer.renderDom(
        resizeElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Element resize rides a ResizeObserver, so nothing is added to the element's "on" map.
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(vdom.data.on, {});

      assert.equal(Renderer.resizeBindings.length, 1);
      assert.equal(Renderer.resizeBindings[0].vnode, vdom);
    });

    it("dispatches the observer entry through the bound element's handler", () => {
      Renderer.renderDom(
        resizeElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const stub = sinon
        .stub(UiEvents, "handle")
        .callsFake(
          (_event, _eventType, _dispatchSpecVdom, _defaultTarget) => null,
        );

      const entry = {
        target: {},
        borderBoxSize: [{blockSize: 10, inlineSize: 20}],
      };

      Renderer.resizeBindings[0].handler(entry);

      sinon.assert.calledOnceWithExactly(
        stub,
        entry,
        "resize",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        false,
      );

      UiEvents.handle.restore();
    });

    it("resolves deferred bindings into observer registry bindings after patch", () => {
      const vdom = Renderer.renderDom(
        resizeElement(actionSpecDom),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      // Snabbdom sets `.elm` during patch; emulate the bound element here.
      const element = {};
      vdom.elm = element;

      const originalResizeObserver = globalThis.ResizeObserver;
      globalThis.ResizeObserver = class {
        observe() {}
        disconnect() {}
      };

      let resolved;

      try {
        resolved = Renderer.resolveResizeBindings();
      } finally {
        globalThis.ResizeObserver = originalResizeObserver;
      }

      assert.equal(resolved.length, 1);
      assert.equal(resolved[0].target, element);
      assert.equal(resolved[0].key, "resize-observer");
      assert.equal(resolved[0].handler, Renderer.resizeBindings[0].handler);
      assert.isFunction(resolved[0].attach);
    });

    it("drops a binding whose once modifier has fired", () => {
      // <div $resize.once="my_action"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$resize"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
        Type.list(),
      ]);

      const vdom = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const element = {};
      vdom.elm = element;

      // Before firing, the binding resolves into the desired set.
      assert.equal(Renderer.resolveResizeBindings().length, 1);

      // The resize handler keys once on the observed element.
      Once.markFired(element, 0);

      // Now it is dropped, so reconcile disconnects its observer.
      assert.equal(Renderer.resolveResizeBindings().length, 0);
    });

    it("a <window> $resize stays a DOM-event listener binding, not an observer one", () => {
      // <window $resize="my_action" />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("window"),
        Type.list([Type.tuple([Type.bitstring("$resize"), actionSpecDom])]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      assert.equal(Renderer.resizeBindings.length, 0);
      assert.equal(Renderer.listenerBindings.length, 1);
      assert.equal(Renderer.listenerBindings[0].key, "bubble:resize");
      assert.equal(Renderer.listenerBindings[0].target, window);
    });
  });

  describe("drop target", () => {
    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    // Example: $drop={nil}
    const disabledSpecDom = Type.list([
      Type.tuple([Type.atom("expression"), Type.tuple([Type.nil()])]),
    ]);

    const tag = (tagName, attrsDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    beforeEach(() => {
      Renderer.dragBindings = [];
      Renderer.listenerBindings = [];
    });

    afterEach(() => {
      EventListenerRegistry.detachAll();
    });

    it("collects a dragenter and a dragover listener for an element with a $drop binding", () => {
      // <div $drop="my_action"></div>
      const vdom = render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      assert.deepStrictEqual(
        Renderer.dragBindings.map(({vnode, eventName}) => [vnode, eventName]),
        [
          [vdom, "dragenter"],
          [vdom, "dragover"],
        ],
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(Object.keys(vdom.data.on), ["drop"]);
    });

    it("prevents the default of the drag over a drop target", () => {
      // <div $drop="my_action"></div>
      render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      const prevented = Renderer.dragBindings.map(({eventName, handler}) => {
        const event = new Event(eventName, {cancelable: true});

        handler(event);

        return [eventName, event.defaultPrevented];
      });

      assert.deepStrictEqual(prevented, [
        ["dragenter", true],
        ["dragover", true],
      ]);
    });

    it("collects nothing for a disabled $drop binding", () => {
      // <div $drop={nil}></div>
      render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), disabledSpecDom])]),
      );

      assert.deepStrictEqual(Renderer.dragBindings, []);
    });

    it("collects one pair for an element with two $drop bindings", () => {
      // <div $drop="my_action" $drop.once="my_action"></div>
      render(
        tag("div", [
          Type.tuple([Type.bitstring("$drop"), actionSpecDom]),
          Type.tuple([
            Type.bitstring("$drop"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
      );

      assert.deepStrictEqual(
        Renderer.dragBindings.map(({eventName}) => eventName),
        ["dragenter", "dragover"],
      );
    });

    it("collects the pair when one of two $drop bindings is enabled", () => {
      // <div $drop={nil} $drop.once="my_action"></div>
      render(
        tag("div", [
          Type.tuple([Type.bitstring("$drop"), disabledSpecDom]),
          Type.tuple([
            Type.bitstring("$drop"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
        ]),
      );

      assert.deepStrictEqual(
        Renderer.dragBindings.map(({eventName}) => eventName),
        ["dragenter", "dragover"],
      );
    });

    it("collects nothing for an element without a $drop binding", () => {
      // <div $drag_over="my_action"></div>
      render(
        tag("div", [Type.tuple([Type.bitstring("$drag_over"), actionSpecDom])]),
      );

      assert.deepStrictEqual(Renderer.dragBindings, []);
    });

    // The global is read when the test runs: some test files replace the window and the document
    // when they load.
    for (const tagName of ["document", "window"]) {
      it(`collects the pair for a <${tagName}> tag with a $drop binding`, () => {
        const listenerTarget = globalThis[tagName];

        // <document $drop="my_action" /> or <window $drop="my_action" />
        render(
          tag(tagName, [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
        );

        assert.deepStrictEqual(
          Renderer.dragBindings.map(({target, eventName}) => [
            target,
            eventName,
          ]),
          [
            [listenerTarget, "dragenter"],
            [listenerTarget, "dragover"],
          ],
        );
      });
    }

    it("keeps the <window> tag's listener slot keys when its $drop binding is disabled", () => {
      // <window $drop={nil} $key_down="my_action" />
      render(
        tag("window", [
          Type.tuple([Type.bitstring("$drop"), disabledSpecDom]),
          Type.tuple([Type.bitstring("$key_down"), actionSpecDom]),
        ]),
      );

      assert.deepStrictEqual(
        Renderer.listenerBindings.map(({slotKey}) => slotKey),
        [0, 1],
      );
    });

    it("keeps the <window> tag's listener slot keys when its $drop binding is enabled", () => {
      // <window $drop="my_action" $key_down="my_action" />
      render(
        tag("window", [
          Type.tuple([Type.bitstring("$drop"), actionSpecDom]),
          Type.tuple([Type.bitstring("$key_down"), actionSpecDom]),
        ]),
      );

      assert.deepStrictEqual(
        Renderer.listenerBindings.map(({slotKey}) => slotKey),
        [0, 1],
      );
    });

    it("resolves into capture-phase registry bindings on the element", () => {
      // <div $drop="my_action"></div>
      const vdom = render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      // Snabbdom sets `.elm` during patch; emulate the element here.
      const element = {};
      vdom.elm = element;

      const resolved = Renderer.resolveDragBindings();

      assert.deepStrictEqual(
        resolved.map(({target, key, handler}) => [target, key, handler]),
        [
          [element, "capture:dragenter", Renderer.dragBindings[0].handler],
          [element, "capture:dragover", Renderer.dragBindings[1].handler],
        ],
      );
    });

    it("resolves into capture-phase registry bindings on the window", () => {
      // <window $drop="my_action" />
      render(
        tag("window", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      const resolved = Renderer.resolveDragBindings();

      assert.deepStrictEqual(
        resolved.map(({target, key}) => [target, key]),
        [
          [window, "capture:dragenter"],
          [window, "capture:dragover"],
        ],
      );
    });

    describe("a <window> tag's spent once $drop binding", () => {
      // <window $drop.once="my_action" />
      const onceDropNode = tag("window", [
        Type.tuple([
          Type.bitstring("$drop"),
          actionSpecDom,
          Type.map([[Type.atom("once"), Type.boolean(true)]]),
        ]),
      ]);

      afterEach(() => {
        Once.reset();
      });

      it("keeps the window a drop target before it fires", () => {
        render(onceDropNode);

        assert.deepStrictEqual(
          Renderer.resolveDragBindings().map(({key}) => key),
          ["capture:dragenter", "capture:dragover"],
        );
      });

      it("stops the window being a drop target once it fires", () => {
        render(onceDropNode);

        Once.markFired(window, 0);

        assert.deepStrictEqual(Renderer.resolveDragBindings(), []);
      });

      it("keeps the window a drop target while another $drop binding is live", () => {
        // <window $drop.once="my_action" $drop="my_action" />
        render(
          tag("window", [
            ...Type.listToArray(Type.tupleGet(onceDropNode, 2)),
            Type.tuple([Type.bitstring("$drop"), actionSpecDom]),
          ]),
        );

        Once.markFired(window, 0);

        assert.deepStrictEqual(
          Renderer.resolveDragBindings().map(({key}) => key),
          ["capture:dragenter", "capture:dragover"],
        );
      });
    });

    it("makes a drag over the element cancelled once reconciled", () => {
      // <div $drop="my_action"></div>
      const vdom = render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      const element = document.createElement("div");
      vdom.elm = element;

      EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

      for (const eventName of ["dragenter", "dragover"]) {
        const event = new Event(eventName, {bubbles: true, cancelable: true});

        assert.isFalse(element.dispatchEvent(event));
      }
    });

    it("leaves a drag over the element alone once its $drop binding is disabled", () => {
      const element = document.createElement("div");

      // <div $drop="my_action"></div>
      const enabledVdom = render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), actionSpecDom])]),
      );

      enabledVdom.elm = element;

      EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

      Renderer.dragBindings = [];

      // <div $drop={nil}></div>
      const disabledVdom = render(
        tag("div", [Type.tuple([Type.bitstring("$drop"), disabledSpecDom])]),
      );

      disabledVdom.elm = element;

      EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

      const notCancelled = ["dragenter", "dragover"].map((eventName) =>
        element.dispatchEvent(
          new Event(eventName, {bubbles: true, cancelable: true}),
        ),
      );

      assert.deepStrictEqual(notCancelled, [true, true]);
    });
  });

  describe("$data_transfer", () => {
    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    // Example: $drop={nil}
    const disabledSpecDom = Type.list([
      Type.tuple([Type.atom("expression"), Type.tuple([Type.nil()])]),
    ]);

    const dropAttr = Type.tuple([Type.bitstring("$drop"), actionSpecDom]);

    const dataTransferAttr = (value) =>
      Type.tuple([
        Type.bitstring("$data_transfer"),
        Type.list([Type.tuple([Type.atom("expression"), Type.tuple([value])])]),
      ]);

    const dropEffect = (effect) =>
      Type.keywordList([[Type.atom("drop_effect"), Type.atom(effect)]]);

    const tag = (tagName, attrsDom, childrenDom = []) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    // Runs the tag's drop-target listener for the given event on a new drag event, and returns the
    // event.
    const runDropTargetListener = (eventName) => {
      const binding = Renderer.dragBindings.find(
        (dragBinding) => dragBinding.eventName === eventName,
      );

      const event = dragEvent(eventName);

      binding.handler(event);

      return event;
    };

    // A drag event carrying a DataTransfer that only tracks its drop effect.
    const dragEvent = (eventName) => {
      const event = new Event(eventName, {bubbles: true, cancelable: true});

      Object.defineProperty(event, "dataTransfer", {
        value: {dropEffect: "none"},
      });

      return event;
    };

    beforeEach(() => {
      Renderer.dragBindings = [];
      Renderer.listenerBindings = [];
    });

    afterEach(() => {
      EventListenerRegistry.detachAll();
    });

    it("binds nothing", () => {
      // <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
      const vdom = render(
        tag("div", [dropAttr, dataTransferAttr(dropEffect("move"))]),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(Object.keys(vdom.data.on), ["drop"]);
    });

    it("renders no attribute", () => {
      // <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
      const vdom = render(
        tag("div", [dropAttr, dataTransferAttr(dropEffect("move"))]),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(vdom.data.attrs, {});
    });

    for (const eventName of ["dragenter", "dragover"]) {
      it(`sets the drop effect on ${eventName}`, () => {
        // <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
        render(tag("div", [dropAttr, dataTransferAttr(dropEffect("move"))]));

        const event = runDropTargetListener(eventName);

        assert.isTrue(event.defaultPrevented);
        assert.equal(event.dataTransfer.dropEffect, "move");
      });
    }

    it("takes a map", () => {
      // <div $drop="my_action" $data_transfer={%{drop_effect: :copy}}></div>
      render(
        tag("div", [
          dropAttr,
          dataTransferAttr(
            Type.map([[Type.atom("drop_effect"), Type.atom("copy")]]),
          ),
        ]),
      );

      const event = runDropTargetListener("dragover");

      assert.equal(event.dataTransfer.dropEffect, "copy");
    });

    it("takes a drop effect on a tag whose $drop binding has modifiers", () => {
      // <div $drop.once="my_action" $data_transfer={drop_effect: :move}></div>
      render(
        tag("div", [
          Type.tuple([
            Type.bitstring("$drop"),
            actionSpecDom,
            Type.map([[Type.atom("once"), Type.boolean(true)]]),
          ]),
          dataTransferAttr(dropEffect("move")),
        ]),
      );

      const event = runDropTargetListener("dragover");

      assert.equal(event.dataTransfer.dropEffect, "move");
    });

    it("leaves the drop effect alone when it declares no drop effect", () => {
      // <div $drop="my_action" $data_transfer={[]}></div>
      render(tag("div", [dropAttr, dataTransferAttr(Type.keywordList([]))]));

      const event = runDropTargetListener("dragover");

      assert.isTrue(event.defaultPrevented);
      assert.equal(event.dataTransfer.dropEffect, "none");
    });

    it("doesn't throw on a drag event with no DataTransfer", () => {
      // <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
      render(tag("div", [dropAttr, dataTransferAttr(dropEffect("move"))]));

      const binding = Renderer.dragBindings.find(
        (dragBinding) => dragBinding.eventName === "dragover",
      );

      const event = new Event("dragover", {cancelable: true});

      assert.doesNotThrow(() => binding.handler(event));
      assert.isTrue(event.defaultPrevented);
    });

    it("ignores the drop effect of a disabled $drop binding", () => {
      // <div $drop={nil} $data_transfer={drop_effect: :move}></div>
      render(
        tag("div", [
          Type.tuple([Type.bitstring("$drop"), disabledSpecDom]),
          dataTransferAttr(dropEffect("move")),
        ]),
      );

      assert.deepStrictEqual(Renderer.dragBindings, []);
    });

    for (const tagName of ["document", "window"]) {
      it(`sets the drop effect on the ${tagName}`, () => {
        // <document $drop="my_action" $data_transfer={drop_effect: :link} /> or the same <window>
        render(tag(tagName, [dropAttr, dataTransferAttr(dropEffect("link"))]));

        const event = runDropTargetListener("dragover");

        assert.equal(event.dataTransfer.dropEffect, "link");
      });
    }

    describe("nested drop targets", () => {
      let inner, outer;

      // Renders the outer and inner drop targets with the given $data_transfer values (null for
      // none), attaches them to live elements and reconciles their listeners.
      const renderNested = (outerValue, innerValue) => {
        const attrs = (value) =>
          value === null ? [dropAttr] : [dropAttr, dataTransferAttr(value)];

        const outerVdom = render(
          tag("div", attrs(outerValue), [tag("div", attrs(innerValue))]),
        );

        outer = document.createElement("div");
        inner = document.createElement("div");
        outer.appendChild(inner);
        document.body.appendChild(outer);

        outerVdom.elm = outer;
        outerVdom.children[0].elm = inner;

        EventListenerRegistry.reconcile(Renderer.resolveDragBindings());
      };

      afterEach(() => {
        outer.remove();
      });

      it("takes the inner drop target's drop effect", () => {
        // <div $drop="my_action" $data_transfer={drop_effect: :copy}>
        //   <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
        // </div>
        renderNested(dropEffect("copy"), dropEffect("move"));

        const event = dragEvent("dragover");
        inner.dispatchEvent(event);

        assert.equal(event.dataTransfer.dropEffect, "move");
      });

      it("lets the inner drop target refuse the drop the outer one accepts", () => {
        // <div $drop="my_action" $data_transfer={drop_effect: :copy}>
        //   <div $drop="my_action" $data_transfer={drop_effect: :none}></div>
        // </div>
        renderNested(dropEffect("copy"), dropEffect("none"));

        const event = dragEvent("dragover");
        inner.dispatchEvent(event);

        assert.equal(event.dataTransfer.dropEffect, "none");
      });

      it("takes the outer drop target's drop effect when the inner one declares no drop effect", () => {
        // <div $drop="my_action" $data_transfer={drop_effect: :copy}>
        //   <div $drop="my_action"></div>
        // </div>
        renderNested(dropEffect("copy"), null);

        const event = dragEvent("dragover");
        inner.dispatchEvent(event);

        assert.equal(event.dataTransfer.dropEffect, "copy");
      });

      it("takes the element's drop effect over the window's", () => {
        // <window $drop="my_action" $data_transfer={drop_effect: :link} />
        // <div $drop="my_action">
        //   <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
        // </div>
        renderNested(null, dropEffect("move"));

        render(tag("window", [dropAttr, dataTransferAttr(dropEffect("link"))]));

        EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

        const event = dragEvent("dragover");
        inner.dispatchEvent(event);

        assert.equal(event.dataTransfer.dropEffect, "move");
      });

      it("sets the drop effect before the element's own bindings run", () => {
        // <div $drop="my_action">
        //   <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
        // </div>
        renderNested(null, dropEffect("move"));

        // Stands for the inner element's $drag_over binding, which Snabbdom attaches in the bubble
        // phase.
        let seenDropEffect = null;

        inner.addEventListener("dragover", (event) => {
          seenDropEffect = event.dataTransfer.dropEffect;
        });

        inner.dispatchEvent(dragEvent("dragover"));

        assert.equal(seenDropEffect, "move");
      });
    });

    describe("invalid values", () => {
      it("raises for a value that is neither a keyword list nor a map", () => {
        assertBoxedError(
          () =>
            render(tag("div", [dropAttr, dataTransferAttr(Type.atom("move"))])),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes a keyword list or a map, got :move",
        );
      });

      it("raises for a list that isn't a keyword list", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(Type.list([Type.atom("move")])),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes a keyword list or a map, got [:move]",
        );
      });

      it("raises for an improper list", () => {
        const improperList = Type.improperList([
          Type.tuple([Type.atom("drop_effect"), Type.atom("move")]),
          Type.atom("a"),
        ]);

        assertBoxedError(
          () => render(tag("div", [dropAttr, dataTransferAttr(improperList)])),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes a keyword list or a map, got [{:drop_effect, :move} | :a]",
        );
      });

      it("raises for a struct", () => {
        const struct = Type.struct("MyStruct", [
          [Type.atom("drop_effect"), Type.atom("move")],
        ]);

        assertBoxedError(
          () => render(tag("div", [dropAttr, dataTransferAttr(struct)])),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes a keyword list or a map, got %{__struct__: MyStruct, drop_effect: :move}",
        );
      });

      it("raises for an unknown key", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.keywordList([[Type.atom("effect"), Type.atom("move")]]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
        );
      });

      it("raises for a map key that isn't an atom", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.map([
                    [Type.bitstring("drop_effect"), Type.atom("move")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          'the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got "drop_effect"',
        );
      });

      it("raises for a key given twice", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.keywordList([
                    [Type.atom("drop_effect"), Type.atom("move")],
                    [Type.atom("drop_effect"), Type.atom("copy")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes each key once, but got the :drop_effect key twice",
        );
      });

      it("raises for a key given twice before judging the entries", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.keywordList([
                    [Type.atom("drop_effect"), Type.atom("all")],
                    [Type.atom("drop_effect"), Type.atom("move")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes each key once, but got the :drop_effect key twice",
        );
      });

      it("judges a keyword list's entries in the order written", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.keywordList([
                    [Type.atom("effect"), Type.atom("move")],
                    [Type.atom("drop_effect"), Type.atom("all")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer attribute takes the :data, :drop_effect, :effects_allowed and :image keys, got :effect",
        );
      });

      it("judges a map's entries in the order of their keys", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.map([
                    [Type.atom("effect"), Type.atom("move")],
                    [Type.atom("drop_effect"), Type.atom("all")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
        );
      });

      it("raises for a drop effect outside the drop effects", () => {
        assertBoxedError(
          () =>
            render(tag("div", [dropAttr, dataTransferAttr(dropEffect("all"))])),
          "Hologram.MisuseError",
          "the $data_transfer drop_effect takes :none, :copy, :move or :link, got :all",
        );
      });

      it("raises for a drop effect that isn't an atom", () => {
        assertBoxedError(
          () =>
            render(
              tag("div", [
                dropAttr,
                dataTransferAttr(
                  Type.keywordList([
                    [Type.atom("drop_effect"), Type.bitstring("move")],
                  ]),
                ),
              ]),
            ),
          "Hologram.MisuseError",
          'the $data_transfer drop_effect takes :none, :copy, :move or :link, got "move"',
        );
      });

      it("raises for a drop effect on a tag with no $drop binding", () => {
        assertBoxedError(
          () => render(tag("div", [dataTransferAttr(dropEffect("move"))])),
          "Hologram.MisuseError",
          "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
        );
      });

      it("raises for a drop effect on a <window> tag with no $drop binding", () => {
        assertBoxedError(
          () => render(tag("window", [dataTransferAttr(dropEffect("move"))])),
          "Hologram.MisuseError",
          "the $data_transfer drop_effect goes on a tag with a $drop binding, which makes it a drop target",
        );
      });
    });
  });

  describe("drag source", () => {
    const dataTransferAttr = (value) =>
      Type.tuple([
        Type.bitstring("$data_transfer"),
        Type.list([Type.tuple([Type.atom("expression"), Type.tuple([value])])]),
      ]);

    const dataEntry = (pairs) => [
      Type.atom("data"),
      Type.map(
        pairs.map(([type, value]) => [
          Type.bitstring(type),
          value === null ? Type.nil() : Type.bitstring(value),
        ]),
      ),
    ];

    const effectsEntry = (effects) => [
      Type.atom("effects_allowed"),
      Array.isArray(effects)
        ? Type.list(effects.map((effect) => Type.atom(effect)))
        : Type.atom(effects),
    ];

    const tag = (tagName, attrsDom, childrenDom = []) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    // A DataTransfer that keeps its data by type, the way a dragstart's does.
    const buildStore = () => {
      const data = new Map();

      return {
        clearData: sinon.spy((type) => data.delete(type)),
        data,
        effectAllowed: "uninitialized",
        setData: sinon.spy((type, value) => data.set(type, value)),
        setDragImage: sinon.spy(),
        get types() {
          return [...data.keys()];
        },
      };
    };

    const dispatchDragStart = (element, store) => {
      const event = new Event("dragstart", {bubbles: true, cancelable: true});
      Object.defineProperty(event, "dataTransfer", {value: store});
      element.dispatchEvent(event);
    };

    let outer;

    // Renders an outer element with the given $data_transfer entries (null for none) around an inner
    // one with its own (null for none) and a child declaring nothing, attaches them to live
    // elements and reconciles their listeners. Returns the live inner element and child.
    const renderNested = (outerEntries, innerEntries) => {
      const attrs = (entries) =>
        entries === null ? [] : [dataTransferAttr(Type.keywordList(entries))];

      const outerVdom = render(
        tag("div", attrs(outerEntries), [
          tag("div", attrs(innerEntries), [tag("span", [])]),
        ]),
      );

      outer = document.createElement("div");
      const inner = document.createElement("div");
      const child = document.createElement("span");

      inner.appendChild(child);
      outer.appendChild(inner);
      document.body.appendChild(outer);

      outerVdom.elm = outer;
      outerVdom.children[0].elm = inner;
      outerVdom.children[0].children[0].elm = child;

      EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

      return {child, inner};
    };

    beforeEach(() => {
      Renderer.dragBindings = [];
      Renderer.listenerBindings = [];
      outer = null;
    });

    afterEach(() => {
      EventListenerRegistry.detachAll();
      outer?.remove();
    });

    it("collects a capture-phase dragstart listener for an element with data", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}}></div>
      const vdom = render(
        tag("div", [
          dataTransferAttr(
            Type.keywordList([dataEntry([["text/plain", "Buy milk"]])]),
          ),
        ]),
      );

      vdom.elm = document.createElement("div");

      assert.deepStrictEqual(
        Renderer.resolveDragBindings().map(({target, key}) => [target, key]),
        [[vdom.elm, "capture:dragstart"]],
      );
    });

    it("collects a capture-phase dragstart listener for an element with allowed effects", () => {
      // <div $data_transfer={effects_allowed: :move}></div>
      const vdom = render(
        tag("div", [
          dataTransferAttr(Type.keywordList([effectsEntry("move")])),
        ]),
      );

      vdom.elm = document.createElement("div");

      assert.deepStrictEqual(
        Renderer.resolveDragBindings().map(({key}) => key),
        ["capture:dragstart"],
      );
    });

    it("collects a capture-phase dragstart listener for an element with a drag image", () => {
      // <div $data_transfer={image: %{ref: :task_preview}}></div>
      const vdom = render(
        tag("div", [
          dataTransferAttr(
            Type.keywordList([
              [
                Type.atom("image"),
                Type.map([[Type.atom("ref"), Type.atom("task_preview")]]),
              ],
            ]),
          ),
        ]),
      );

      vdom.elm = document.createElement("div");

      assert.deepStrictEqual(
        Renderer.resolveDragBindings().map(({key}) => key),
        ["capture:dragstart"],
      );
    });

    it("collects nothing for an element that declares only a drop effect", () => {
      // <div $drop="my_action" $data_transfer={drop_effect: :move}></div>
      render(
        tag("div", [
          Type.tuple([
            Type.bitstring("$drop"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
            ]),
          ]),
          dataTransferAttr(
            Type.keywordList([[Type.atom("drop_effect"), Type.atom("move")]]),
          ),
        ]),
      );

      assert.deepStrictEqual(
        Renderer.dragBindings.map(({eventName}) => eventName),
        ["dragenter", "dragover"],
      );
    });

    it("puts each type's data on the drag and removes a nil type", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk", "text/uri-list" => nil}}></div>
      const {inner} = renderNested(null, [
        dataEntry([
          ["text/plain", "Buy milk"],
          ["text/uri-list", null],
        ]),
      ]);

      const store = buildStore();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      store.data.set("text/uri-list", "https://example.com");

      dispatchDragStart(inner, store);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual([...store.data], [["text/plain", "Buy milk"]]);

      sinon.assert.calledOnceWithExactly(store.clearData, "text/uri-list");
    });

    it("leaves the allowed effects alone when it declares none", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}}></div>
      const {inner} = renderNested(null, [
        dataEntry([["text/plain", "Buy milk"]]),
      ]);

      const store = buildStore();

      dispatchDragStart(inner, store);

      assert.equal(store.effectAllowed, "uninitialized");
    });

    it("leaves the data alone when it declares none", () => {
      // <div $data_transfer={effects_allowed: :move}></div>
      const {inner} = renderNested(null, [effectsEntry("move")]);

      const store = buildStore();

      dispatchDragStart(inner, store);

      sinon.assert.notCalled(store.setData);
      sinon.assert.notCalled(store.clearData);
    });

    for (const [effects, effectAllowed] of [
      [[], "none"],
      ["copy", "copy"],
      ["link", "link"],
      ["move", "move"],
      [["copy", "link"], "copyLink"],
      [["copy", "move"], "copyMove"],
      [["link", "move"], "linkMove"],
      [["copy", "link", "move"], "all"],
      [["move", "copy", "move"], "copyMove"],
    ]) {
      it(`allows ${effectAllowed} for ${JSON.stringify(effects)}`, () => {
        // <div $data_transfer={effects_allowed: ...}></div>
        const {inner} = renderNested(null, [effectsEntry(effects)]);

        const store = buildStore();

        dispatchDragStart(inner, store);

        assert.equal(store.effectAllowed, effectAllowed);
      });
    }

    it("applies to a drag that starts on a child declaring nothing", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}}><span></span></div>
      const {child} = renderNested(null, [
        dataEntry([["text/plain", "Buy milk"]]),
      ]);

      const store = buildStore();

      dispatchDragStart(child, store);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual([...store.data], [["text/plain", "Buy milk"]]);
    });

    it("applies only the nearest source of nested ones", () => {
      // <div $data_transfer={data: %{"application/x-task" => "42"}, effects_allowed: :move}>
      //   <div $data_transfer={data: %{"application/x-tag" => "urgent"}}></div>
      // </div>
      const {inner} = renderNested(
        [dataEntry([["application/x-task", "42"]]), effectsEntry("move")],
        [dataEntry([["application/x-tag", "urgent"]])],
      );

      const store = buildStore();

      dispatchDragStart(inner, store);

      assert.deepStrictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        [...store.data],
        [["application/x-tag", "urgent"]],
      );

      assert.equal(store.effectAllowed, "uninitialized");

      sinon.assert.calledOnceWithExactly(
        store.setData,
        "application/x-tag",
        "urgent",
      );
    });

    it("applies the outer source to a drag that starts outside the inner one", () => {
      // <div $data_transfer={data: %{"application/x-task" => "42"}}>
      //   <div $data_transfer={data: %{"application/x-tag" => "urgent"}}></div>
      // </div>
      renderNested(
        [dataEntry([["application/x-task", "42"]])],
        [dataEntry([["application/x-tag", "urgent"]])],
      );

      const store = buildStore();

      dispatchDragStart(outer, store);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual([...store.data], [["application/x-task", "42"]]);
    });

    it("applies the source before the bindings on the drag's path run", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}}>
      //   <div $drag_start="my_action"></div>
      // </div>
      const {inner} = renderNested(
        [dataEntry([["text/plain", "Buy milk"]])],
        null,
      );

      // Stands for the inner element's $drag_start binding, which Snabbdom attaches in the bubble
      // phase, and which puts the placeholder on a drag that carries no data.
      let seenTypes = null;

      inner.addEventListener("dragstart", (event) => {
        DragEvent.prepareEvent(event);
        seenTypes = event.dataTransfer.types;
      });

      dispatchDragStart(inner, buildStore());

      assert.deepStrictEqual(seenTypes, ["text/plain"]);
    });

    it("applies the source before its own bindings run", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}} $drag_start="my_action"></div>
      const {inner} = renderNested(null, [
        dataEntry([["text/plain", "Buy milk"]]),
      ]);

      // Stands for the source's own $drag_start binding, which Snabbdom attaches in the bubble
      // phase.
      let seenTypes = null;

      inner.addEventListener("dragstart", (event) => {
        DragEvent.prepareEvent(event);
        seenTypes = event.dataTransfer.types;
      });

      dispatchDragStart(inner, buildStore());

      assert.deepStrictEqual(seenTypes, ["text/plain"]);
    });

    it("forgets a source the last render no longer declares", () => {
      // <div $data_transfer={data: %{"application/x-task" => "42"}}>
      //   <div $data_transfer={data: %{"application/x-tag" => "urgent"}}></div>
      // </div>
      const {child, inner} = renderNested(
        [dataEntry([["application/x-task", "42"]])],
        [dataEntry([["application/x-tag", "urgent"]])],
      );

      Renderer.dragBindings = [];

      // <div $data_transfer={data: %{"application/x-task" => "42"}}><div></div></div>
      const outerVdom = render(
        tag(
          "div",
          [
            dataTransferAttr(
              Type.keywordList([dataEntry([["application/x-task", "42"]])]),
            ),
          ],
          [tag("div", [], [tag("span", [])])],
        ),
      );

      outerVdom.elm = outer;
      outerVdom.children[0].elm = inner;
      outerVdom.children[0].children[0].elm = child;

      EventListenerRegistry.reconcile(Renderer.resolveDragBindings());

      const store = buildStore();

      dispatchDragStart(inner, store);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual([...store.data], [["application/x-task", "42"]]);
    });

    it("puts the data on the drag in the order of its types", () => {
      // <div $data_transfer={data: %{"text/uri-list" => "https://example.com", "text/plain" => "Example"}}></div>
      const {inner} = renderNested(null, [
        dataEntry([
          ["text/uri-list", "https://example.com"],
          ["text/plain", "Example"],
        ]),
      ]);

      const store = buildStore();

      dispatchDragStart(inner, store);

      assert.deepStrictEqual(store.types, ["text/plain", "text/uri-list"]);
    });

    it("applies what the last render declared", () => {
      const element = document.createElement("div");

      for (const value of ["Buy milk", "Buy bread"]) {
        Renderer.dragBindings = [];

        // <div $data_transfer={data: %{"text/plain" => value}}></div>
        const vdom = render(
          tag("div", [
            dataTransferAttr(
              Type.keywordList([dataEntry([["text/plain", value]])]),
            ),
          ]),
        );

        vdom.elm = element;

        EventListenerRegistry.reconcile(Renderer.resolveDragBindings());
      }

      const store = buildStore();

      dispatchDragStart(element, store);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual([...store.data], [["text/plain", "Buy bread"]]);
    });

    it("doesn't throw on a dragstart with no DataTransfer", () => {
      // <div $data_transfer={data: %{"text/plain" => "Buy milk"}}></div>
      const {inner} = renderNested(null, [
        dataEntry([["text/plain", "Buy milk"]]),
      ]);

      assert.doesNotThrow(() => dispatchDragStart(inner, null));
    });

    describe("invalid values", () => {
      const raises = (entries, message, tagName = "div") =>
        assertBoxedError(
          () =>
            render(tag(tagName, [dataTransferAttr(Type.keywordList(entries))])),
          "Hologram.MisuseError",
          message,
        );

      it("raises for data that isn't a map", () => {
        raises(
          [[Type.atom("data"), Type.bitstring("Buy milk")]],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got "Buy milk"',
        );
      });

      it("raises for data whose type isn't a string", () => {
        raises(
          [
            [
              Type.atom("data"),
              Type.map([[Type.atom("text"), Type.bitstring("Buy milk")]]),
            ],
          ],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{text: "Buy milk"}',
        );
      });

      it("raises for data whose value isn't a string or nil", () => {
        raises(
          [
            [
              Type.atom("data"),
              Type.map([
                [Type.bitstring("application/x-task"), Type.integer(42)],
              ]),
            ],
          ],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{"application/x-task" => 42}',
        );
      });

      it("raises for data that is a struct", () => {
        const struct = Type.struct("MyStruct", [
          [Type.bitstring("text/plain"), Type.bitstring("Buy milk")],
        ]);

        raises(
          [[Type.atom("data"), struct]],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{:__struct__ => MyStruct, "text/plain" => "Buy milk"}',
        );
      });

      it("raises for data whose type isn't valid UTF-8", () => {
        raises(
          [
            [
              Type.atom("data"),
              Type.map([
                [Bitstring.fromBytes([255]), Type.bitstring("Buy milk")],
              ]),
            ],
          ],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{<<255>> => "Buy milk"}',
        );
      });

      it("raises for data whose value isn't valid UTF-8", () => {
        raises(
          [
            [
              Type.atom("data"),
              Type.map([
                [Type.bitstring("text/plain"), Bitstring.fromBytes([255])],
              ]),
            ],
          ],
          'the $data_transfer data takes a map of drag data types to strings or nil, like %{"text/plain" => "Buy milk"}, got %{"text/plain" => <<255>>}',
        );
      });

      it("raises for an allowed effect outside the effects", () => {
        raises(
          [effectsEntry("all")],
          "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got :all",
        );
      });

      it("raises for a list of allowed effects holding one outside the effects", () => {
        raises(
          [effectsEntry(["move", "none"])],
          "the $data_transfer effects_allowed takes :copy, :move or :link, or a list of them, got [:move, :none]",
        );
      });

      for (const tagName of ["document", "window"]) {
        it(`raises for data on a <${tagName}> tag before judging it`, () => {
          raises(
            [[Type.atom("data"), Type.bitstring("Buy milk")]],
            `the $data_transfer data goes on the element a drag starts from, so a <${tagName}> tag can't take it`,
            tagName,
          );
        });

        it(`raises for allowed effects on a <${tagName}> tag before judging them`, () => {
          raises(
            [effectsEntry("all")],
            `the $data_transfer effects_allowed goes on the element a drag starts from, so a <${tagName}> tag can't take it`,
            tagName,
          );
        });
      }
    });

    describe("drag image", () => {
      const imageEntry = (pairs) => [Type.atom("image"), Type.map(pairs)];

      const preview = Type.tuple([Type.atom("task_preview"), Type.integer(42)]);

      let consoleErrorStub, previewElement;

      // Drags the inner element of renderNested with the given entries on it, and returns the
      // drag's DataTransfer.
      const drag = (outerEntries, innerEntries) => {
        const {inner} = renderNested(outerEntries, innerEntries);
        const store = buildStore();

        dispatchDragStart(inner, store);

        return store;
      };

      beforeEach(() => {
        previewElement = document.createElement("img");

        ElementRefRegistry.replace(
          new Map([[Type.encodeMapKey(preview), previewElement]]),
          Type.alias("MyPage"),
        );

        consoleErrorStub = sinon.stub(console, "error");
      });

      afterEach(() => {
        consoleErrorStub.restore();
        ElementRefRegistry.clear();
        ElementRefRegistry.pageRefNames = new Map();
      });

      it("puts the element rendered under the ref on the drag at its offsets", () => {
        // <div $data_transfer={image: %{ref: {:task_preview, 42}, x: 16, y: 8}}></div>
        const store = drag(null, [
          imageEntry([
            [Type.atom("ref"), preview],
            [Type.atom("x"), Type.integer(16)],
            [Type.atom("y"), Type.integer(8)],
          ]),
        ]);

        sinon.assert.calledOnceWithExactly(
          store.setDragImage,
          previewElement,
          16,
          8,
        );
      });

      it("puts the image at no offset by default", () => {
        // <div $data_transfer={image: %{ref: {:task_preview, 42}}}></div>
        const store = drag(null, [imageEntry([[Type.atom("ref"), preview]])]);

        sinon.assert.calledOnceWithExactly(
          store.setDragImage,
          previewElement,
          0,
          0,
        );
      });

      it("leaves the browser's image for a nil ref", () => {
        // <div $data_transfer={image: %{ref: nil}}></div>
        const store = drag(null, [
          imageEntry([[Type.atom("ref"), Type.nil()]]),
        ]);

        sinon.assert.notCalled(store.setDragImage);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("logs and leaves the browser's image for a ref nothing is rendered under", () => {
        // <div $data_transfer={image: %{ref: :missing}}></div>
        const store = drag(null, [
          imageEntry([[Type.atom("ref"), Type.atom("missing")]]),
        ]);

        sinon.assert.notCalled(store.setDragImage);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Hologram: no element is rendered under the drag image's ref :missing, so the browser's default drag image is used",
        );
      });

      it("says a template declares the ref nothing renders, without advice for actions", () => {
        ElementRefRegistry.putPageRefNames("Elixir.MyPage", [["missing", 0]]);

        // <div $data_transfer={image: %{ref: :missing}}></div>
        drag(null, [imageEntry([[Type.atom("ref"), Type.atom("missing")]])]);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Hologram: no element is rendered under the drag image's ref :missing - a template declares the ref, but nothing renders it right now, so the browser's default drag image is used",
        );
      });

      for (const builtIn of ["document", "window"]) {
        it(`logs and leaves the browser's image for the :${builtIn} ref`, () => {
          // <div $data_transfer={image: %{ref: :document}}></div> or the same with :window
          const store = drag(null, [
            imageEntry([[Type.atom("ref"), Type.atom(builtIn)]]),
          ]);

          sinon.assert.notCalled(store.setDragImage);

          sinon.assert.calledOnceWithExactly(
            consoleErrorStub,
            `Hologram: the drag image needs an element, but :${builtIn} names the ${builtIn}, so the browser's default drag image is used`,
          );
        });
      }

      it("leaves the browser's image for an inner source declaring none", () => {
        // <div $data_transfer={image: %{ref: {:task_preview, 42}}}>
        //   <div $data_transfer={data: %{"application/x-tag" => "urgent"}}></div>
        // </div>
        const store = drag(
          [imageEntry([[Type.atom("ref"), preview]])],
          [dataEntry([["application/x-tag", "urgent"]])],
        );

        sinon.assert.notCalled(store.setDragImage);
      });

      describe("invalid values", () => {
        const raises = (image, message) =>
          assertBoxedError(
            () =>
              render(
                tag("div", [
                  dataTransferAttr(
                    Type.keywordList([[Type.atom("image"), image]]),
                  ),
                ]),
              ),
            "Hologram.MisuseError",
            message,
          );

        it("raises for an image that isn't a map", () => {
          raises(
            Type.atom("task_preview"),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got :task_preview",
          );
        });

        it("raises for an image with no ref", () => {
          raises(
            Type.map([[Type.atom("x"), Type.integer(16)]]),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{x: 16}",
          );
        });

        it("raises for an image with a key it doesn't take", () => {
          raises(
            Type.map([
              [Type.atom("width"), Type.integer(16)],
              [Type.atom("ref"), Type.atom("task_preview")],
            ]),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: :task_preview, width: 16}",
          );
        });

        it("raises for an offset that isn't an integer", () => {
          raises(
            Type.map([
              [Type.atom("x"), Type.float(16.5)],
              [Type.atom("ref"), Type.atom("task_preview")],
            ]),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: :task_preview, x: 16.5}",
          );
        });

        it("raises for a ref that isn't an identifier", () => {
          raises(
            Type.map([[Type.atom("ref"), Type.bitstring("task_preview")]]),
            'the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: "task_preview"}',
          );
        });

        it("raises for a native value as the ref", () => {
          raises(
            Type.map([
              [
                Type.atom("ref"),
                Type.nativeValueStruct("object", Type.integer(1)),
              ],
            ]),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{ref: %{__struct__: Hologram.JS.NativeValue, type: :object, value: 1}}",
          );
        });

        it("raises for an image that is a struct", () => {
          raises(
            Type.struct("MyStruct", [
              [Type.atom("ref"), Type.atom("task_preview")],
            ]),
            "the $data_transfer image takes a map with a ref and optional integer x and y offsets, like %{ref: :task_preview, x: 16, y: 16}, got %{__struct__: MyStruct, ref: :task_preview}",
          );
        });

        for (const tagName of ["document", "window"]) {
          it(`raises for a drag image on a <${tagName}> tag`, () => {
            assertBoxedError(
              () =>
                render(
                  tag(tagName, [
                    dataTransferAttr(
                      Type.keywordList([
                        imageEntry([[Type.atom("ref"), preview]]),
                      ]),
                    ),
                  ]),
                ),
              "Hologram.MisuseError",
              `the $data_transfer image goes on the element a drag starts from, so a <${tagName}> tag can't take it`,
            );
          });
        }
      });
    });
  });

  describe("focus", () => {
    const boolAttr = (name) =>
      Type.tuple([Type.bitstring(name), Type.keywordList()]);

    const exprAttr = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("expression"), Type.tuple([value])]]),
      ]);

    const textAttr = (name, text) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(text)]]),
      ]);

    const spreadAttr = (entries) =>
      Type.tuple([
        Type.atom("spread"),
        Type.tuple([Type.keywordList(entries)]),
      ]);

    const render = (attrs, tagName = "input") =>
      Renderer.renderDom(
        Type.tuple([
          Type.atom("element"),
          Type.bitstring(tagName),
          Type.list(attrs),
          Type.list(),
        ]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

    // A rendered vnode standing in for the patched one: Snabbdom hands the hooks the vnode with
    // its live element attached.
    const patched = (vnode, elm = {}) => Object.assign(vnode, {elm});

    afterEach(() => {
      Renderer.resetFocusCandidates();
      Renderer.isPageArrival = false;
    });

    describe("$focused attribute", () => {
      it("truthy expression renders autofocus and marks the element focused", () => {
        const result = render([exprAttr("$focused", Type.bitstring("yes"))]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.attrs.autofocus);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.hologramFocused);
      });

      it("false expression renders no autofocus and marks the element unfocused", () => {
        const result = render([exprAttr("$focused", Type.boolean(false))]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data.attrs, "autofocus");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isFalse(result.data.hologramFocused);
      });

      it("nil expression renders no autofocus and marks the element unfocused", () => {
        const result = render([exprAttr("$focused", Type.nil())]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data.attrs, "autofocus");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isFalse(result.data.hologramFocused);
      });

      it("bare $focused is true", () => {
        const result = render([boolAttr("$focused")]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.attrs.autofocus);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.hologramFocused);
      });

      it("the last $focused wins", () => {
        const result = render([
          exprAttr("$focused", Type.boolean(true)),
          exprAttr("$focused", Type.boolean(false)),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data.attrs, "autofocus");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isFalse(result.data.hologramFocused);
      });

      it("a false $focused drops an autofocus from a spread", () => {
        const result = render([
          spreadAttr([[Type.atom("autofocus"), Type.boolean(true)]]),
          exprAttr("$focused", Type.boolean(false)),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data.attrs, "autofocus");
      });

      it("a true $focused overrides a false autofocus from a spread", () => {
        const result = render([
          exprAttr("$focused", Type.boolean(true)),
          spreadAttr([[Type.atom("autofocus"), Type.boolean(false)]]),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.attrs.autofocus);
      });

      it("binds no event listener", () => {
        const result = render([exprAttr("$focused", Type.boolean(true))]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(result.data.on, {});
      });

      it("a literal autofocus alone doesn't mark the element", () => {
        const result = render([boolAttr("autofocus")]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isTrue(result.data.attrs.autofocus);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data, "hologramFocused");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.isFunction(result.data.hook.insert);
      });

      it("an element without autofocus or $focused gets no hooks", () => {
        const result = render([textAttr("id", "abc")]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.notProperty(result.data, "hook");
      });
    });

    describe("focus hooks", () => {
      it("insert collects an element rendered with $focused true", () => {
        const result = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.data.hook.insert(result);

        assert.deepStrictEqual(Renderer.focusCandidates, [result.elm]);
      });

      it("insert collects a literal autofocus", () => {
        const result = patched(render([boolAttr("autofocus")]));

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.data.hook.insert(result);

        assert.deepStrictEqual(Renderer.focusCandidates, [result.elm]);
      });

      it("insert collects an autofocus written with a value", () => {
        const result = patched(
          render([exprAttr("autofocus", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.data.hook.insert(result);

        assert.deepStrictEqual(Renderer.focusCandidates, [result.elm]);
      });

      it("insert ignores an element rendered with $focused false", () => {
        const result = patched(
          render([exprAttr("$focused", Type.boolean(false))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        result.data.hook.insert(result);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
      });

      it("update collects a change from false to true", () => {
        const oldVnode = render([exprAttr("$focused", Type.boolean(false))]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
        assert.deepStrictEqual(Renderer.blurCandidates, []);
      });

      it("update collects an element that starts declaring $focused true", () => {
        const oldVnode = render([textAttr("id", "abc")]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
      });

      it("update ignores true staying true", () => {
        const oldVnode = render([exprAttr("$focused", Type.boolean(true))]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
        assert.deepStrictEqual(Renderer.blurCandidates, []);
      });

      it("update ignores a literal autofocus on a re-render", () => {
        const oldVnode = render([boolAttr("autofocus")]);
        const newVnode = patched(render([boolAttr("autofocus")]));

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
      });

      it("update collects a literal autofocus on a page arrival", () => {
        Renderer.isPageArrival = true;

        const oldVnode = render([boolAttr("autofocus")]);
        const newVnode = patched(render([boolAttr("autofocus")]));

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
      });

      it("update collects $focused true staying true on a page arrival", () => {
        Renderer.isPageArrival = true;

        const oldVnode = render([exprAttr("$focused", Type.boolean(true))]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
      });

      it("update ignores $focused false on a page arrival", () => {
        Renderer.isPageArrival = true;

        const oldVnode = render([exprAttr("$focused", Type.boolean(false))]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(false))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
      });

      // The interim page a navigation patches in is rendered from the server's tree, which carries
      // autofocus and no hologramFocused. Focus landed when that page appeared, so the mount's
      // render must see no change on it.
      it("update ignores an element kept from the interim page", () => {
        const oldVnode = render([boolAttr("autofocus")]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(true))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
        assert.deepStrictEqual(Renderer.blurCandidates, []);
      });

      it("update collects a blur when the previous render carried autofocus", () => {
        const oldVnode = render([boolAttr("autofocus")]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(false))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.blurCandidates, [newVnode.elm]);
      });

      it("update collects a change from true to false as a blur", () => {
        const oldVnode = render([exprAttr("$focused", Type.boolean(true))]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(false))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
        assert.deepStrictEqual(Renderer.blurCandidates, [newVnode.elm]);
      });

      it("update collects no blur for an element that never declared focus", () => {
        const oldVnode = render([textAttr("id", "abc")]);
        const newVnode = patched(
          render([exprAttr("$focused", Type.boolean(false))]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.deepStrictEqual(Renderer.blurCandidates, []);
      });

      it("a controlled input keeps its value hooks next to the focus hooks", () => {
        const oldVnode = render([
          textAttr("value", "old"),
          exprAttr("$focused", Type.boolean(false)),
        ]);

        const input = document.createElement("input");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        input.value = "old";

        const newVnode = patched(
          render([
            textAttr("value", "new"),
            exprAttr("$focused", Type.boolean(true)),
          ]),
          input,
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.create(null, newVnode);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(newVnode.elm.value, "new");

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.elm.value = "old";
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.postpatch(oldVnode, newVnode);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(newVnode.elm.value, "new");
        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
      });

      it("a controlled checkbox keeps its checked hooks next to the focus hooks", () => {
        const oldVnode = render([
          textAttr("type", "checkbox"),
          exprAttr("checked", Type.boolean(false)),
          exprAttr("$focused", Type.boolean(false)),
        ]);

        const newVnode = patched(
          render([
            textAttr("type", "checkbox"),
            exprAttr("checked", Type.boolean(true)),
            exprAttr("$focused", Type.boolean(true)),
          ]),
          {checked: false},
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.create(null, newVnode);
        assert.isTrue(newVnode.elm.checked);

        newVnode.elm.checked = false;
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        newVnode.data.hook.update(oldVnode, newVnode);

        assert.isTrue(newVnode.elm.checked);
        assert.deepStrictEqual(Renderer.focusCandidates, [newVnode.elm]);
      });
    });

    describe("settleFocus()", () => {
      let elements;

      beforeEach(() => {
        elements = ["a", "b", "c"].map((id) => {
          const element = document.createElement("input");
          element.id = id;
          document.body.appendChild(element);

          return element;
        });
      });

      afterEach(() => {
        elements.forEach((element) => element.remove());
      });

      it("focuses the first candidate in document order", () => {
        // Neither the first nor the last one collected, so only document order picks it.
        Renderer.focusCandidates = [elements[1], elements[0], elements[2]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[0]);
      });

      // A div without a tabindex can't take focus, the way a disabled or hidden field can't.
      it("passes over a candidate that can't take focus", () => {
        const div = document.createElement("div");
        document.body.insertBefore(div, elements[0]);

        try {
          Renderer.focusCandidates = [elements[2], div];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, elements[2]);
        } finally {
          div.remove();
        }
      });

      it("keeps focus on a later candidate on a page arrival", () => {
        const div = document.createElement("div");
        document.body.insertBefore(div, elements[0]);

        try {
          elements[0].focus();
          Renderer.isPageArrival = true;
          Renderer.focusCandidates = [div, elements[2]];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, elements[2]);
        } finally {
          div.remove();
        }
      });

      // A wrapper that passes focus on to a field inside it took focus, however it ended up.
      it("counts a candidate that passes focus on as having taken it", () => {
        const wrapper = document.createElement("div");
        wrapper.tabIndex = -1;
        wrapper.addEventListener("focus", () => elements[1].focus());
        document.body.insertBefore(wrapper, elements[0]);

        try {
          Renderer.isPageArrival = true;
          Renderer.focusCandidates = [wrapper, elements[2]];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, elements[1]);
        } finally {
          wrapper.remove();
        }
      });

      it("blurs on a page arrival when no candidate can take focus", () => {
        const div = document.createElement("div");
        document.body.appendChild(div);

        try {
          elements[0].focus();
          Renderer.isPageArrival = true;
          Renderer.focusCandidates = [div];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, document.body);
        } finally {
          div.remove();
        }
      });

      it("leaves focus alone on an ordinary render when no candidate can take focus", () => {
        const div = document.createElement("div");
        document.body.appendChild(div);

        try {
          elements[0].focus();
          Renderer.focusCandidates = [div];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, elements[0]);
        } finally {
          div.remove();
        }
      });

      it("skips a candidate that is no longer in the document", () => {
        elements[0].remove();
        Renderer.focusCandidates = [elements[0], elements[2]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[2]);
      });

      it("blurs a blur candidate that has focus", () => {
        elements[0].focus();
        Renderer.blurCandidates = [elements[0]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, document.body);
      });

      it("leaves focus alone when the blur candidate doesn't have it", () => {
        elements[1].focus();
        Renderer.blurCandidates = [elements[0]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[1]);
      });

      it("ends on the focused element when one render blurs one and focuses another", () => {
        elements[0].focus();
        Renderer.blurCandidates = [elements[0]];
        Renderer.focusCandidates = [elements[1]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[1]);
      });

      it("blurs the active element on a page arrival that focuses nothing", () => {
        elements[0].focus();
        Renderer.isPageArrival = true;

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, document.body);
      });

      it("keeps a candidate's focus on a page arrival", () => {
        elements[0].focus();
        Renderer.isPageArrival = true;
        Renderer.focusCandidates = [elements[1]];

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[1]);
      });

      it("leaves the active element alone on an ordinary render that focuses nothing", () => {
        elements[0].focus();

        Renderer.settleFocus(false);

        assert.strictEqual(document.activeElement, elements[0]);
      });

      // The DOM fires focus and blur for a programmatic move exactly as for a user's. The ones a
      // settle causes, the blur of the element giving focus up included, must read as the
      // runtime's, so the $focus and $blur bindings they reach stay quiet.
      it("marks the focus and blur events it causes as the runtime's", () => {
        const seen = [];
        const record = (event) =>
          seen.push([
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            event.type,
            event.target.id,
            FocusEvent.isRuntimeFocusChange,
          ]);

        elements.forEach((element) => {
          element.addEventListener("focus", record);
          element.addEventListener("blur", record);
        });

        elements[0].focus();
        seen.length = 0;

        Renderer.blurCandidates = [elements[0]];
        Renderer.focusCandidates = [elements[1]];

        Renderer.settleFocus(false);

        assert.deepStrictEqual(seen, [
          ["blur", "a", true],
          ["focus", "b", true],
        ]);

        assert.isFalse(FocusEvent.isRuntimeFocusChange);
      });

      it("marks the blur of a page arrival that focuses nothing as the runtime's", () => {
        let isRuntimeFocusChange = null;

        elements[0].addEventListener("blur", () => {
          isRuntimeFocusChange = FocusEvent.isRuntimeFocusChange;
        });

        elements[0].focus();
        Renderer.isPageArrival = true;

        Renderer.settleFocus(false);

        assert.isTrue(isRuntimeFocusChange);
        assert.isFalse(FocusEvent.isRuntimeFocusChange);
      });

      it("restores the runtime mark it found", () => {
        FocusEvent.isRuntimeFocusChange = true;
        Renderer.focusCandidates = [elements[1]];

        try {
          Renderer.settleFocus(false);

          assert.isTrue(FocusEvent.isRuntimeFocusChange);
        } finally {
          FocusEvent.isRuntimeFocusChange = false;
        }
      });

      it("clears the runtime mark when a move raises", () => {
        elements[1].focus = () => {
          throw new Error("focus failed");
        };

        Renderer.focusCandidates = [elements[1]];

        assert.throws(() => Renderer.settleFocus(false), "focus failed");
        assert.isFalse(FocusEvent.isRuntimeFocusChange);
      });

      describe("a form whose fields hide its properties", () => {
        let form;

        beforeEach(() => {
          form = document.createElement("form");
          form.tabIndex = -1;

          form.innerHTML = [
            "blur",
            "compareDocumentPosition",
            "focus",
            "isConnected",
          ]
            .map((name) => `<input name="${name}">`)
            .join("");

          document.body.insertBefore(form, elements[0]);
        });

        afterEach(() => {
          form.remove();
        });

        it("is focused", () => {
          hideFormProperties(form);
          Renderer.focusCandidates = [elements[0], form];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, form);
        });

        it("isn't focused when it's no longer in the document", () => {
          const focusSpy = sinon.spy(window.HTMLElement.prototype, "focus");

          try {
            hideFormProperties(form);
            form.remove();
            Renderer.focusCandidates = [form];

            Renderer.settleFocus(false);

            sinon.assert.notCalled(focusSpy);
          } finally {
            focusSpy.restore();
          }
        });

        it("is blurred", () => {
          form.focus();
          hideFormProperties(form);
          Renderer.blurCandidates = [form];

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, document.body);
        });

        it("is blurred on a page arrival", () => {
          form.focus();
          hideFormProperties(form);
          Renderer.isPageArrival = true;

          Renderer.settleFocus(false);

          assert.strictEqual(document.activeElement, document.body);
        });
      });

      it("does nothing on the boot render", () => {
        elements[0].focus();
        Renderer.blurCandidates = [elements[0]];
        Renderer.focusCandidates = [elements[1]];

        Renderer.settleFocus(true);

        assert.strictEqual(document.activeElement, elements[0]);
      });

      it("clears both candidate lists and the page arrival flag", () => {
        Renderer.focusCandidates = [elements[0]];
        Renderer.blurCandidates = [elements[1]];
        Renderer.isPageArrival = true;

        Renderer.settleFocus(true);

        assert.deepStrictEqual(Renderer.focusCandidates, []);
        assert.deepStrictEqual(Renderer.blurCandidates, []);
        assert.isFalse(Renderer.isPageArrival);
      });
    });
  });

  describe("context", () => {
    it("emitted in page, accessed in component nested in page", () => {
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module39"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module39"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["prop_aaa = 123"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("emitted in page, accessed in component nested in layout", () => {
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module47"),
      );

      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module46"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module46"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["prop_aaa = 123"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("emitted in page, accessed in layout", () => {
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module41"),
      );

      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module40"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module40"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["prop_aaa = 123"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("emmited in layout, accessed in component nested in page", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module43"),
      );

      const layoutEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module42"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("layout"), layoutEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module43"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["prop_aaa = 123"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("emitted in layout, accessed in component nested in layout", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module45"),
      );

      const layoutEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module44"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("layout"), layoutEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module45"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["prop_aaa = 123"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("emitted in component, accessed in component", () => {
      const cid = Type.bitstring("component_37");

      const entry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module37"),
        emittedContext: Type.map([
          [
            Type.tuple([Type.atom("my_scope"), Type.atom("my_key")]),
            Type.integer(123),
          ],
        ]),
      });

      ComponentRegistry.putEntry(cid, entry);

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module37"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ["prop_aaa = 123"]);
    });
  });

  describe("page", () => {
    it("inside layout slot", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module14"),
      );
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module15"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module14"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          "layout template start, page template, layout template end",
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("a prop error in page content its layout passes on through a nested slot names the page", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module116"),
      );
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module114"),
      );

      assertBoxedError(
        () =>
          Renderer.renderPage(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module116"),
            Type.map(),
          ),
        "Hologram.PropError",
        'component "Hologram.Test.Fixtures.Template.Renderer.Module89" is missing required prop "aaa", ' +
          'rendered from "Hologram.Test.Fixtures.Template.Renderer.Module116"',
      );
    });

    it("with unregistered var used", () => {
      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.Module122",
        ),
        state: Type.map([[Type.atom("b"), Type.integer(222)]]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      assertBoxedError(
        () =>
          Renderer.renderPage(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module122"),
            Type.map(),
          ),
        "Hologram.MisuseError",
        'undefined var @c in the template of "Hologram.Test.Fixtures.Template.Renderer.Module122", ' +
          "available vars: @b",
      );
    });

    // This test case doesn't apply to the client renderer, because the client renderer receives already cast page params.
    // it("cast page params")

    it("cast layout explicit static props", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module25"),
      );
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module26"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module25"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          'layout vars = %{__hologram_vars__: true, cid: "layout", prop_1: "prop_value_1", prop_3: "prop_value_3"}',
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("cast layout props passed implicitely from page state", () => {
      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module27"),
        state: Type.map([
          [Type.atom("prop_1"), Type.bitstring("prop_value_1")],
          [Type.atom("prop_2"), Type.bitstring("prop_value_2")],
          [Type.atom("prop_3"), Type.bitstring("prop_value_3")],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module26"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module27"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          'layout vars = %{__hologram_vars__: true, cid: "layout", prop_1: "prop_value_1", prop_3: "prop_value_3"}',
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("aggregate page vars", () => {
      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module21"),
        state: Type.map([
          [Type.atom("key_3"), Type.bitstring("state_value_3")],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module21"),
        Type.map([
          [Type.atom("key_1"), Type.bitstring("param_value_1")],
          [Type.atom("key_2"), Type.bitstring("param_value_2")],
        ]),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          'page vars = %{__hologram_vars__: true, key_1: "param_value_1", key_2: "param_value_2", key_3: "state_value_3"}',
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("writes the page params onto the page component struct", () => {
      const pageEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module21"),
        state: Type.map([
          [Type.atom("key_3"), Type.bitstring("state_value_3")],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("page"), pageEntry);

      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      const params = Type.map([
        [Type.atom("key_1"), Type.bitstring("param_value_1")],
        [Type.atom("key_2"), Type.bitstring("param_value_2")],
      ]);

      Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module21"),
        params,
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](
          Type.atom("props"),
          ComponentRegistry.getComponentStruct(Type.bitstring("page")),
        ),
        params,
      );
    });

    it("aggregate layout vars", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module24"),
      );

      const layoutEntry = componentRegistryEntryFixture({
        module: Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module23"),
        state: Type.map([
          [Type.atom("key_3"), Type.bitstring("state_value_3")],
        ]),
      });

      ComponentRegistry.putEntry(Type.bitstring("layout"), layoutEntry);

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module24"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          'layout vars = %{__hologram_vars__: true, cid: "layout", key_1: "prop_value_1", key_2: "prop_value_2", key_3: "state_value_3"}',
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("with DOCTYPE", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module62"),
      );
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module62"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        "\n  ",
        vnode("body", {attrs: {}, on: {}}, ["\n    Module62\n  "]),
        "\n",
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("without the root <html> element", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module63"),
      );
      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.LayoutFixture"),
      );

      const result = Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module63"),
        Type.map(),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["abc"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "escaping" and server-side Renderer "escaping" unit tests consistent.
  //
  // Note: the behaviour is different on client-side vs server-side
  // because client-side escaping is delegated to Snabbdom
  describe("escaping", () => {
    const context = Type.map();
    const defaultTarget = Type.bitstring("my_target");
    const parentTagName = "div";
    const slots = Type.keywordList();

    // Note: server-side version escapes
    it("text inside non-raw-text elements", () => {
      // <div>abc < xyz</div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list(),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("abc < xyz")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {}, on: {}}, ["abc < xyz"]);

      assert.deepStrictEqual(result, expected);
    });

    it("text inside script elements", () => {
      // <script>abc < xyz</script>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("script"),
        Type.list(),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("abc < xyz")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "script",
        {
          attrs: {},
          hologramScript: {code: "abc < xyz", src: null},
          key: "__hologramScript__:abc < xyz",
          on: {},
        },
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    // The client never escapes plain text - it sets it through the DOM, where nothing decodes.
    // A style element carries no resource key, unlike a script.
    it("text inside style elements", () => {
      // <style>a > b & c</style>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("style"),
        Type.list(),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring("a > b & c")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("style", {attrs: {}, on: {}}, ["a > b & c"]);

      assert.deepStrictEqual(result, expected);
    });

    it("text inside public comments", () => {
      // <!-- a & b < c > d "e" 'f' -->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([
            Type.atom("text"),
            Type.bitstring(` a & b < c > d "e" 'f' `),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "!",
        " a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39; ",
      );

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("text inside attribute", () => {
      // <div class="abc < xyz"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("class"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("abc < xyz")]),
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {class: "abc < xyz"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("expression inside non-raw-text elements", () => {
      // <div>{"abc < xyz"}</div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring("abc < xyz")]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {}, on: {}}, ["abc < xyz"]);

      assert.deepStrictEqual(result, expected);
    });

    // Note: escaped the same way on the server
    it("expression inside script elements", () => {
      // <script>{"abc < xyz"}</script>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("script"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring("abc < xyz")]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "script",
        {
          attrs: {},
          hologramScript: {code: "abc \\u{3C} xyz", src: null},
          key: "__hologramScript__:abc \\u{3C} xyz",
          on: {},
        },
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    // The text an expression contributes to a script element, as rendered by the client.
    const scriptExpressionText = (text) => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("script"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring(text)]),
          ]),
        ]),
      ]);

      return Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).data.hologramScript.code;
    };

    it("expression inside script elements, backslash char", () => {
      assert.equal(scriptExpressionText("\\"), "\\\\");
    });

    it("expression inside script elements, double quote char", () => {
      assert.equal(scriptExpressionText('"'), '\\"');
    });

    it("expression inside script elements, single quote char", () => {
      assert.equal(scriptExpressionText("'"), "\\'");
    });

    it("expression inside script elements, backtick char", () => {
      assert.equal(scriptExpressionText("`"), "\\`");
    });

    it("expression inside script elements, dollar char", () => {
      assert.equal(scriptExpressionText("$"), "\\$");
    });

    it("expression inside script elements, line feed char", () => {
      assert.equal(scriptExpressionText("\n"), "\\n");
    });

    it("expression inside script elements, carriage return char", () => {
      assert.equal(scriptExpressionText("\r"), "\\r");
    });

    it("expression inside script elements, null char", () => {
      assert.equal(scriptExpressionText("\0"), "\\u{0}");
    });

    it("expression inside script elements, less-than char", () => {
      assert.equal(scriptExpressionText("<"), "\\u{3C}");
    });

    it("expression inside script elements, closing script tag", () => {
      assert.equal(scriptExpressionText("</script>"), "\\u{3C}/script>");
    });

    it("expression inside script elements, template literal expression opener", () => {
      assert.equal(scriptExpressionText("${x}"), "\\${x}");
    });

    it("expression inside script elements, greater-than and ampersand chars travel as themselves", () => {
      assert.equal(scriptExpressionText("a > b & c"), "a > b & c");
    });

    it("expression inside script elements, non-ASCII text travels as itself", () => {
      assert.equal(scriptExpressionText("全息图"), "全息图");
    });

    it("expression inside script elements, text around escaped chars is kept", () => {
      assert.equal(
        scriptExpressionText('say "hi" <b>'),
        'say \\"hi\\" \\u{3C}b>',
      );
    });

    // Note: escaped the same way on the server
    it("expression inside style elements", () => {
      // <style>{"abc < xyz"}</style>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("style"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring("abc < xyz")]),
          ]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("style", {attrs: {}, on: {}}, [
        "abc \\00003C  xyz",
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // The text an expression contributes to a style element, as rendered by the client.
    const styleExpressionText = (text) => {
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("style"),
        Type.list(),
        Type.list([
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring(text)]),
          ]),
        ]),
      ]);

      return Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).children[0].text;
    };

    it("expression inside style elements, backslash char", () => {
      assert.equal(styleExpressionText("\\"), "\\\\");
    });

    it("expression inside style elements, double quote char", () => {
      assert.equal(styleExpressionText('"'), '\\"');
    });

    it("expression inside style elements, single quote char", () => {
      assert.equal(styleExpressionText("'"), "\\'");
    });

    it("expression inside style elements, line feed char", () => {
      assert.equal(styleExpressionText("\n"), "\\00000A ");
    });

    it("expression inside style elements, carriage return char", () => {
      assert.equal(styleExpressionText("\r"), "\\00000D ");
    });

    it("expression inside style elements, form feed char", () => {
      assert.equal(styleExpressionText("\f"), "\\00000C ");
    });

    it("expression inside style elements, null char", () => {
      assert.equal(styleExpressionText("\0"), "\\00FFFD ");
    });

    it("expression inside style elements, less-than char", () => {
      assert.equal(styleExpressionText("<"), "\\00003C ");
    });

    it("expression inside style elements, closing style tag", () => {
      assert.equal(styleExpressionText("</style>"), "\\00003C /style>");
    });

    it("expression inside style elements, backtick and dollar chars travel as themselves", () => {
      assert.equal(styleExpressionText("`${x}"), "`${x}");
    });

    it("expression inside style elements, greater-than and ampersand chars travel as themselves", () => {
      assert.equal(styleExpressionText("a > b & c"), "a > b & c");
    });

    it("expression inside style elements, space after an escaped char is kept", () => {
      assert.equal(styleExpressionText("a< b"), "a\\00003C  b");
    });

    it("expression inside style elements, hex digit after an escaped char is not absorbed", () => {
      assert.equal(styleExpressionText("<a"), "\\00003C a");
    });

    it("expression inside style elements, non-ASCII text travels as itself", () => {
      assert.equal(styleExpressionText("全息图"), "全息图");
    });

    it("expression inside style elements, text around escaped chars is kept", () => {
      assert.equal(
        styleExpressionText('say "hi" <b>'),
        'say \\"hi\\" \\00003C b>',
      );
    });

    describe("expression in a component inside raw text elements", () => {
      // An element of the given tag name, made by a dynamic tag, holding the given component.
      const renderInDynamicTag = (
        tagName,
        moduleName,
        propsDom,
        childrenDom = [],
      ) => {
        const componentNode = Type.tuple([
          Type.atom("component"),
          Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${moduleName}`),
          Type.list(propsDom),
          Type.list(childrenDom),
        ]);

        const node = Type.tuple([
          Type.atom("dynamic_tag"),
          Type.tuple([Type.bitstring(tagName)]),
          Type.list(),
          Type.list([componentNode]),
        ]);

        return Renderer.renderDom(
          node,
          context,
          slots,
          defaultTarget,
          parentTagName,
        );
      };

      const expressionNode = (text) =>
        Type.tuple([
          Type.atom("expression"),
          Type.tuple([Type.bitstring(text)]),
        ]);

      // a={%{b: text}}
      const propA = (text) =>
        Type.tuple([
          Type.bitstring("a"),
          Type.keywordList([
            [
              Type.atom("expression"),
              Type.tuple([Type.map([[Type.atom("b"), Type.bitstring(text)]])]),
            ],
          ]),
        ]);

      it("template of a stateless component inside script elements", () => {
        // <{"script"}><Module123 a={%{b: "</script>"}} /></{"script"}>
        const result = renderInDynamicTag("script", "Module123", [
          propA("</script>"),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(result.data.hologramScript.code, "a_b = \\u{3C}/script>");
      });

      it("template of a stateful component inside script elements", () => {
        // <{"script"}><Module123 cid="my_component" a={%{b: "</script>"}} /></{"script"}>
        const cidProp = Type.tuple([
          Type.bitstring("cid"),
          Type.keywordList([[Type.atom("text"), cid]]),
        ]);

        initComponentRegistryEntry(
          cid,
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module123"),
        );

        const result = renderInDynamicTag("script", "Module123", [
          cidProp,
          propA("</script>"),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(result.data.hologramScript.code, "a_b = \\u{3C}/script>");
      });

      it("slot content of a component inside script elements", () => {
        // <{"script"}><Module8>{"</script>"}</Module8></{"script"}>
        const result = renderInDynamicTag(
          "script",
          "Module8",
          [],
          [expressionNode("</script>")],
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(result.data.hologramScript.code, "abc\\u{3C}/script>xyz");
      });

      it("template of a component inside style elements", () => {
        // <{"style"}><Module123 a={%{b: "</style>"}} /></{"style"}>
        const result = renderInDynamicTag("style", "Module123", [
          propA("</style>"),
        ]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(result.children[0].text, "a_b = \\00003C /style>");
      });
    });

    it("expression inside public comments", () => {
      // <!-- {@text} -->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          Type.tuple([Type.atom("text"), Type.bitstring(" ")]),
          Type.tuple([
            Type.atom("expression"),
            Type.tuple([Type.bitstring(`a & b < c > d "e" 'f'`)]),
          ]),
          Type.tuple([Type.atom("text"), Type.bitstring(" ")]),
        ]),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "!",
        " a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39; ",
      );

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("expression inside non-input attribute", () => {
      // <div class={"abc < xyz"}></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("class"),
            Type.list([
              Type.tuple([
                Type.atom("expression"),
                Type.tuple([Type.bitstring("abc < xyz")]),
              ]),
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode("div", {attrs: {class: "abc < xyz"}, on: {}}, []);

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("expression inside input non-controlled attribute", () => {
      // <input type="text" class={"abc < xyz"} />
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("input"),
        Type.list([
          Type.tuple([
            Type.bitstring("type"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("text")]]),
          ]),
          Type.tuple([
            Type.bitstring("class"),
            Type.keywordList([
              [
                Type.atom("expression"),
                Type.tuple([Type.bitstring("abc < xyz")]),
              ],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "input",
        {attrs: {class: "abc < xyz", type: "text"}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("multi-part attribute", () => {
      // <div class="a < b {"< c <"} d < e"></div>
      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("class"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("a < b ")],
              [Type.atom("expression"), Type.tuple([Type.bitstring("< c <")])],
              [Type.atom("text"), Type.bitstring(" d < e")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      const expected = vnode(
        "div",
        {attrs: {class: "a < b < c < d < e"}, on: {}},
        [],
      );

      assert.deepStrictEqual(result, expected);
    });

    // Note: server-side version escapes
    it("text inside component prop", () => {
      // <Module64 my_prop="abc < xyz" />
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
        Type.list([
          Type.tuple([
            Type.bitstring("my_prop"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("abc < xyz")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ['my_prop = "abc < xyz"']);
    });

    // Note: server-side version escapes
    it("multi-part component prop", () => {
      // <Module64 my_prop="a < b {"< c <"} d < e" />
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module64"),
        Type.list([
          Type.tuple([
            Type.bitstring("my_prop"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("a < b ")],
              [Type.atom("expression"), Type.tuple([Type.bitstring("< c <")])],
              [Type.atom("text"), Type.bitstring(" d < e")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const result = Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(result, ['my_prop = "a < b < c < d < e"']);
    });

    describe("client-side only", () => {
      describe("form inputs", () => {
        it("does not escape expressions in text input value attribute", () => {
          // <input type="text" value={"abc < xyz"} />
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.keywordList([
              [
                Type.bitstring("type"),
                Type.keywordList([[Type.atom("text"), Type.bitstring("text")]]),
              ],
              [
                Type.bitstring("value"),
                Type.keywordList([
                  [
                    Type.atom("expression"),
                    Type.tuple([Type.bitstring("abc < xyz")]),
                  ],
                ]),
              ],
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hologramFormInputValue,
            "abc < xyz",
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
            undefined,
          );
        });

        it("does not escape expressions in email input value attribute", () => {
          // <input type="email" value={"abc < xyz"} />
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("input"),
            Type.keywordList([
              [
                Type.bitstring("type"),
                Type.keywordList([
                  [Type.atom("text"), Type.bitstring("email")],
                ]),
              ],
              [
                Type.bitstring("value"),
                Type.keywordList([
                  [
                    Type.atom("expression"),
                    Type.tuple([Type.bitstring("abc < xyz")]),
                  ],
                ]),
              ],
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hologramFormInputValue,
            "abc < xyz",
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
            undefined,
          );
        });

        it("does not escape expressions in textarea value attribute", () => {
          // <textarea value={"abc < xyz"}></textarea>
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("textarea"),
            Type.keywordList([
              [
                Type.bitstring("value"),
                Type.keywordList([
                  [
                    Type.atom("expression"),
                    Type.tuple([Type.bitstring("abc < xyz")]),
                  ],
                ]),
              ],
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hologramFormInputValue,
            "abc < xyz",
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
            undefined,
          );
        });

        it("does not escape expressions in select value attribute", () => {
          // <select value={"abc < xyz"}></select>
          const node = Type.tuple([
            Type.atom("element"),
            Type.bitstring("select"),
            Type.keywordList([
              [
                Type.bitstring("value"),
                Type.keywordList([
                  [
                    Type.atom("expression"),
                    Type.tuple([Type.bitstring("abc < xyz")]),
                  ],
                ]),
              ],
            ]),
            Type.list(),
          ]);

          const result = Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.hologramFormInputValue,
            "abc < xyz",
          );

          assert.deepStrictEqual(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            result.data.attrs["data-hologram-form-input-value"],
            undefined,
          );
        });
      });
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "value completing a sequence" and server-side Renderer "value completing
  // a sequence" unit tests consistent.
  describe("value completing a sequence", () => {
    const textNode = (text) =>
      Type.tuple([Type.atom("text"), Type.bitstring(text)]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    // <Module68>{text}</Module68>
    const slotComponentNode = (text) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module68"),
        Type.list(),
        Type.list([expressionNode(Type.bitstring(text))]),
      ]);

    const renderElement = (tagName, childrenDom) =>
      Renderer.renderDom(
        Type.tuple([
          Type.atom("element"),
          Type.bitstring(tagName),
          Type.list(),
          Type.list(childrenDom),
        ]),
        Type.map(),
        Type.keywordList(),
        Type.bitstring("my_target"),
        "div",
      );

    // The code of a script element, which its key has to hold whole.
    const scriptText = (childrenDom) => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const {hologramScript, key} = renderElement("script", childrenDom).data;
      assert.equal(key, `__hologramScript__:${hologramScript.code}`);

      return hologramScript.code;
    };

    // The text of a style element, which has to be its only child.
    const styleText = (childrenDom) => {
      const {children} = renderElement("style", childrenDom);
      assert.equal(children.length, 1);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return children[0].text;
    };

    describe("script elements", () => {
      it("closing script tag, after its less-than char", () => {
        // <script>"<{"/script>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("/script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("closing script tag, after its slash", () => {
        // <script>"</{"script>"}"</script>
        const text = scriptText([
          textNode('"</'),
          expressionNode(Type.bitstring("script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</\\u0073cript>"');
      });

      it("closing script tag, at its last char", () => {
        // <script>"</scrip{"t>"}"</script>
        const text = scriptText([
          textNode('"</scrip'),
          expressionNode(Type.bitstring("t>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</scrip\\u0074>"');
      });

      it("closing script tag, in uppercase", () => {
        // <script>"</SC{"RIPT>"}"</script>
        const text = scriptText([
          textNode('"</SC'),
          expressionNode(Type.bitstring("RIPT>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</SC\\u0052IPT>"');
      });

      for (const [name, char, escape] of [
        ["greater-than char", ">", "\\u003E"],
        ["slash", "/", "\\u002F"],
        ["space", " ", "\\u0020"],
        ["tab", "\t", "\\u0009"],
        ["form feed", "\f", "\\u000C"],
        ["line feed", "\n", "\\n"],
        ["carriage return", "\r", "\\r"],
      ]) {
        it(`closing script tag, after its name, ${name}`, () => {
          // <script>"</script{char <> "a"}"</script>
          const text = scriptText([
            textNode('"</script'),
            expressionNode(Type.bitstring(`${char}a`)),
            textNode('"'),
          ]);

          assert.equal(text, `"</script${escape}a"`);
        });
      }

      it("opening script tag, after its name", () => {
        // <script>"<!--<script{">"}"</script>
        const text = scriptText([
          textNode('"<!--<script'),
          expressionNode(Type.bitstring(">")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!--<script\\u003E"');
      });

      it("opening script tag", () => {
        // <script>"<{"script>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u0073cript>"');
      });

      it("comment start", () => {
        // <script>"<{"!--"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("!--")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u0021--"');
      });

      it("comment start, at its last char", () => {
        // <script>"<!-{"-"}"</script>
        const text = scriptText([
          textNode('"<!-'),
          expressionNode(Type.bitstring("-")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!-\\u002D"');
      });

      it("split across two values", () => {
        // <script>"<{"/scr"}{"ipt>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("/scr")),
          expressionNode(Type.bitstring("ipt>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("split across a value and the literal text after it", () => {
        // <script>"<{"/"}script>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("/")),
          textNode('script>"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("after empty values", () => {
        // <script>"<{""}{nil}{"/script>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          expressionNode(Type.nil()),
          expressionNode(Type.bitstring("/script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("after an empty value and more literal text", () => {
        // <script>"<{""}/scr{"ipt>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode("/scr"),
          expressionNode(Type.bitstring("ipt>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</scr\\u0069pt>"');
      });

      it("after an earlier less-than char in the literal text", () => {
        // <script>"<b><{"/script>"}"</script>
        const text = scriptText([
          textNode('"<b><'),
          expressionNode(Type.bitstring("/script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<b><\\u002Fscript>"');
      });

      it("inside an if block", () => {
        // <script>"<{%if true}{"/script>"}{/if}"</script>
        const text = scriptText([
          textNode('"<'),
          Type.list([expressionNode(Type.bitstring("/script>"))]),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("in the slot content of a component", () => {
        // <script>"<<Module68>{"/script>"}</Module68>"</script>
        const text = scriptText([
          textNode('"<'),
          slotComponentNode("/script>"),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\u002Fscript>"');
      });

      it("value not going on with the sequence", () => {
        // <script>"<{"b>"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("b>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<b>"');
      });

      it("value going on with a sequence only a style element guards", () => {
        // <script>"</s{"tyle>"}"</script>
        const text = scriptText([
          textNode('"</s'),
          expressionNode(Type.bitstring("tyle>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</style>"');
      });

      it("value after a less-than char followed by other text", () => {
        // <script>"< {"/script>"}"</script>
        const text = scriptText([
          textNode('"< '),
          expressionNode(Type.bitstring("/script>")),
          textNode('"'),
        ]);

        assert.equal(text, '"< /script>"');
      });

      it("value making the tag's name a different one", () => {
        // <script>"</script{"s>"}"</script>
        const text = scriptText([
          textNode('"</script'),
          expressionNode(Type.bitstring("s>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</scripts>"');
      });

      it("value after a whole sequence", () => {
        // <script>"<!--{"-"}"</script>
        const text = scriptText([
          textNode('"<!--'),
          expressionNode(Type.bitstring("-")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!---"');
      });

      it("value with a non-ASCII first char", () => {
        // <script>"<{"图"}"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("图")),
          textNode('"'),
        ]);

        assert.equal(text, '"<图"');
      });

      it("value sharing only its first char with the sequence", () => {
        // <script>"<{"span"}>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("span")),
          textNode('>"'),
        ]);

        assert.equal(text, '"<span>"');
      });

      it("value sharing only its first chars with the sequence", () => {
        // <script>"</{"screen"}>"</script>
        const text = scriptText([
          textNode('"</'),
          expressionNode(Type.bitstring("screen")),
          textNode('>"'),
        ]);

        assert.equal(text, '"</screen>"');
      });

      it("value what follows could complete, but does not", () => {
        // <script>"<{"s"}pan>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("s")),
          textNode('pan>"'),
        ]);

        assert.equal(text, '"<\\u0073pan>"');
      });

      it("literal text completing the closing script tag after an empty value", () => {
        // <script>"</{""}script>"</script>
        const text = scriptText([
          textNode('"</'),
          expressionNode(Type.bitstring("")),
          textNode('script>"'),
        ]);

        assert.equal(text, '"</\\u0073cript>"');
      });

      it("literal text completing the closing script tag after its name and an empty value", () => {
        // <script>"</script{""}>"</script>
        const text = scriptText([
          textNode('"</script'),
          expressionNode(Type.bitstring("")),
          textNode('>"'),
        ]);

        assert.equal(text, '"</script\\u003E"');
      });

      it("literal text completing the opening script tag after an empty value", () => {
        // <script>"<{""}script>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode('script>"'),
        ]);

        assert.equal(text, '"<\\u0073cript>"');
      });

      it("literal text completing the comment start after an empty value", () => {
        // <script>"<{""}!--"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode('!--"'),
        ]);

        assert.equal(text, '"<\\u0021--"');
      });

      it("literal text completing the sequence after several empty values", () => {
        // <script>"<{""}/scr{""}ipt>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode("/scr"),
          expressionNode(Type.bitstring("")),
          textNode('ipt>"'),
        ]);

        assert.equal(text, '"</scr\\u0069pt>"');
      });

      it("literal text not completing the sequence after an empty value", () => {
        // <script>"<{""}span>"</script>
        const text = scriptText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode('span>"'),
        ]);

        assert.equal(text, '"<span>"');
      });

      it("literal text after a value not going on with the sequence", () => {
        // <script>"</{"my-"}script>"</script>
        const text = scriptText([
          textNode('"</'),
          expressionNode(Type.bitstring("my-")),
          textNode('script>"'),
        ]);

        assert.equal(text, '"</my-script>"');
      });

      it("script tags in the literal text after a comment start, value between them", () => {
        // <script>"<!--<script>{"-->"}</script>-->"</script>
        const text = scriptText([
          textNode('"<!--<script>'),
          expressionNode(Type.bitstring("-->")),
          textNode('</script>-->"'),
        ]);

        assert.equal(text, '"<!--<\\u0073cript>--><\\u002Fscript>-->"');
      });

      it("script tags in the literal text after a comment start, value in the opening one", () => {
        // <script>"<!--<script{" defer"}>a</script>-->"</script>
        const text = scriptText([
          textNode('"<!--<script'),
          expressionNode(Type.bitstring(" defer")),
          textNode('>a</script>-->"'),
        ]);

        assert.equal(text, '"<!--<script\\u0020defer>a<\\u002Fscript>-->"');
      });

      it("script tags in the literal text after a comment start, empty value in the opening one", () => {
        // <script>"<!--<script{""}>a</script>-->"</script>
        const text = scriptText([
          textNode('"<!--<script'),
          expressionNode(Type.bitstring("")),
          textNode('>a</script>-->"'),
        ]);

        assert.equal(text, '"<!--<script\\u003Ea<\\u002Fscript>-->"');
      });

      it("script tags in the literal text after a comment start, value making the opening one's name a different one", () => {
        // <script>"<!--<script{"s"}>a</script>-->"</script>
        const text = scriptText([
          textNode('"<!--<script'),
          expressionNode(Type.bitstring("s")),
          textNode('>a</script>-->"'),
        ]);

        assert.equal(text, '"<!--<scripts>a<\\u002Fscript>-->"');
      });

      it("script tags in the literal text after a comment start, in uppercase", () => {
        // <script>"<!--<SCRIPT>{"a"}</SCRIPT>-->"</script>
        const text = scriptText([
          textNode('"<!--<SCRIPT>'),
          expressionNode(Type.bitstring("a")),
          textNode('</SCRIPT>-->"'),
        ]);

        assert.equal(text, '"<!--<\\u0053CRIPT>a<\\u002FSCRIPT>-->"');
      });

      it("script tags in the literal text after a comment start, no value", () => {
        // <script>"<!--<script>a</script>-->"</script>
        const text = scriptText([textNode('"<!--<script>a</script>-->"')]);

        assert.equal(text, '"<!--<script>a</script>-->"');
      });

      it("script tags in the literal text inside a closed comment, value after it", () => {
        // <script>"<!--<script>a</script>-->"; "{"b"}"</script>
        const text = scriptText([
          textNode('"<!--<script>a</script>-->"; "'),
          expressionNode(Type.bitstring("b")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!--<script>a</script>-->"; "b"');
      });

      it("script tags in the literal text inside a closed comment, value before it", () => {
        // <script>"{"b"}"; "<!--<script>a</script>-->"</script>
        const text = scriptText([
          textNode('"'),
          expressionNode(Type.bitstring("b")),
          textNode('"; "<!--<script>a</script>-->"'),
        ]);

        assert.equal(text, '"b"; "<!--<script>a</script>-->"');
      });

      it("script tags in the literal text inside a comment that closes with the dashes it starts with, value after it", () => {
        // <script>"<!--><script>"; "{"b"}"</script>
        const text = scriptText([
          textNode('"<!--><script>"; "'),
          expressionNode(Type.bitstring("b")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!--><script>"; "b"');
      });

      it("script tags in the literal text inside a closed comment, value in the next one", () => {
        // <script>"<!--<script>a</script>-->"; "<!--{"b"}-->"</script>
        const text = scriptText([
          textNode('"<!--<script>a</script>-->"; "<!--'),
          expressionNode(Type.bitstring("b")),
          textNode('-->"'),
        ]);

        assert.equal(
          text,
          '"<!--<\\u0073cript>a<\\u002Fscript>-->"; "<!--b-->"',
        );
      });

      it("script tag in the literal text, no comment start", () => {
        // <script>"<script>{"a"}"</script>
        const text = scriptText([
          textNode('"<script>'),
          expressionNode(Type.bitstring("a")),
          textNode('"'),
        ]);

        assert.equal(text, '"<script>a"');
      });

      it("bare number", () => {
        // <script>a <{123}</script>
        const text = scriptText([
          textNode("a <"),
          expressionNode(Type.integer(123)),
        ]);

        assert.equal(text, "a <123");
      });
    });

    describe("style elements", () => {
      it("closing style tag, after its less-than char", () => {
        // <style>"<{"/style>"}"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("/style>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\00002F style>"');
      });

      it("closing style tag, at its last char", () => {
        // <style>"</styl{"e>"}"</style>
        const text = styleText([
          textNode('"</styl'),
          expressionNode(Type.bitstring("e>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</styl\\000065 >"');
      });

      for (const [name, char, escape] of [
        ["greater-than char", ">", "\\00003E "],
        ["slash", "/", "\\00002F "],
        ["space", " ", "\\000020 "],
        ["tab", "\t", "\\000009 "],
        ["form feed", "\f", "\\00000C "],
        ["line feed", "\n", "\\00000A "],
        ["carriage return", "\r", "\\00000D "],
      ]) {
        it(`closing style tag, after its name, ${name}`, () => {
          // <style>"</style{char <> "a"}"</style>
          const text = styleText([
            textNode('"</style'),
            expressionNode(Type.bitstring(`${char}a`)),
            textNode('"'),
          ]);

          assert.equal(text, `"</style${escape}a"`);
        });
      }

      it("closing style tag, in uppercase", () => {
        // <style>"</{"STYLE>"}"</style>
        const text = styleText([
          textNode('"</'),
          expressionNode(Type.bitstring("STYLE>")),
          textNode('"'),
        ]);

        assert.equal(text, '"</\\000053 TYLE>"');
      });

      it("split across two values", () => {
        // <style>"<{"/st"}{"yle>"}"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("/st")),
          expressionNode(Type.bitstring("yle>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\00002F style>"');
      });

      it("after an empty value", () => {
        // <style>"<{""}{"/style>"}"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          expressionNode(Type.bitstring("/style>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\00002F style>"');
      });

      it("in the slot content of a component", () => {
        // <style>"<<Module68>{"/style>"}</Module68>"</style>
        const text = styleText([
          textNode('"<'),
          slotComponentNode("/style>"),
          textNode('"'),
        ]);

        assert.equal(text, '"<\\00002F style>"');
      });

      it("value not going on with the sequence", () => {
        // <style>"<{"b>"}"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("b>")),
          textNode('"'),
        ]);

        assert.equal(text, '"<b>"');
      });

      it("script tags in the literal text after a comment start", () => {
        // <style>"<!--<script>{"a"}</script>"</style>
        const text = styleText([
          textNode('"<!--<script>'),
          expressionNode(Type.bitstring("a")),
          textNode('</script>"'),
        ]);

        assert.equal(text, '"<!--<script>a</script>"');
      });

      it("value going on with a sequence only a script element guards", () => {
        // <style>"<{"!--"}"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("!--")),
          textNode('"'),
        ]);

        assert.equal(text, '"<!--"');
      });

      it("value sharing only its first chars with the sequence", () => {
        // <style>"</{"strong"}>"</style>
        const text = styleText([
          textNode('"</'),
          expressionNode(Type.bitstring("strong")),
          textNode('>"'),
        ]);

        assert.equal(text, '"</strong>"');
      });

      it("literal text completing the closing style tag after an empty value", () => {
        // <style>"</{""}style>"</style>
        const text = styleText([
          textNode('"</'),
          expressionNode(Type.bitstring("")),
          textNode('style>"'),
        ]);

        assert.equal(text, '"</\\000073 tyle>"');
      });

      it("literal text completing the closing style tag after its name and an empty value", () => {
        // <style>"</style{""}>"</style>
        const text = styleText([
          textNode('"</style'),
          expressionNode(Type.bitstring("")),
          textNode('>"'),
        ]);

        assert.equal(text, '"</style\\00003E "');
      });

      it("literal text not completing the sequence after an empty value", () => {
        // <style>"<{""}span>"</style>
        const text = styleText([
          textNode('"<'),
          expressionNode(Type.bitstring("")),
          textNode('span>"'),
        ]);

        assert.equal(text, '"<span>"');
      });

      it("bare number", () => {
        // <style>@media (width <{600}px)</style>
        const text = styleText([
          textNode("@media (width <"),
          expressionNode(Type.integer(600)),
          textNode("px)"),
        ]);

        assert.equal(text, "@media (width <600px)");
      });
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "JSON script elements" and server-side Renderer "JSON script elements"
  // unit tests consistent.
  describe("JSON script elements", () => {
    const context = Type.map();
    const defaultTarget = Type.bitstring("my_target");
    const parentTagName = "div";
    const slots = Type.keywordList();

    const textNode = (text) =>
      Type.tuple([Type.atom("text"), Type.bitstring(text)]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const attribute = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), Type.list(valueDom)]);

    const jsonTypeAttribute = attribute("type", [textNode("application/json")]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    // The code of a script element, which its key has to hold whole.
    const scriptText = (attrsDom, childrenDom) => {
      const result = render(
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("script"),
          Type.list(attrsDom),
          Type.list(childrenDom),
        ]),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const code = result.data.hologramScript.code;
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.data.key, `__hologramScript__:${code}`);

      return code;
    };

    const jsonScriptText = (childrenDom) =>
      scriptText([jsonTypeAttribute], childrenDom);

    // The text a value contributes to a JSON script element between double quotes.
    const quotedValueText = (value) =>
      jsonScriptText([
        textNode('"'),
        expressionNode(value),
        textNode('"'),
      ]).slice(1, -1);

    describe("quoted value", () => {
      it("backslash char", () => {
        assert.equal(quotedValueText(Type.bitstring("\\")), "\\\\");
      });

      it("double quote char", () => {
        assert.equal(quotedValueText(Type.bitstring('"')), '\\"');
      });

      it("line feed char", () => {
        assert.equal(quotedValueText(Type.bitstring("\n")), "\\n");
      });

      it("carriage return char", () => {
        assert.equal(quotedValueText(Type.bitstring("\r")), "\\r");
      });

      it("tab char", () => {
        assert.equal(quotedValueText(Type.bitstring("\t")), "\\t");
      });

      it("null char", () => {
        assert.equal(quotedValueText(Type.bitstring("\0")), "\\u0000");
      });

      it("other control chars", () => {
        assert.equal(
          quotedValueText(Type.bitstring("\b\f\v\x1F")),
          "\\u0008\\u000C\\u000B\\u001F",
        );
      });

      it("less-than char", () => {
        assert.equal(quotedValueText(Type.bitstring("<")), "\\u003C");
      });

      it("closing script tag", () => {
        assert.equal(
          quotedValueText(Type.bitstring("</script>")),
          "\\u003C/script>",
        );
      });

      it("chars JSON strings can hold travel as themselves", () => {
        assert.equal(
          quotedValueText(Type.bitstring("' ` $ & > / \x7F")),
          "' ` $ & > / \x7F",
        );
      });

      it("non-ASCII text travels as itself", () => {
        assert.equal(quotedValueText(Type.bitstring("全息图")), "全息图");
      });

      it("nil", () => {
        assert.equal(quotedValueText(Type.nil()), "");
      });

      it("integer", () => {
        assert.equal(quotedValueText(Type.integer(123)), "123");
      });

      it("reads back as the value", () => {
        const allAsciiChars = String.fromCharCode(...Array(128).keys());

        // <script type="application/ld+json">\{"a": "{all_ascii_chars}"\}</script>
        const text = scriptText(
          [attribute("type", [textNode("application/ld+json")])],
          [
            textNode('{"a": "'),
            expressionNode(Type.bitstring(allAsciiChars)),
            textNode('"}'),
          ],
        );

        assert.deepStrictEqual(JSON.parse(text), {a: allAsciiChars});
      });
    });

    describe("bare value", () => {
      const bareValueText = (value) => jsonScriptText([expressionNode(value)]);

      // The code of <script type="application/json">\{"a": {value}\}</script>
      const memberText = (value) =>
        jsonScriptText([
          textNode('{"a": '),
          expressionNode(value),
          textNode("}"),
        ]);

      it("document", () => {
        const json =
          '{"a": "b\'s \\"c\\" \\\\ \\n `$` & >", "d": [1, true, null]}';

        // <script type="application/json">{json}</script>
        assert.equal(bareValueText(Type.bitstring(json)), json);
      });

      it("closing script tag", () => {
        assert.equal(
          bareValueText(Type.bitstring('{"a": "</script>"}')),
          '{"a": "\\u003C/script>"}',
        );
      });

      it("opening comment delimiter", () => {
        assert.equal(
          bareValueText(Type.bitstring('{"a": "<!--"}')),
          '{"a": "\\u003C!--"}',
        );
      });

      it("less-than char after an escaped backslash", () => {
        const text = bareValueText(Type.bitstring('"a\\\\<"'));

        assert.equal(text, '"a\\\\\\u003C"');
        assert.equal(JSON.parse(text), "a\\<");
      });

      it("line feed and tab chars", () => {
        assert.equal(
          bareValueText(Type.bitstring('{\n\t"a": 1\n}')),
          '{\n\t"a": 1\n}',
        );
      });

      it("carriage return and line feed chars", () => {
        assert.equal(
          bareValueText(Type.bitstring('{\r\n"a": 1\r\n}')),
          '{\n"a": 1\n}',
        );
      });

      it("lone carriage return chars", () => {
        assert.equal(
          bareValueText(Type.bitstring('{\r"a": 1\r\r}')),
          '{\n"a": 1\n\n}',
        );
      });

      it("non-ASCII text travels as itself", () => {
        assert.equal(bareValueText(Type.bitstring('"全息图"')), '"全息图"');
      });

      it("integer", () => {
        assert.equal(memberText(Type.integer(123)), '{"a": 123}');
      });

      it("float", () => {
        assert.equal(memberText(Type.float(1.23)), '{"a": 1.23}');
      });

      it("boolean", () => {
        assert.equal(memberText(Type.boolean(true)), '{"a": true}');
      });

      it("nil", () => {
        const text = jsonScriptText([
          textNode("["),
          expressionNode(Type.nil()),
          textNode("]"),
        ]);

        assert.equal(text, "[]");
      });

      it("map", () => {
        // The String.Chars protocol, stubbed in these tests, is what raises for a map.
        const stub = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .callsFake(() => Interpreter.raiseArgumentError("my message"));

        try {
          assertBoxedError(
            () => bareValueText(Type.map([[Type.atom("a"), Type.integer(1)]])),
            "ArgumentError",
            "my message",
          );
        } finally {
          stub.restore();
        }
      });

      it("next to quoted values", () => {
        // <script type="application/json">["{"a'\"b"}", {~s'{"c": "d\'<"}'}, "{"e'\"f"}"]</script>
        const text = jsonScriptText([
          textNode('["'),
          expressionNode(Type.bitstring("a'\"b")),
          textNode('", '),
          expressionNode(Type.bitstring('{"c": "d\'<"}')),
          textNode(', "'),
          expressionNode(Type.bitstring("e'\"f")),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\'\\"b", {"c": "d\'\\u003C"}, "e\'\\"f"]');
        assert.deepStrictEqual(JSON.parse(text), [
          "a'\"b",
          {c: "d'<"},
          "e'\"f",
        ]);
      });

      it("holding an unpaired double quote, before a quoted value", () => {
        // Not valid JSON, but it doesn't change how the next value is written.
        const text = jsonScriptText([
          expressionNode(Type.bitstring('"')),
          textNode(', "'),
          expressionNode(Type.bitstring('a"b')),
          textNode('"'),
        ]);

        assert.equal(text, '", "a\\"b"');
      });

      it("reads back as the document", () => {
        const document = {
          a: String.fromCharCode(...Array(128).keys()),
          b: [1, 2.5, true, null, {c: "</script><!--"}],
        };

        const json = JSON.stringify(document, null, 2);

        // <script type="application/ld+json">{json}</script>
        const text = scriptText(
          [attribute("type", [textNode("application/ld+json")])],
          [expressionNode(Type.bitstring(json))],
        );

        assert.notInclude(text, "<");
        assert.deepStrictEqual(JSON.parse(text), document);
      });
    });

    describe("position of a value", () => {
      const componentNode = (moduleName, propsDom, childrenDom = []) =>
        Type.tuple([
          Type.atom("component"),
          Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${moduleName}`),
          Type.list(propsDom),
          Type.list(childrenDom),
        ]);

      // a={%{b: text}}
      const propA = (text) =>
        attribute("a", [
          expressionNode(Type.map([[Type.atom("b"), Type.bitstring(text)]])),
        ]);

      // The code of <{"script"} type="application/json">"..."</{"script"}>, holding the given node
      // between the double quotes.
      const dynamicTagText = (node) =>
        render(
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.bitstring("script")]),
            Type.list([jsonTypeAttribute]),
            Type.list([textNode('"'), node, textNode('"')]),
          ]),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).data.hologramScript.code;

      it("after a value holding a double quote", () => {
        // <script type="application/json">["{"a\"b"}", "{"c\"d"}"]</script>
        const text = jsonScriptText([
          textNode('["'),
          expressionNode(Type.bitstring('a"b')),
          textNode('", "'),
          expressionNode(Type.bitstring('c"d')),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\\"b", "c\\"d"]');
      });

      it("after an escaped double quote in the literal text", () => {
        // <script type="application/json">"a\"{"b'\"c"}"</script>
        const text = jsonScriptText([
          textNode('"a\\"'),
          expressionNode(Type.bitstring("b'\"c")),
          textNode('"'),
        ]);

        assert.equal(text, '"a\\"b\'\\"c"');
      });

      it("after an escaped backslash and a closing double quote in the literal text", () => {
        // <script type="application/json">["a\\", "{"b'c"}"]</script>
        const text = jsonScriptText([
          textNode('["a\\\\", "'),
          expressionNode(Type.bitstring("b'c")),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\\\\", "b\'c"]');
      });

      it("after non-ASCII literal text", () => {
        // <script type="application/json">["全\"息", "图{"a'b"}"]</script>
        const text = jsonScriptText([
          textNode('["全\\"息", "图'),
          expressionNode(Type.bitstring("a'b")),
          textNode('"]'),
        ]);

        assert.equal(text, '["全\\"息", "图a\'b"]');
      });

      it("after a less-than char in the literal text", () => {
        // <script type="application/json">["<{"/script>"}", "</{"script>"}", "<{"!--"}"]</script>
        const text = jsonScriptText([
          textNode('["<'),
          expressionNode(Type.bitstring("/script>")),
          textNode('", "</'),
          expressionNode(Type.bitstring("script>")),
          textNode('", "<'),
          expressionNode(Type.bitstring("!--")),
          textNode('"]'),
        ]);

        assert.equal(
          text,
          '["\\u003C/script>", "\\u003C/script>", "\\u003C!--"]',
        );
      });

      it("after an unpaired backslash in the literal text", () => {
        // The backslash ends the text before a component: "a\<MyComponent />", "{"b'c"}"
        const text = jsonScriptText([
          textNode('["a\\'),
          expressionNode(Type.bitstring('", 1, "')),
          textNode('", "'),
          expressionNode(Type.bitstring("b'c")),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\\\\\\", 1, \\"", "b\'c"]');
        assert.deepStrictEqual(JSON.parse(text), ['a\\", 1, "', "b'c"]);
      });

      it("empty, after an unpaired backslash in the literal text", () => {
        const text = jsonScriptText([
          textNode('["a\\'),
          expressionNode(Type.bitstring("")),
          textNode('", "'),
          expressionNode(Type.bitstring("b'c")),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\\\\", "b\'c"]');
      });

      it("after a value that follows an unpaired backslash", () => {
        const text = jsonScriptText([
          textNode('"a\\'),
          expressionNode(Type.bitstring("b")),
          expressionNode(Type.bitstring('"')),
          textNode('"'),
        ]);

        assert.equal(text, '"a\\\\b\\""');
      });

      it("after a paired backslash in the literal text", () => {
        const text = jsonScriptText([
          textNode('"a\\\\'),
          expressionNode(Type.bitstring('"')),
          textNode('"'),
        ]);

        assert.equal(text, '"a\\\\\\""');
      });

      it("no value, less-than char in the literal text", () => {
        // <script type="application/json">"<b>"</script>
        assert.equal(jsonScriptText([textNode('"<b>"')]), '"\\u003Cb>"');
      });

      it("no value, less-than char after a backslash in the literal text", () => {
        assert.equal(jsonScriptText([textNode('"a\\<b"')]), '"a\\\\\\u003Cb"');
      });

      it("no value, less-than char after a paired backslash in the literal text", () => {
        assert.equal(
          jsonScriptText([textNode('"a\\\\<b"')]),
          '"a\\\\\\u003Cb"',
        );
      });

      it("inside an if block", () => {
        // <script type="application/json">["{%if true}{"a'b"}", "{/if}{"c'd"}"]</script>
        const text = jsonScriptText([
          textNode('["'),
          Type.list([expressionNode(Type.bitstring("a'b")), textNode('", "')]),
          expressionNode(Type.bitstring("c'd")),
          textNode('"]'),
        ]);

        assert.equal(text, '["a\'b", "c\'d"]');
      });

      it("inside loop items", () => {
        const loopItem = (value) =>
          Type.tuple([
            Type.atom("loop_item"),
            Type.tuple([Type.bitstring(value)]),
            Type.list([
              textNode(', "'),
              expressionNode(Type.bitstring(value)),
              textNode('"'),
            ]),
          ]);

        // <script type="application/json">[0{%for x <- ["a'\"", "b'"]}, "{x}"{/for}]</script>
        const text = jsonScriptText([
          textNode("[0"),
          Type.list([loopItem("a'\""), loopItem("b'")]),
          textNode("]"),
        ]);

        assert.equal(text, '[0, "a\'\\"", "b\'"]');
      });

      it("in the template of a component", () => {
        // <{"script"} type="application/json">"<Module123 a={%{b: "'</script>"}} />"</{"script"}>
        const node = componentNode("Module123", [propA("'</script>")]);

        assert.equal(dynamicTagText(node), '"a_b = \'\\u003C/script>"');
      });

      it("in the template of a stateful component", () => {
        // <{"script"} type="application/json">"<Module123 cid="my_component" a={%{b: "'"}} />"</{"script"}>
        const cid = Type.bitstring("my_component");

        initComponentRegistryEntry(
          cid,
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module123"),
        );

        const node = componentNode("Module123", [
          attribute("cid", [textNode("my_component")]),
          propA("'"),
        ]);

        assert.equal(dynamicTagText(node), '"a_b = \'"');
      });

      it("in the slot content of a component", () => {
        // <{"script"} type="application/json">"<Module8>{"'"}</Module8>"</{"script"}>
        const node = componentNode(
          "Module8",
          [],
          [expressionNode(Type.bitstring("'"))],
        );

        assert.equal(dynamicTagText(node), '"abc\'xyz"');
      });
    });

    describe("type", () => {
      // Whether a script element with the given attributes is taken for one holding JSON. Its value is
      // quoted, and a single quote travels as itself only in a JSON string.
      const isJsonScript = (attrsDom) => {
        const text = scriptText(attrsDom, [
          textNode('"'),
          expressionNode(Type.bitstring("'")),
          textNode('"'),
        ]);

        assert.include(['"\'"', '"\\\'"'], text);

        return text === '"\'"';
      };

      const typeAttribute = (type, name = "type") =>
        attribute(name, [textNode(type)]);

      for (const [name, type] of [
        ["application/json", "application/json"],
        ["application/ld+json", "application/ld+json"],
        ["importmap", "importmap"],
        ["speculationrules", "speculationrules"],
        ["text/json", "text/json"],
        ["uppercase", "APPLICATION/LD+JSON"],
        ["with parameters", "application/json ; charset=utf-8; a=b"],
        [
          "with surrounding ASCII whitespace",
          " \t\n\f\rapplication/json\r\f\n\t ",
        ],
      ]) {
        it(name, () => {
          assert.isTrue(isJsonScript([typeAttribute(type)]));
        });
      }

      for (const [name, type] of [
        ["with surrounding non-ASCII whitespace", "\xA0application/json\xA0"],
        ["empty", ""],
        ["text/javascript", "text/javascript"],
        [
          "text/javascript, with a parameter ending with +json",
          "text/javascript;a=b+json",
        ],
        ["module", "module"],
        ["text/plain", "text/plain"],
        ["text/babel", "text/babel"],
      ]) {
        it(name, () => {
          assert.isFalse(isJsonScript([typeAttribute(type)]));
        });
      }

      it("from an expression", () => {
        const attrDom = attribute("type", [
          expressionNode(Type.bitstring("application/json")),
        ]);

        assert.isTrue(isJsonScript([attrDom]));
      });

      it("from text and an expression", () => {
        const attrDom = attribute("type", [
          textNode("application/"),
          expressionNode(Type.bitstring("json")),
        ]);

        assert.isTrue(isJsonScript([attrDom]));
      });

      it("from a spread", () => {
        const spread = Type.tuple([
          Type.atom("spread"),
          Type.tuple([
            Type.map([[Type.atom("type"), Type.bitstring("application/json")]]),
          ]),
        ]);

        assert.isTrue(isJsonScript([spread]));
      });

      it("two JSON types", () => {
        assert.isTrue(
          isJsonScript([
            typeAttribute("application/json"),
            typeAttribute("importmap"),
          ]),
        );
      });

      it("JavaScript type before a JSON type", () => {
        assert.isFalse(
          isJsonScript([
            typeAttribute("text/javascript"),
            typeAttribute("application/json"),
          ]),
        );
      });

      it("JavaScript type after a JSON type", () => {
        assert.isFalse(
          isJsonScript([
            typeAttribute("application/json"),
            typeAttribute("text/javascript"),
          ]),
        );
      });

      it("nil", () => {
        assert.isFalse(
          isJsonScript([attribute("type", [expressionNode(Type.nil())])]),
        );
      });

      it("false", () => {
        assert.isFalse(
          isJsonScript([
            attribute("type", [expressionNode(Type.boolean(false))]),
          ]),
        );
      });

      it("nil next to a JSON type", () => {
        assert.isTrue(
          isJsonScript([
            typeAttribute("application/json"),
            attribute("type", [expressionNode(Type.nil())]),
          ]),
        );
      });

      it("none", () => {
        assert.isFalse(isJsonScript([]));
      });

      it("none, with another attribute", () => {
        assert.isFalse(isJsonScript([typeAttribute("application/json", "id")]));
      });

      it("valueless", () => {
        assert.isFalse(isJsonScript([attribute("type", [])]));
      });

      it("JSON type on an element other than script", () => {
        // <style type="application/json">"{"'"}"</style>
        const result = render(
          Type.tuple([
            Type.atom("element"),
            Type.bitstring("style"),
            Type.list([jsonTypeAttribute]),
            Type.list([
              textNode('"'),
              expressionNode(Type.bitstring("'")),
              textNode('"'),
            ]),
          ]),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(result.children[0].text, '"\\\'"');
      });
    });

    describe("values standing for markup", () => {
      it("trusted HTML", () => {
        // <script type="application/json">"{trust_html("x")}"</script>
        const trustedHtml = Type.struct("Hologram.Template.TrustedHTML", [
          [Type.atom("html"), Type.bitstring("x")],
        ]);

        assertBoxedError(
          () =>
            jsonScriptText([
              textNode('"'),
              expressionNode(trustedHtml),
              textNode('"'),
            ]),
          "ArgumentError",
          "trusted HTML can't be interpolated inside a <script> element, whose content the browser reads as text",
        );
      });

      it("Phoenix.HTML safe tuple", () => {
        // <script type="application/json">"{Phoenix.HTML.raw("x")}"</script>
        const safeTuple = Type.tuple([Type.atom("safe"), Type.bitstring("x")]);

        assertBoxedError(
          () =>
            jsonScriptText([
              textNode('"'),
              expressionNode(safeTuple),
              textNode('"'),
            ]),
          "ArgumentError",
          "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead",
        );
      });
    });
  });

  describe("binaries that aren't valid UTF-8", () => {
    const bytes = (...values) => Bitstring.fromBytes(values);

    const textNode = (value) =>
      Type.tuple([
        Type.atom("text"),
        typeof value === "string" ? Type.bitstring(value) : value,
      ]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const attribute = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), Type.list(valueDom)]);

    const elementWith = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const dynamicTag = (value, childrenDom) =>
      Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([value]),
        Type.list(),
        Type.list(childrenDom),
      ]);

    const spread = (key, value) =>
      Type.tuple([Type.atom("spread"), Type.tuple([Type.map([[key, value]])])]);

    const trustedHtml = (html) =>
      Type.struct("Hologram.Template.TrustedHTML", [[Type.atom("html"), html]]);

    const component = (moduleName, propsDom) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${moduleName}`),
        Type.list(propsDom),
        Type.list(),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    // The text of an element holding a single text node.
    const elementText = (tagName, childrenDom, attrsDom = []) => {
      const {children} = render(elementWith(tagName, attrsDom, childrenDom));
      assert.equal(children.length, 1);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return children[0].text;
    };

    const scriptCode = (childrenDom, attrsDom = []) =>
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      render(elementWith("script", attrsDom, childrenDom)).data.hologramScript
        .code;

    const attrsOf = (tagName, attrsDom) =>
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      render(elementWith(tagName, attrsDom, [])).data.attrs;

    const jsonTypeAttribute = attribute("type", [textNode("application/json")]);

    it("element content", () => {
      // <div>{<<0xFF>>}</div>
      assert.equal(elementText("div", [expressionNode(bytes(0xff))]), "\uFFFD");
    });

    it("element content, between texts", () => {
      // <div>a{<<0xFF>>}b</div>
      assert.equal(
        elementText("div", [
          textNode("a"),
          expressionNode(bytes(0xff)),
          textNode("b"),
        ]),
        "a\uFFFDb",
      );
    });

    it("text node", () => {
      assert.equal(
        elementText("div", [textNode(bytes(99, 97, 102, 0xc3))]),
        "caf\uFFFD",
      );
    });

    it("text node of an evaluated tree", () => {
      const tree = Type.list([
        Type.tuple([
          Type.atom("tree_element"),
          Type.bitstring("div"),
          Type.list(),
          Type.list([textNode(bytes(97, 0xc3)), textNode(bytes(0xa9, 0xff))]),
        ]),
      ]);

      const div = Renderer.renderTree(tree).children[0].children[0];

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(div.children[0].text, "aé\uFFFD");
    });

    it("attribute", () => {
      // <div title={<<0xFF>>}></div>
      const attrsDom = [attribute("title", [expressionNode(bytes(0xff))])];

      assert.deepStrictEqual(attrsOf("div", attrsDom), {title: "\uFFFD"});
    });

    it("attribute with text around the value", () => {
      // <div title="a{<<0xFF>>}b"></div>
      const attrsDom = [
        attribute("title", [
          textNode("a"),
          expressionNode(bytes(0xff)),
          textNode("b"),
        ]),
      ];

      assert.deepStrictEqual(attrsOf("div", attrsDom), {title: "a\uFFFDb"});
    });

    it("attribute, character split over two values", () => {
      // <div title="{<<0xC3>>}{<<0xA9>>}"></div>
      const attrsDom = [
        attribute("title", [
          expressionNode(bytes(0xc3)),
          expressionNode(bytes(0xa9)),
        ]),
      ];

      assert.deepStrictEqual(attrsOf("div", attrsDom), {title: "é"});
    });

    it("spread attribute name", () => {
      // <div {...%{<<97, 0xFF>> => "x"}}></div>
      const attrsDom = [spread(bytes(97, 0xff), Type.bitstring("x"))];

      assert.deepStrictEqual(attrsOf("div", attrsDom), {"a\uFFFD": "x"});
    });

    it("input value", () => {
      // <input type="text" value={<<97, 0xFF>>} />
      const result = render(
        elementWith(
          "input",
          [
            attribute("type", [textNode("text")]),
            attribute("value", [expressionNode(bytes(97, 0xff))]),
          ],
          [],
        ),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.data.hologramFormInputValue, "a\uFFFD");
    });

    it("dynamic tag name", () => {
      // <{<<97, 0xFF>>}></{<<97, 0xFF>>}>
      assert.equal(render(dynamicTag(bytes(97, 0xff), [])).sel, "a\uFFFD");
    });

    it("line break dropped before an invalid text node's bytes", () => {
      // <{"textarea"}>\n<<0xC3>>{<<0xA9>>}</{"textarea"}>
      for (const lineBreak of [[10], [13, 10], [13]]) {
        const {children} = render(
          dynamicTag(Type.bitstring("textarea"), [
            textNode(bytes(...lineBreak, 0xc3)),
            expressionNode(bytes(0xa9)),
          ]),
        );

        assert.equal(children.length, 1);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(children[0].text, "é");
      }
    });

    it("invalid text node with no line break to drop", () => {
      // <{"textarea"}><<0xC3>>{<<0xA9>>}</{"textarea"}>
      const {children} = render(
        dynamicTag(Type.bitstring("textarea"), [
          textNode(bytes(0xc3)),
          expressionNode(bytes(0xa9)),
        ]),
      );

      assert.equal(children.length, 1);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(children[0].text, "é");
    });

    it("script", () => {
      // <script>"a{<<0xFF>>}b"</script>
      const code = scriptCode([
        textNode('"a'),
        expressionNode(bytes(0xff)),
        textNode('b"'),
      ]);

      assert.equal(code, '"a\uFFFDb"');
    });

    it("JSON script", () => {
      // <script type="application/json">"a{<<0xFF>>}b"</script>
      const code = scriptCode(
        [textNode('"a'), expressionNode(bytes(0xff)), textNode('b"')],
        [jsonTypeAttribute],
      );

      assert.equal(code, '"a\uFFFDb"');
    });

    it("style", () => {
      // <style>a::before { content: "{<<0xFF>>}"; }</style>
      const text = elementText("style", [
        textNode('a::before { content: "'),
        expressionNode(bytes(0xff)),
        textNode('"; }'),
      ]);

      assert.equal(text, 'a::before { content: "\uFFFD"; }');
    });

    it("noscript", () => {
      // <noscript>{<<0xFF>>}<a title={<<0xFF>>}>{<<0xFF>>}</a><style>{<<0xFF>>}</style></noscript>
      const text = elementText("noscript", [
        expressionNode(bytes(0xff)),
        elementWith(
          "a",
          [attribute("title", [expressionNode(bytes(0xff))])],
          [expressionNode(bytes(0xff))],
        ),
        elementWith("style", [], [textNode(bytes(0xff))]),
      ]);

      assert.equal(
        text,
        '\uFFFD<a title="\uFFFD">\uFFFD</a><style>\uFFFD</style>',
      );
    });

    it("trusted HTML", () => {
      // {trust_html(<<97, 0xFF>>)}
      assert.deepStrictEqual(
        render(expressionNode(trustedHtml(bytes(97, 0xff)))),
        Vdom.trustedHtmlVnode("a\uFFFD", null),
      );
    });

    it("trusted HTML whose nesting is checked", () => {
      // <p>{trust_html(<<"<div>", 0xFF>>)}</p>
      const html = bytes(60, 100, 105, 118, 62, 0xff);
      const node = element("p", [expressionNode(trustedHtml(html))]);

      assertBoxedError(
        () =>
          Renderer.renderDom(
            node,
            context,
            slots,
            defaultTarget,
            parentTagName,
            null,
            null,
            null,
            [],
          ),
        "Hologram.MisuseError",
        "<div> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("trusted HTML node of an evaluated tree", () => {
      const node = Type.tuple([Type.atom("trusted_html"), bytes(97, 0xff)]);

      assert.deepStrictEqual(
        render(node),
        Vdom.trustedHtmlVnode("a\uFFFD", null),
      );
    });

    it("component prop made of several parts gets the bytes", () => {
      // <Module64 my_prop="a{<<0xFF>>}b" />
      const stub = sinon
        .stub(globalThis.Elixir_Kernel, "inspect/1")
        .callsFake((_term) => Type.bitstring("dummy"));

      try {
        render(
          component("Module64", [
            attribute("my_prop", [
              textNode("a"),
              expressionNode(bytes(0xff)),
              textNode("b"),
            ]),
          ]),
        );

        assertBoxedStrictEqual(stub.firstCall.args[0], bytes(97, 0xff, 98));
      } finally {
        stub.restore();
      }
    });

    it("undeclared spread prop name", () => {
      // <Module16 {...%{<<0xFF>> => "x"}} />
      assert.deepStrictEqual(
        render(
          component("Module16", [spread(bytes(0xff), Type.bitstring("x"))]),
        ),
        ["component vars = %{__hologram_vars__: true}"],
      );
    });

    describe("character split over two values", () => {
      const firstHalf = expressionNode(bytes(0xc3));
      const secondHalf = expressionNode(bytes(0xa9));

      it("neighbouring expressions", () => {
        // <div>{<<0xC3>>}{<<0xA9>>}</div>
        assert.equal(elementText("div", [firstHalf, secondHalf]), "é");
      });

      it("two iterations of a loop", () => {
        // <div>{%for x <- [<<0xC3>>, <<0xA9>>]}{x}{/for}</div>
        const loop = Type.list([
          Type.list([firstHalf]),
          Type.list([secondHalf]),
        ]);

        assert.equal(elementText("div", [loop]), "é");
      });

      it("comment", () => {
        // <!--{<<0xC3>>}{<<0xA9>>}-->
        const node = Type.tuple([
          Type.atom("public_comment"),
          Type.list([firstHalf, secondHalf]),
        ]);

        assert.deepStrictEqual(render(node), vnode("!", "é"));
      });

      it("script", () => {
        // <script>"{<<0xC3>>}{<<0xA9>>}"</script>
        const code = scriptCode([
          textNode('"'),
          firstHalf,
          secondHalf,
          textNode('"'),
        ]);

        assert.equal(code, '"é"');
      });

      it("JSON script", () => {
        // <script type="application/json">"{<<0xC3>>}{<<0xA9>>}"</script>
        const code = scriptCode(
          [textNode('"'), firstHalf, secondHalf, textNode('"')],
          [jsonTypeAttribute],
        );

        assert.equal(code, '"é"');
      });

      it("style", () => {
        // <style>a::before { content: "{<<0xC3>>}{<<0xA9>>}"; }</style>
        const text = elementText("style", [
          textNode('a::before { content: "'),
          firstHalf,
          secondHalf,
          textNode('"; }'),
        ]);

        assert.equal(text, 'a::before { content: "é"; }');
      });

      it("noscript", () => {
        // <noscript>{<<0xC3>>}{<<0xA9>>}<b>{<<0xC3>>}{<<0xA9>>}</b></noscript>
        const text = elementText("noscript", [
          firstHalf,
          secondHalf,
          element("b", [firstHalf, secondHalf]),
        ]);

        assert.equal(text, "é<b>é</b>");
      });

      it("halves that don't fit together", () => {
        // <div>{<<0xE2, 0x82>>}{<<0xC3>>}</div>
        assert.equal(
          elementText("div", [expressionNode(bytes(0xe2, 0x82)), firstHalf]),
          "\uFFFD\uFFFD",
        );
      });

      it("valid emoji next to an invalid byte", () => {
        // <div>{"😀"}{<<0xFF>>}{"😀"}</div>
        const emoji = expressionNode(Type.bitstring("😀"));

        assert.equal(
          elementText("div", [emoji, expressionNode(bytes(0xff)), emoji]),
          "😀\uFFFD😀",
        );
      });
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "HTML nesting" and server-side Renderer "HTML nesting" unit tests
  // consistent.
  describe("HTML nesting", () => {
    const alias = (name) =>
      Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${name}`);

    const componentNode = (name, propsDom = []) =>
      Type.tuple([
        Type.atom("component"),
        alias(name),
        Type.list(propsDom),
        Type.list(),
      ]);

    const elementWith = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const textAttribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);

    const trustedHtml = (html) =>
      Type.struct("Hologram.Template.TrustedHTML", [
        [Type.atom("html"), Type.bitstring(html)],
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    it("an element a component renders into an element another template wrote", () => {
      // <Module141 />, where Module141 is <p><Module134 /></p> and Module134 is <div>card</div>
      assertBoxedError(
        () => render(componentNode("Module141")),
        "Hologram.MisuseError",
        "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module134 can't be inside the <p> rendered by Hologram.Test.Fixtures.Template.Renderer.Module141, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("an HTML comment inside an element the browser reads as text", () => {
      // <textarea><!-- a --></textarea>
      const node = elementWith(
        "textarea",
        [],
        [
          Type.tuple([
            Type.atom("public_comment"),
            Type.list([Type.tuple([Type.atom("text"), Type.bitstring(" a ")])]),
          ]),
        ],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "an HTML comment rendered by a template can't be inside the <textarea> rendered by a template, since the browser's HTML parser reads it as text",
      );
    });

    it("an HTML comment inside an element the browser keeps comments in", () => {
      // <div><!-- a --></div>
      const node = elementWith(
        "div",
        [],
        [
          Type.tuple([
            Type.atom("public_comment"),
            Type.list([Type.tuple([Type.atom("text"), Type.bitstring(" a ")])]),
          ]),
        ],
      );

      assert.doesNotThrow(() => render(node));
    });

    it("text a component renders into an element another template wrote", () => {
      // <Module140 />, where Module140 is <table><Module135 /></table> and Module135 is abc
      assertBoxedError(
        () => render(componentNode("Module140")),
        "Hologram.MisuseError",
        "text rendered by Hologram.Test.Fixtures.Template.Renderer.Module135 can't be directly inside the <table> rendered by Hologram.Test.Fixtures.Template.Renderer.Module140, since the browser's HTML parser moves the text out of the <table>",
      );
    });

    it("slot content placed into an element the component wrote", () => {
      // <Module139 />, where Module139 is <Module136><div>card</div></Module136> and Module136 is
      // <p><slot /></p>
      assertBoxedError(
        () => render(componentNode("Module139")),
        "Hologram.MisuseError",
        "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module139 can't be inside the <p> rendered by Hologram.Test.Fixtures.Template.Renderer.Module136, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("an element a stateful component renders into an element another template wrote", () => {
      // <p><Module134 cid="component_134" /></p>
      const componentCid = Type.bitstring("component_134");

      ComponentRegistry.putEntry(
        componentCid,
        componentRegistryEntryFixture({module: alias("Module134")}),
      );

      const node = element("p", [
        componentNode("Module134", [textAttribute("cid", "component_134")]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<div> rendered by Hologram.Test.Fixtures.Template.Renderer.Module134 can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("an interpolated value giving text directly inside a table", () => {
      // <table>{"abc"}</table>
      const node = element("table", [expressionNode(Type.bitstring("abc"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "text rendered by a template can't be directly inside the <table> rendered by a template, since the browser's HTML parser moves the text out of the <table>",
      );
    });

    it("a noscript a component renders into a noscript another template wrote", () => {
      // <noscript><Module214 /></noscript>, where Module214 is <noscript>b</noscript>
      assertBoxedError(
        () => render(element("noscript", [componentNode("Module214")])),
        "Hologram.MisuseError",
        "<noscript> rendered by Hologram.Test.Fixtures.Template.Renderer.Module214 can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag",
      );
    });

    it("a noscript in SVG a component renders into a noscript another template wrote", () => {
      // <noscript><svg><Module214 /></svg></noscript>, where Module214 is <noscript>b</noscript>
      assertBoxedError(
        () =>
          render(
            element("noscript", [element("svg", [componentNode("Module214")])]),
          ),
        "Hologram.MisuseError",
        "<noscript> rendered by Hologram.Test.Fixtures.Template.Renderer.Module214 can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the outer <noscript> at the inner one's end tag",
      );
    });

    it("noscripts next to each other render", () => {
      // <div><Module214 /><Module214 /></div>
      const result = render(
        element("div", [
          componentNode("Module214"),
          componentNode("Module214"),
        ]),
      );

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {}, on: {}}, [
          vnode("noscript", {attrs: {}, on: {}}, ["b"]),
          vnode("noscript", {attrs: {}, on: {}}, ["b"]),
        ]),
      );
    });

    it("a value in a script completing the end tag of a noscript around it", () => {
      // <noscript><div><script>a = "<{"/noscript>"}"</script></div></noscript>
      const node = element("noscript", [
        element("div", [
          element("script", [
            Type.tuple([Type.atom("text"), Type.bitstring('a = "<')]),
            expressionNode(Type.bitstring("/noscript>")),
            Type.tuple([Type.atom("text"), Type.bitstring('"')]),
          ]),
        ]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "\"</noscript\" in a <script> rendered by a template can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the <noscript> there",
      );
    });

    it("the end tag of a noscript in a style inside it", () => {
      // <noscript><style>a::after { content: "</noscript>" }</style></noscript>
      const node = element("noscript", [
        element("style", [
          Type.tuple([
            Type.atom("text"),
            Type.bitstring('a::after { content: "</noscript>" }'),
          ]),
        ]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "\"</noscript\" in a <style> rendered by a template can't be inside the <noscript> rendered by a template, since the browser's HTML parser ends the <noscript> there",
      );
    });

    it("the end tag of a noscript in a script in SVG inside it renders", () => {
      // <noscript><svg><script>a = "</noscript>"</script></svg></noscript>
      const node = element("noscript", [
        element("svg", [
          element("script", [
            Type.tuple([
              Type.atom("text"),
              Type.bitstring('a = "</noscript>"'),
            ]),
          ]),
        ]),
      ]);

      assert.doesNotThrow(() => render(node));
    });

    it("an element no ancestor is known for that the browser never closes", () => {
      // <plaintext></plaintext>
      assertBoxedError(
        () => render(element("plaintext")),
        "Hologram.MisuseError",
        "<plaintext> rendered by a template can't be used, since the browser's HTML parser never closes it, so the rest of the page turns into text",
      );
    });

    it("a valid composition renders", () => {
      // <div><Module134 /></div>
      const result = render(element("div", [componentNode("Module134")]));

      assert.deepStrictEqual(
        result,
        vnode("div", {attrs: {}, on: {}}, [
          vnode("div", {attrs: {}, on: {}}, ["card"]),
        ]),
      );
    });

    it("whitespace an interpolated value gives directly inside a table renders", () => {
      // <table>{" "}</table>
      const result = render(
        element("table", [expressionNode(Type.bitstring(" "))]),
      );

      assert.deepStrictEqual(
        result,
        vnode("table", {attrs: {}, on: {}}, [" "]),
      );
    });

    it("the content of a public comment isn't checked", () => {
      // <table><!-- abc --></table>
      const node = element("table", [
        Type.tuple([
          Type.atom("public_comment"),
          Type.list([Type.tuple([Type.atom("text"), Type.bitstring(" abc ")])]),
        ]),
      ]);

      assert.deepStrictEqual(
        render(node),
        vnode("table", {attrs: {}, on: {}}, [vnode("!", " abc ")]),
      );
    });

    it("an attribute whose value isn't valid UTF-8 counts", () => {
      // <svg><font color={<<255>>}></font></svg>
      const node = element("svg", [
        elementWith(
          "font",
          [
            Type.tuple([
              Type.bitstring("color"),
              Type.list([expressionNode(Bitstring.fromBytes([255]))]),
            ]),
          ],
          [],
        ),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<font> rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
      );
    });

    it("the children of a hologram-fill marker aren't checked", () => {
      // <p><hologram-fill name="boot_data"><div></div></hologram-fill></p>
      const node = element("p", [
        elementWith(
          "hologram-fill",
          [textAttribute("name", "boot_data")],
          [element("div")],
        ),
      ]);

      const result = render(node);

      assert.equal(result.children[0].sel, "hologram-fill");
      assert.equal(result.children[0].children[0].sel, "div");
    });

    it("an element in trusted HTML placed into an element a template wrote", () => {
      // <p>{trust_html("<div>a</div>")}</p>
      const node = element("p", [expressionNode(trustedHtml("<div>a</div>"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<div> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("trusted HTML in a JSON script isn't parsed before the script refuses it", () => {
      // <div><script type="application/json">{trust_html("<b>a</b>")}</script></div>
      const node = element("div", [
        elementWith(
          "script",
          [textAttribute("type", "application/json")],
          [expressionNode(trustedHtml("<b>a</b>"))],
        ),
      ]);

      Vdom.trustedHtmlParseCache.clear();

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <script> element, whose content the browser reads as text",
      );

      assert.equal(Vdom.trustedHtmlParseCache.size, 0);
    });

    it("trusted HTML a component renders into an element another template wrote", () => {
      // <p><Module133 body={trust_html("<div>a</div>")} /></p>, where Module133 is {@body}
      const node = element("p", [
        componentNode("Module133", [
          Type.tuple([
            Type.bitstring("body"),
            Type.list([expressionNode(trustedHtml("<div>a</div>"))]),
          ]),
        ]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<div> in trusted HTML rendered by Hologram.Test.Fixtures.Template.Renderer.Module133 can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("a stray paragraph end tag in trusted HTML placed into a paragraph", () => {
      // <p>{trust_html("a</p>b")}</p>
      const node = element("p", [expressionNode(trustedHtml("a</p>b"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<p> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("an element deeper in trusted HTML that closes an element a template wrote", () => {
      // <p>{trust_html("<b><div>a</div></b>")}</p>
      const node = element("p", [
        expressionNode(trustedHtml("<b><div>a</div></b>")),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<div> in trusted HTML rendered by a template can't be inside the <p> rendered by a template, since the browser's HTML parser closes the <p> before it",
      );
    });

    it("an element in a form in trusted HTML, whose fields hide the form's properties", () => {
      const form = document.createElement("form");

      form.innerHTML =
        '<input name="attributes"><input name="childNodes"><input name="localName"><input name="nodeType"><a>b</a>';

      hideFormProperties(form);

      const stub = sinon
        .stub(Vdom, "parsedTrustedHtmlForAncestor")
        .returns([form]);

      try {
        // <a>{trust_html(form.outerHTML)}</a>
        const node = element("a", [
          expressionNode(trustedHtml(form.outerHTML)),
        ]);

        assertBoxedError(
          () => render(node),
          "Hologram.MisuseError",
          "<a> in trusted HTML rendered by a template can't be inside the <a> rendered by a template, since the browser's HTML parser closes the <a> before it",
        );
      } finally {
        stub.restore();
      }
    });

    it("a form in trusted HTML placed directly into a form", () => {
      // <form>{trust_html("<form><span>a</span></form>")}</form>
      const node = element("form", [
        expressionNode(trustedHtml("<form><span>a</span></form>")),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<form> in trusted HTML rendered by a template can't be inside the <form> rendered by a template, since the browser's HTML parser drops the inner <form> start tag",
      );
    });

    it("a form in trusted HTML placed into a table inside a form", () => {
      // <form><table>{trust_html("<form></form>")}</table></form>
      const node = element("form", [
        element("table", [expressionNode(trustedHtml("<form></form>"))]),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<form> in trusted HTML rendered by a template can't be inside the <form> rendered by a template, since the browser's HTML parser drops the inner <form> start tag",
      );
    });

    it("a select in trusted HTML placed directly into a select", () => {
      // <select>{trust_html("<select><option>a</option></select>")}</select>
      const node = element("select", [
        expressionNode(trustedHtml("<select><option>a</option></select>")),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<select> in trusted HTML rendered by a template can't be inside the <select> rendered by a template, since the browser's HTML parser ends the <select> at it and drops the inner one",
      );
    });

    it("an input in trusted HTML placed directly into a select", () => {
      // <select>{trust_html("<input>")}</select>
      const node = element("select", [expressionNode(trustedHtml("<input>"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<input> in trusted HTML rendered by a template can't be inside the <select> rendered by a template, since the browser's HTML parser closes the <select> before it",
      );
    });

    it("options in trusted HTML placed into a select render", () => {
      // <select>{trust_html("<option>a</option><option>b</option>")}</select>
      const result = render(
        element("select", [
          expressionNode(trustedHtml("<option>a</option><option>b</option>")),
        ]),
      );

      assert.equal(result.children.length, 1);
    });

    it("a form in trusted HTML placed into a div renders", () => {
      // <div>{trust_html("<form><span>a</span></form>")}</div>
      const result = render(
        element("div", [
          expressionNode(trustedHtml("<form><span>a</span></form>")),
        ]),
      );

      assert.equal(result.children.length, 1);
    });

    it("table rows in trusted HTML placed directly into a table render", () => {
      // <table>{trust_html("<tr><td>a</td></tr>")}</table>
      const html = "<tr><td>a</td></tr>";
      const result = render(
        element("table", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("a hidden input starting trusted HTML rows placed into a tbody renders", () => {
      // <tbody>{trust_html(~s(<input type="hidden"><tr><td>a</td></tr>))}</tbody>
      const html = '<input type="hidden"><tr><td>a</td></tr>';
      const result = render(
        element("tbody", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("trusted HTML rows starting with a stray tbody end tag placed into a tbody render", () => {
      // <tbody>{trust_html("</tbody><tr><td>a</td></tr>")}</tbody>
      const html = "</tbody><tr><td>a</td></tr>";
      const result = render(
        element("tbody", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("trusted HTML starting with a stray svg end tag placed into an SVG element renders", () => {
      // <svg>{trust_html("</svg><foreignObject><p>a</p></foreignObject>")}</svg>
      const html = "</svg><foreignObject><p>a</p></foreignObject>";
      const result = render(
        element("svg", [expressionNode(trustedHtml(html))]),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(result.children[0].data.hologramHtml, {
        html,
        module: null,
      });
    });

    it("a problem inside trusted HTML itself isn't raised", () => {
      // <div>{trust_html("<table><form></form></table>")}</div>
      const html = "<table><form></form></table>";
      const result = render(
        element("div", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("text in trusted HTML placed directly into a table", () => {
      // <table>{trust_html("abc")}</table>
      const node = element("table", [expressionNode(trustedHtml("abc"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "text in trusted HTML rendered by a template can't be directly inside the <table> rendered by a template, since the browser's HTML parser moves the text out of the <table>",
      );
    });

    it("an HTML element in trusted HTML placed into an SVG element", () => {
      // <svg>{trust_html("<p>a</p>")}</svg>
      const node = element("svg", [expressionNode(trustedHtml("<p>a</p>"))]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<p> in trusted HTML rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
      );
    });

    it("an HTML element in trusted HTML that breaks out of the SVG it starts with", () => {
      // <svg>{trust_html("<g></g><p>a</p>")}</svg>
      const node = element("svg", [
        expressionNode(trustedHtml("<g></g><p>a</p>")),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "<p> in trusted HTML rendered by a template can't be inside the <svg> rendered by a template, since the browser's HTML parser ends the <svg> before it",
      );
    });

    it("inline content in trusted HTML placed into a paragraph renders", () => {
      // <p>{trust_html("<b>a</b> b")}</p>
      const result = render(
        element("p", [expressionNode(trustedHtml("<b>a</b> b"))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode("<b>a</b> b", null),
      ]);
    });

    it("an element deeper in trusted HTML that a cell keeps renders", () => {
      // <table>{trust_html("<tbody><tr><td><div>a</div></td></tr></tbody>")}</table>
      const html = "<tbody><tr><td><div>a</div></td></tr></tbody>";
      const result = render(
        element("table", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("the nodes trusted HTML drops aren't checked", () => {
      // <table>{trust_html("<script>a</script><!-- b -->")}</table>
      const html = "<script>a</script><!-- b -->";
      const result = render(
        element("table", [expressionNode(trustedHtml(html))]),
      );

      assert.deepStrictEqual(result.children, [
        Vdom.trustedHtmlVnode(html, null),
      ]);
    });

    it("trusted HTML with no known parent isn't checked", () => {
      // {trust_html("<tr><td>a</td></tr>")}
      const result = render(expressionNode(trustedHtml("<tr><td>a</td></tr>")));

      assert.deepStrictEqual(
        result,
        Vdom.trustedHtmlVnode("<tr><td>a</td></tr>", null),
      );
    });

    it("a hologram-fill marker isn't checked", () => {
      // <table><hologram-fill name="boot_data" /></table>
      const node = element("table", [
        elementWith("hologram-fill", [textAttribute("name", "boot_data")], []),
      ]);

      const result = render(node);

      assert.equal(result.children[0].sel, "hologram-fill");
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "name spelling" and server-side Renderer "name spelling" unit tests
  // consistent.
  describe("name spelling", () => {
    const componentNode = (name, childrenDom = []) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${name}`),
        Type.list(),
        Type.list(childrenDom),
      ]);

    const elementWith = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const spread = (value) =>
      Type.tuple([Type.atom("spread"), Type.tuple([value])]);

    const textAttribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    it("spread key with uppercase chars", () => {
      // <div {...%{tabIndex: 1}}></div>
      const node = elementWith(
        "div",
        [spread(Type.map([[Type.atom("tabIndex"), Type.integer(1)]]))],
        [],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the tabIndex attribute on the <div> rendered by a template has to be written tabindex in HTML",
      );
    });

    it("spread key spelled the way the parser spells it in SVG, inside SVG", () => {
      // <svg {...%{viewBox: "0 0 1 1"}}></svg>
      const node = elementWith(
        "svg",
        [spread(Type.map([[Type.atom("viewBox"), Type.bitstring("0 0 1 1")]]))],
        [],
      );

      assert.deepStrictEqual(
        render(node),
        vnode("svg", {attrs: {viewBox: "0 0 1 1"}, on: {}}, []),
      );
    });

    it("attribute name that lost its case, on a component's top-level element inside SVG", () => {
      // <div><svg><Module144 /></svg></div>, where Module144 is <path viewbox="0 0 1 1" />
      const node = elementWith(
        "div",
        [],
        [elementWith("svg", [], [componentNode("Module144")])],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the viewbox attribute on the <path> rendered by Hologram.Test.Fixtures.Template.Renderer.Module144 has to be written viewBox in SVG",
      );
    });

    it("attribute name spelled the way the parser spells it, on a component's top-level element inside SVG", () => {
      // <div><svg><Module145 /></svg></div>, where Module145 is <path viewBox="0 0 1 1" />
      const node = elementWith(
        "div",
        [],
        [elementWith("svg", [], [componentNode("Module145")])],
      );

      assert.deepStrictEqual(
        render(node),
        vnode("div", {attrs: {}, on: {}}, [
          vnode("svg", {attrs: {}, on: {}}, [
            vnode("path", {attrs: {viewBox: "0 0 1 1"}, on: {}}, []),
          ]),
        ]),
      );
    });

    it("attribute name spelled the way the parser spells it in SVG, on a component's top-level element outside SVG", () => {
      // <div><Module145 /></div>, where Module145 is <path viewBox="0 0 1 1" />
      const node = elementWith("div", [], [componentNode("Module145")]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the viewBox attribute on the <path> rendered by Hologram.Test.Fixtures.Template.Renderer.Module145 has to be written viewbox in HTML",
      );
    });

    it("attribute name that lost its case, in slot content placed inside SVG", () => {
      // <Module146><path viewbox="0 0 1 1" /></Module146>, where Module146 is
      // <div><svg><slot /></svg></div>
      const pathNode = elementWith(
        "path",
        [textAttribute("viewbox", "0 0 1 1")],
        [],
      );

      assertBoxedError(
        () => render(componentNode("Module146", [pathNode])),
        "Hologram.MisuseError",
        "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
      );
    });

    it("attribute name that lost its case, in slot content passed on through a nested slot inside SVG", () => {
      // <Module147><path viewbox="0 0 1 1" /></Module147>, where Module147 is
      // <Module148><div><svg><slot /></svg></div></Module148> and Module148 is <slot />
      const pathNode = elementWith(
        "path",
        [textAttribute("viewbox", "0 0 1 1")],
        [],
      );

      assertBoxedError(
        () => render(componentNode("Module147", [pathNode])),
        "Hologram.MisuseError",
        "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
      );
    });

    it("attribute name that lost its case, inside a dynamic tag rendered as SVG", () => {
      // <div><{"svg"}><path viewbox="0 0 1 1" /></{"svg"}></div>
      const pathNode = elementWith(
        "path",
        [textAttribute("viewbox", "0 0 1 1")],
        [],
      );

      const node = elementWith(
        "div",
        [],
        [
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.bitstring("svg")]),
            Type.list(),
            Type.list([pathNode]),
          ]),
        ],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
      );
    });

    it("attribute name that lost its case, inside an annotation-xml", () => {
      // <div><math><annotation-xml encoding="application/x"><mi definitionurl="a"></mi></annotation-xml></math></div>
      const miNode = elementWith(
        "mi",
        [textAttribute("definitionurl", "a")],
        [],
      );

      const annotationXmlNode = elementWith(
        "annotation-xml",
        [textAttribute("encoding", "application/x")],
        [miNode],
      );

      const node = elementWith(
        "div",
        [],
        [elementWith("math", [], [annotationXmlNode])],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the definitionurl attribute on the <mi> rendered by a template has to be written definitionURL in MathML",
      );
    });

    it("attribute name on an element that ends SVG content, in slot content placed inside SVG", () => {
      // <Module146><font color="red" viewbox="0 0 1 1"></font></Module146>, where Module146 is
      // <div><svg><slot /></svg></div>
      const fontNode = elementWith(
        "font",
        [textAttribute("color", "red"), textAttribute("viewbox", "0 0 1 1")],
        [],
      );

      assertBoxedError(
        () => render(componentNode("Module146", [fontNode])),
        "Hologram.MisuseError",
        "<font> rendered by a template can't be inside the <svg> rendered by Hologram.Test.Fixtures.Template.Renderer.Module146, since the browser's HTML parser ends the <svg> before it",
      );
    });

    it("nonce spread key with uppercase chars", () => {
      // <script {...%{NONCE: "a"}}></script>
      const node = elementWith(
        "script",
        [spread(Type.map([[Type.atom("NONCE"), Type.bitstring("a")]]))],
        [],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the NONCE attribute on the <script> rendered by a template has to be written nonce in HTML",
      );
    });

    it("attribute name that lost its case, inside a dynamic tag named window that holds children", () => {
      // <div><svg><{"window"}><path viewbox="0 0 1 1" /></{"window"}></svg></div>
      const pathNode = elementWith(
        "path",
        [textAttribute("viewbox", "0 0 1 1")],
        [],
      );

      const windowNode = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring("window")]),
        Type.list(),
        Type.list([pathNode]),
      ]);

      const node = elementWith(
        "div",
        [],
        [elementWith("svg", [], [windowNode])],
      );

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "the viewbox attribute on the <path> rendered by a template has to be written viewBox in SVG",
      );
    });

    it("attribute name spelled the way the parser spells it in MathML, inside MathML", () => {
      // <math><{"mi"} definitionURL="a"></{"mi"}></math>
      const node = elementWith(
        "math",
        [],
        [
          Type.tuple([
            Type.atom("dynamic_tag"),
            Type.tuple([Type.bitstring("mi")]),
            Type.list([textAttribute("definitionURL", "a")]),
            Type.list(),
          ]),
        ],
      );

      assert.deepStrictEqual(
        render(node),
        vnode("math", {attrs: {}, on: {}}, [
          vnode("mi", {attrs: {definitionURL: "a"}, on: {}}, []),
        ]),
      );
    });
  });

  describe("noscript content", () => {
    const textNode = (text) =>
      Type.tuple([Type.atom("text"), Type.bitstring(text)]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const commentNode = (childrenDom) =>
      Type.tuple([Type.atom("public_comment"), Type.list(childrenDom)]);

    const componentNode = (moduleName) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${moduleName}`),
        Type.list(),
        Type.list(),
      ]);

    const textAttribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);

    const booleanAttribute = (name) =>
      Type.tuple([Type.bitstring(name), Type.list()]);

    const expressionAttribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("expression"), Type.tuple([value])]]),
      ]);

    const actionSpecDom = Type.list([
      Type.tuple([Type.atom("text"), Type.bitstring("my_action")]),
    ]);

    const elementWith = (tagName, attrsDom = [], childrenDom = []) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const noscript = (childrenDom) => elementWith("noscript", [], childrenDom);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    const noscriptVnode = (children) =>
      vnode("noscript", {attrs: {}, on: {}}, children);

    beforeEach(() => {
      Renderer.dragBindings = [];
      Renderer.listenerBindings = [];
      Renderer.reachBindings = [];
      Renderer.resizeBindings = [];
    });

    it("renders an image inside it as the text the server prints", () => {
      // <noscript><img src="/pixel.gif" /></noscript>
      const result = render(
        noscript([elementWith("img", [textAttribute("src", "/pixel.gif")])]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode(['<img src="/pixel.gif" />']),
      );
    });

    it("renders the same from a tree the server rendered", () => {
      // <noscript><img src="/pixel.gif" /></noscript>
      const result = Renderer.renderTree(
        Renderer.decodeTree([
          ["noscript", [], [["img", ["src", "/pixel.gif"], []]]],
        ]),
      );

      assert.deepStrictEqual(
        result.children[0].children[0],
        noscriptVnode(['<img src="/pixel.gif" />']),
      );
    });

    it("encodes text and attribute values as the server does", () => {
      // <noscript><a title="&<>&quot;'">&<>"'</a></noscript>
      const result = render(
        noscript([
          elementWith(
            "a",
            [textAttribute("title", `&<>"'`)],
            [textNode(`&<>"'`)],
          ),
        ]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode([
          '<a title="&amp;&lt;&gt;&quot;&#39;">&amp;&lt;&gt;&quot;&#39;</a>',
        ]),
      );
    });

    it("prints nested elements, void elements, bare attributes, comments, expressions and components", () => {
      // <noscript>
      //   a {"b & c"}<div class="x" hidden><p>d<br /></p></div><!-- e --><Module1 />
      // </noscript>
      const result = render(
        noscript([
          textNode("a "),
          expressionNode(Type.bitstring("b & c")),
          elementWith(
            "div",
            [textAttribute("class", "x"), booleanAttribute("hidden")],
            [elementWith("p", [], [textNode("d"), elementWith("br")])],
          ),
          commentNode([textNode(" e ")]),
          componentNode("Module1"),
        ]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode([
          'a b &amp; c<div class="x" hidden><p>d<br /></p></div><!-- e --><div>abc</div>',
        ]),
      );
    });

    it("prints a script's src and code and a style's code raw", () => {
      // <noscript><script src="/a.js"></script><script>1 < 2</script><style>a > b {}</style></noscript>
      const result = render(
        noscript([
          elementWith("script", [textAttribute("src", "/a.js")]),
          elementWith("script", [], [textNode("1 < 2")]),
          elementWith("style", [], [textNode("a > b {}")]),
        ]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode([
          '<script src="/a.js"></script><script>1 < 2</script><style>a > b {}</style>',
        ]),
      );
    });

    it("prints a line feed before content starting with a line break in pre, textarea and listing elements", () => {
      // <noscript><pre>{"\nx"}</pre></noscript>
      for (const tagName of ["listing", "pre", "textarea"]) {
        for (const text of ["\nx", "\r\nx", "\rx"]) {
          const result = render(
            noscript([
              elementWith(tagName, [], [expressionNode(Type.bitstring(text))]),
            ]),
          );

          assert.deepStrictEqual(
            result,
            noscriptVnode([`<${tagName}>\n${text}</${tagName}>`]),
          );
        }
      }
    });

    it("prints no line feed before content not starting with a line break in a pre element, or starting with one in another element", () => {
      // <noscript><pre>{"x\n"}</pre><div>{"\nx"}</div></noscript>
      const result = render(
        noscript([
          elementWith("pre", [], [expressionNode(Type.bitstring("x\n"))]),
          elementWith("div", [], [expressionNode(Type.bitstring("\nx"))]),
        ]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode(["<pre>x\n</pre><div>\nx</div>"]),
      );
    });

    it("prints a controlled value and a checked checkbox", () => {
      // <noscript><input value={"a&b"} /><input type="checkbox" checked={true} /><input value="" /></noscript>
      const result = render(
        noscript([
          elementWith("input", [
            expressionAttribute("value", Type.bitstring("a&b")),
          ]),
          elementWith("input", [
            textAttribute("type", "checkbox"),
            expressionAttribute("checked", Type.boolean(true)),
          ]),
          elementWith("input", [
            textAttribute("type", "checkbox"),
            expressionAttribute("checked", Type.boolean(false)),
          ]),
          elementWith("input", [textAttribute("value", "")]),
        ]),
      );

      assert.deepStrictEqual(
        result,
        noscriptVnode([
          '<input value="a&amp;b" /><input type="checkbox" checked /><input type="checkbox" /><input value />',
        ]),
      );
    });

    it("leaves no binding from inside it, and a binding after it gets the slot key an empty one gives", () => {
      // <div>
      //   <noscript>
      //     <div $resize="my_action" $reach_bottom="my_action" $click_outside="my_action" $drop="my_action"></div>
      //     <window $key_down="my_action" />
      //   </noscript>
      //   <window $key_up="my_action" />
      // </div>
      const result = render(
        elementWith(
          "div",
          [],
          [
            noscript([
              elementWith("div", [
                Type.tuple([Type.bitstring("$resize"), actionSpecDom]),
                Type.tuple([Type.bitstring("$reach_bottom"), actionSpecDom]),
                Type.tuple([Type.bitstring("$click_outside"), actionSpecDom]),
                Type.tuple([Type.bitstring("$drop"), actionSpecDom]),
              ]),
              elementWith("window", [
                Type.tuple([Type.bitstring("$key_down"), actionSpecDom]),
              ]),
            ]),
            elementWith("window", [
              Type.tuple([Type.bitstring("$key_up"), actionSpecDom]),
            ]),
          ],
        ),
      );

      assert.deepStrictEqual(result.children, [noscriptVnode(["<div></div>"])]);

      assert.deepStrictEqual(Renderer.dragBindings, []);
      assert.deepStrictEqual(Renderer.reachBindings, []);
      assert.deepStrictEqual(Renderer.resizeBindings, []);

      assert.equal(Renderer.listenerBindings.length, 1);
      assert.equal(Renderer.listenerBindings[0].key, "bubble:keyup");
      assert.equal(Renderer.listenerBindings[0].slotKey, 0);
    });

    it("keeps a ref inside it claimed, resolving to no element after the patch", () => {
      // <div><noscript><div $ref={:search}></div></noscript></div>
      const result = render(
        elementWith(
          "div",
          [],
          [
            noscript([
              elementWith("div", [
                expressionAttribute("$ref", Type.atom("search")),
              ]),
            ]),
          ],
        ),
      );

      const patch = init(Vdom.patchModules, Vdom.domApi);
      patch(document.createElement("div"), result);

      assert.deepStrictEqual(
        Renderer.resolveRefBindings(),
        new Map([[Type.encodeMapKey(Type.atom("search")), undefined]]),
      );
    });
  });

  // IMPORTANT!
  // Keep client-side Renderer "elements that can only hold text" and server-side Renderer "elements that
  // can only hold text" unit tests consistent.
  describe("elements that can only hold text", () => {
    const textNode = (text) =>
      Type.tuple([Type.atom("text"), Type.bitstring(text)]);

    const expressionNode = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const commentNode = (childrenDom) =>
      Type.tuple([Type.atom("public_comment"), Type.list(childrenDom)]);

    const componentNode = (moduleName, propsDom, childrenDom) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${moduleName}`),
        Type.list(propsDom),
        Type.list(childrenDom),
      ]);

    const dynamicTagNode = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring(tagName)]),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    // A script, a JSON script and a style, each written as a dynamic tag holding the given children.
    const textOnlyNodes = (childrenDom) => {
      const jsonTypeAttribute = Type.tuple([
        Type.bitstring("type"),
        Type.list([textNode("application/json")]),
      ]);

      return [
        ["script", dynamicTagNode("script", [], childrenDom)],
        ["script", dynamicTagNode("script", [jsonTypeAttribute], childrenDom)],
        ["style", dynamicTagNode("style", [], childrenDom)],
      ];
    };

    const assertRefused = (childrenDom, found) => {
      for (const [tagName, node] of textOnlyNodes(childrenDom)) {
        assertBoxedError(
          () => render(node),
          "Hologram.MisuseError",
          `a <${tagName}> element can only hold text, but it has ${found} inside`,
        );
      }
    };

    it("element", () => {
      // <{"script"}>"a<b>{"c"}</b>"</{"script"}>
      const elementNode = element("b", [expressionNode(Type.bitstring("c"))]);

      assertRefused(
        [textNode('"a'), elementNode, textNode('"')],
        "a <b> element",
      );
    });

    it("script element", () => {
      // <{"script"}><{"script"}>{"a"}</{"script"}></{"script"}>
      const scriptNode = dynamicTagNode(
        "script",
        [],
        [expressionNode(Type.bitstring("a"))],
      );

      assertRefused([scriptNode], "a <script> element");
    });

    it("style element", () => {
      // <{"script"}><{"style"}>{"a"}</{"style"}></{"script"}>
      const styleNode = dynamicTagNode(
        "style",
        [],
        [expressionNode(Type.bitstring("a"))],
      );

      assertRefused([styleNode], "a <style> element");
    });

    it("public comment", () => {
      // <{"script"}>{"a"}<!--b {"c"}--></{"script"}>
      assertRefused(
        [
          expressionNode(Type.bitstring("a")),
          commentNode([textNode("b "), expressionNode(Type.bitstring("c"))]),
        ],
        "an HTML comment",
      );
    });

    it("doctype", () => {
      // <{"script"}><!DOCTYPE html></{"script"}>
      assertRefused(
        [Type.tuple([Type.atom("doctype"), Type.bitstring("html")])],
        "a doctype",
      );
    });

    it("element in the template of a component", () => {
      // <{"script"}><Module94 body="a" /></{"script"}>
      const bodyProp = Type.tuple([
        Type.bitstring("body"),
        Type.list([textNode("a")]),
      ]);

      assertRefused(
        [componentNode("Module94", [bodyProp], [])],
        "a <div> element",
      );
    });

    it("element in the slot content of a component", () => {
      // <{"script"}><Module8><b></b></Module8></{"script"}>
      assertRefused(
        [componentNode("Module8", [], [element("b", [])])],
        "a <b> element",
      );
    });

    it("names the first one", () => {
      // <{"script"}><!--a--><b></b></{"script"}>
      assertRefused(
        [commentNode([textNode("a")]), element("b", [])],
        "an HTML comment",
      );
    });

    it("trusted HTML is refused first", () => {
      // <{"script"}><b></b>{trust_html("<i>a</i>")}</{"script"}>
      const trustedHtml = Type.struct("Hologram.Template.TrustedHTML", [
        [Type.atom("html"), Type.bitstring("<i>a</i>")],
      ]);

      const childrenDom = [element("b", []), expressionNode(trustedHtml)];

      for (const [tagName, node] of textOnlyNodes(childrenDom)) {
        assertBoxedError(
          () => render(node),
          "ArgumentError",
          `trusted HTML can't be interpolated inside a <${tagName}> element, whose content the browser reads as text`,
        );
      }
    });

    it("component rendering only text", () => {
      // <{"script"}><Module8>{"1"}</Module8></{"script"}>
      const [script, jsonScript, style] = textOnlyNodes([
        componentNode("Module8", [], [expressionNode(Type.bitstring("1"))]),
      ]).map(([_tagName, node]) => render(node));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(script.data.hologramScript.code, "abc1xyz");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(jsonScript.data.hologramScript.code, "abc1xyz");
      assert.equal(style.children.length, 1);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(style.children[0].text, "abc1xyz");
    });

    it("tag rendering no node", () => {
      // <{"script"}>a<window />b</{"script"}>
      const result = render(
        dynamicTagNode(
          "script",
          [],
          [textNode("a"), element("window", []), textNode("b")],
        ),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.data.hologramScript.code, "ab");
    });
  });

  describe("trusted HTML", () => {
    const trustedHtml = (html) =>
      Type.struct("Hologram.Template.TrustedHTML", [
        [Type.atom("html"), Type.bitstring(html)],
      ]);

    const expression = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const attribute = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), Type.list(valueDom)]);

    const elementWith = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const render = (node, parentModule = null) =>
      Renderer.renderDom(
        node,
        context,
        slots,
        defaultTarget,
        parentTagName,
        parentModule,
      );

    const attributeMessage =
      "trusted HTML can't be interpolated in an attribute value or in a prop value made of several parts, only as an element's content";

    const commentMessage =
      "trusted HTML can't be interpolated inside an HTML comment, only as an element's content";

    it("renders to a range holding the string it was given", () => {
      // {trust_html("<b>bold")}
      const result = render(expression(trustedHtml("<b>bold")));

      assert.deepStrictEqual(result, Vdom.trustedHtmlVnode("<b>bold", null));
    });

    it("remembers the module whose template rendered it", () => {
      // {trust_html("<b>bold</b>")}
      const result = render(
        expression(trustedHtml("<b>bold</b>")),
        Type.alias("MyModule"),
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.data.hologramHtml.module, "MyModule");
    });

    it("renders a trusted HTML node of an evaluated tree to a range", () => {
      const node = Type.tuple([
        Type.atom("trusted_html"),
        Type.bitstring("<b>bold"),
      ]);

      assert.deepStrictEqual(
        render(node),
        Vdom.trustedHtmlVnode("<b>bold", null),
      );
    });

    it("sits among its siblings without merging the text around it", () => {
      // <p>a{trust_html("<b>b</b>")}c</p>
      const node = element("p", [
        Type.tuple([Type.atom("text"), Type.bitstring("a")]),
        expression(trustedHtml("<b>b</b>")),
        Type.tuple([Type.atom("text"), Type.bitstring("c")]),
      ]);

      const result = render(node);

      assert.equal(result.children.length, 3);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.children[0].text, "a");
      assert.equal(result.children[1].sel, TRUSTED_HTML_SEL);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(result.children[2].text, "c");
    });

    it("can't be interpolated inside an element whose content is text", () => {
      for (const tagName of [
        "iframe",
        "noembed",
        "noframes",
        "noscript",
        "script",
        "style",
        "textarea",
        "title",
        "xmp",
      ]) {
        assertBoxedError(
          () => render(element(tagName, [expression(trustedHtml("<b>b</b>"))])),
          "ArgumentError",
          `trusted HTML can't be interpolated inside a <${tagName}> element, whose content the browser reads as text`,
        );
      }
    });

    // A <plaintext> is refused as soon as it's rendered, except below a <noscript>, whose content
    // isn't checked.
    it("can't be interpolated inside a plaintext element", () => {
      // <noscript><plaintext>{trust_html("<b>b</b>")}</plaintext></noscript>
      const node = element("noscript", [
        element("plaintext", [expression(trustedHtml("<b>b</b>"))]),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <plaintext> element, whose content the browser reads as text",
      );
    });

    it("can't be interpolated inside an element nested in an element whose content is text", () => {
      // <noscript><div>{trust_html("<b>b</b>")}</div></noscript>
      const node = element("noscript", [
        element("div", [expression(trustedHtml("<b>b</b>"))]),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <noscript> element, whose content the browser reads as text",
      );
    });

    it("can't be interpolated inside a dynamic tag whose content is text", () => {
      // <{"title"}>{trust_html("<b>b</b>")}</{"title"}>
      const node = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring("title")]),
        Type.list(),
        Type.list([expression(trustedHtml("<b>b</b>"))]),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <title> element, whose content the browser reads as text",
      );
    });

    it("can't be interpolated in an attribute value", () => {
      // <div class={trust_html("<b>b</b>")}></div>
      const node = elementWith(
        "div",
        [attribute("class", [expression(trustedHtml("<b>b</b>"))])],
        [],
      );

      assertBoxedError(() => render(node), "ArgumentError", attributeMessage);
    });

    it("can't be interpolated in an attribute value made of several parts", () => {
      // <div class="a {trust_html("<b>b</b>")}"></div>
      const node = elementWith(
        "div",
        [
          attribute("class", [
            Type.tuple([Type.atom("text"), Type.bitstring("a ")]),
            expression(trustedHtml("<b>b</b>")),
          ]),
        ],
        [],
      );

      assertBoxedError(() => render(node), "ArgumentError", attributeMessage);
    });

    it("can't be interpolated in an attribute spread", () => {
      // <div {...%{title: trust_html("<b>b</b>")}}></div>
      const node = elementWith(
        "div",
        [
          Type.tuple([
            Type.atom("spread"),
            Type.tuple([
              Type.map([[Type.atom("title"), trustedHtml("<b>b</b>")]]),
            ]),
          ]),
        ],
        [],
      );

      assertBoxedError(() => render(node), "ArgumentError", attributeMessage);
    });

    it("can't be interpolated inside an HTML comment", () => {
      // <!--{trust_html("<b>b</b>")}-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([expression(trustedHtml("<b>b</b>"))]),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", commentMessage);
    });

    it("can't be interpolated inside an element inside an HTML comment", () => {
      // <!--<div>{trust_html("<b>b</b>")}</div>-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([element("div", [expression(trustedHtml("<b>b</b>"))])]),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", commentMessage);
    });

    const component = (alias, propsDom, childrenDom = []) =>
      Type.tuple([
        Type.atom("component"),
        Type.alias(`Hologram.Test.Fixtures.Template.Renderer.${alias}`),
        Type.list(propsDom),
        Type.list(childrenDom),
      ]);

    const prop = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), Type.list(valueDom)]);

    it("is passed to a component as a prop", () => {
      // <Module94 body={trust_html("<b>bold</b>")} />
      const node = component("Module94", [
        prop("body", [expression(trustedHtml("<b>bold</b>"))]),
      ]);

      const [div] = render(node);

      assert.equal(div.children[0].sel, TRUSTED_HTML_SEL);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(div.children[0].data.hologramHtml.html, "<b>bold</b>");
    });

    it("can't reach an element whose content is text through a component", () => {
      // <textarea><Module133 body={trust_html("<b>b</b>")} /></textarea>
      const node = element("textarea", [
        component("Module133", [
          prop("body", [expression(trustedHtml("<b>b</b>"))]),
        ]),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <textarea> element, whose content the browser reads as text",
      );
    });

    it("can't reach an element whose content is text through a slot", () => {
      // <Module95>{trust_html("<b>b</b>")}</Module95>
      const node = component(
        "Module95",
        [],
        [expression(trustedHtml("<b>b</b>"))],
      );

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "trusted HTML can't be interpolated inside a <textarea> element, whose content the browser reads as text",
      );
    });

    it("can't be interpolated in a prop value made of several parts", () => {
      // <Module94 body="a {trust_html("<b>b</b>")}" />
      const node = component("Module94", [
        prop("body", [
          Type.tuple([Type.atom("text"), Type.bitstring("a ")]),
          expression(trustedHtml("<b>b</b>")),
        ]),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", attributeMessage);
    });

    it("can't be interpolated in a checked attribute", () => {
      // <input type="checkbox" checked={trust_html("<b>b</b>")} />
      const node = elementWith(
        "input",
        [
          Type.tuple([
            Type.bitstring("type"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("checkbox")]]),
          ]),
          attribute("checked", [expression(trustedHtml("<b>b</b>"))]),
        ],
        [],
      );

      assertBoxedError(() => render(node), "ArgumentError", attributeMessage);
    });

    it("can't reach an HTML comment through a component", () => {
      // <!--<Module94 body={trust_html("<b>b</b>")} />-->
      const node = Type.tuple([
        Type.atom("public_comment"),
        Type.list([
          component("Module94", [
            prop("body", [expression(trustedHtml("<b>b</b>"))]),
          ]),
        ]),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", commentMessage);
    });
  });

  describe("Phoenix.HTML safe tuple", () => {
    const expression = (value) =>
      Type.tuple([Type.atom("expression"), Type.tuple([value])]);

    const elementWith = (tagName, attrsDom, childrenDom) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrsDom),
        Type.list(childrenDom),
      ]);

    const attribute = (name, valueDom) =>
      Type.tuple([Type.bitstring(name), Type.list(valueDom)]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    const safeTupleMessage =
      "Phoenix.HTML safe tuples aren't supported in Hologram templates, use trust_html/1 instead";

    it("can't be interpolated as an element's content", () => {
      // <div>{Phoenix.HTML.raw("<b>b</b>")}</div>
      const safeTuple = Type.tuple([
        Type.atom("safe"),
        Type.bitstring("<b>b</b>"),
      ]);

      assertBoxedError(
        () => render(element("div", [expression(safeTuple)])),
        "ArgumentError",
        safeTupleMessage,
      );
    });

    it("can't be interpolated inside a script element", () => {
      // <script>{Phoenix.HTML.raw("x")}</script>
      const safeTuple = Type.tuple([Type.atom("safe"), Type.bitstring("x")]);

      assertBoxedError(
        () => render(element("script", [expression(safeTuple)])),
        "ArgumentError",
        safeTupleMessage,
      );
    });

    it("can't be interpolated in an attribute value", () => {
      // <div class={Phoenix.HTML.raw("x")}></div>
      const safeTuple = Type.tuple([Type.atom("safe"), Type.bitstring("x")]);

      const node = elementWith(
        "div",
        [attribute("class", [expression(safeTuple)])],
        [],
      );

      assertBoxedError(() => render(node), "ArgumentError", safeTupleMessage);
    });

    it("can't be interpolated in a prop value made of several parts", () => {
      // <Module94 body="a {Phoenix.HTML.raw("x")}" />
      const safeTuple = Type.tuple([Type.atom("safe"), Type.bitstring("x")]);

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module94"),
        Type.list([
          Type.tuple([
            Type.bitstring("body"),
            Type.list([
              Type.tuple([Type.atom("text"), Type.bitstring("a ")]),
              expression(safeTuple),
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", safeTupleMessage);
    });

    it("can't be interpolated in a checked attribute", () => {
      // <input type="checkbox" checked={Phoenix.HTML.raw("x")} />
      const safeTuple = Type.tuple([Type.atom("safe"), Type.bitstring("x")]);

      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("input"),
        Type.list([
          Type.tuple([
            Type.bitstring("type"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("checkbox")]]),
          ]),
          Type.tuple([
            Type.bitstring("checked"),
            Type.list([expression(safeTuple)]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(() => render(node), "ArgumentError", safeTupleMessage);
    });
  });

  describe("decodeTree()", () => {
    const text = (str) => Type.tuple([Type.atom("text"), Type.bitstring(str)]);

    const attribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);

    const booleanAttribute = (name) =>
      Type.tuple([Type.bitstring(name), Type.list([])]);

    const element = (tagName, attributes = [], children = []) =>
      Type.tuple([
        Type.atom("tree_element"),
        Type.bitstring(tagName),
        Type.list(attributes),
        Type.list(children),
      ]);

    // Mirrors the cases in the Elixir encode_tree/1 tests, one for one.

    it("text node", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree(["abc < xyz"]),
        Type.list([text("abc < xyz")]),
      );
    });

    it("doctype node", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["d", "html"]]),
        Type.list([Type.tuple([Type.atom("doctype"), Type.bitstring("html")])]),
      );
    });

    it("element node, without attributes or children", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["div", [], []]]),
        Type.list([element("div")]),
      );
    });

    it("element node, with attribute", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["div", ["class", "big"], []]]),
        Type.list([element("div", [attribute("class", "big")])]),
      );
    });

    it("element node, with boolean attribute", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["input", ["disabled", null], []]]),
        Type.list([element("input", [booleanAttribute("disabled")])]),
      );
    });

    it("element node, with multiple attributes", () => {
      const result = Renderer.decodeTree([
        ["div", ["class", "big", "hidden", null, "id", "abc"], []],
      ]);

      const expected = Type.list([
        element("div", [
          attribute("class", "big"),
          booleanAttribute("hidden"),
          attribute("id", "abc"),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("element node, with element key", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["div", ["$key", "k1:0"], []]]),
        Type.list([element("div", [attribute("$key", "k1:0")])]),
      );
    });

    it("element node, with children", () => {
      const result = Renderer.decodeTree([
        ["div", [], ["abc", ["span", [], []]]],
      ]);

      const expected = Type.list([
        element("div", [], [text("abc"), element("span")]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("element node, nested", () => {
      const result = Renderer.decodeTree([
        ["div", [], [["span", [], [["b", [], ["abc"]]]]]],
      ]);

      const expected = Type.list([
        element(
          "div",
          [],
          [element("span", [], [element("b", [], [text("abc")])])],
        ),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("public comment node", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["c", ["abc"]]]),
        Type.list([
          Type.tuple([Type.atom("public_comment"), Type.list([text("abc")])]),
        ]),
      );
    });

    it("trusted HTML node", () => {
      assert.deepStrictEqual(
        Renderer.decodeTree([["h", "<b>bold"]]),
        Type.list([
          Type.tuple([Type.atom("trusted_html"), Type.bitstring("<b>bold")]),
        ]),
      );
    });

    it("public comment node, with multiple children", () => {
      const result = Renderer.decodeTree([["c", ["abc", ["div", [], []]]]]);

      const expected = Type.list([
        Type.tuple([
          Type.atom("public_comment"),
          Type.list([text("abc"), element("div")]),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("node list", () => {
      const result = Renderer.decodeTree([
        "abc",
        ["div", [], []],
        ["d", "html"],
      ]);

      const expected = Type.list([
        text("abc"),
        element("div"),
        Type.tuple([Type.atom("doctype"), Type.bitstring("html")]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("empty node list", () => {
      assert.deepStrictEqual(Renderer.decodeTree([]), Type.list([]));
    });

    // The guard that lets renderTree's WARNING keep holding: a decoded wire form and the boxed
    // tree it came from must render to the same vnodes, or a navigation rebuilds what it should
    // have adopted.
    it("renders to the vnodes the equivalent boxed tree renders to", () => {
      const wire = [
        ["d", "html"],
        [
          "html",
          [],
          [
            ["head", [], []],
            [
              "body",
              ["class", "page"],
              [
                ["div", ["$key", "k1:0", "hidden", null], ["abc"]],
                ["c", ["a comment"]],
              ],
            ],
          ],
        ],
      ];

      const boxed = Type.list([
        Type.tuple([Type.atom("doctype"), Type.bitstring("html")]),
        element(
          "html",
          [],
          [
            element("head"),
            element(
              "body",
              [attribute("class", "page")],
              [
                element(
                  "div",
                  [attribute("$key", "k1:0"), booleanAttribute("hidden")],
                  [text("abc")],
                ),
                Type.tuple([
                  Type.atom("public_comment"),
                  Type.list([text("a comment")]),
                ]),
              ],
            ),
          ],
        ),
      ]);

      assert.deepStrictEqual(Renderer.decodeTree(wire), boxed);

      assert.deepStrictEqual(
        Renderer.renderTree(Renderer.decodeTree(wire)),
        Renderer.renderTree(boxed),
      );
    });
  });

  describe("loop item keys", () => {
    const loopItem = (item, nodes) =>
      Type.tuple([
        Type.atom("loop_item"),
        item === null ? Type.nil() : Type.tuple([item]),
        Type.list(nodes),
      ]);

    const itemWithId = (id) => Type.map([[Type.atom("id"), id]]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    const keysOf = (vnodes) => vnodes.map((node) => node.key);

    it("an item with an integer id adds it to the key of its element", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i1"]);
    });

    it("an item with a string id", () => {
      const node = loopItem(itemWithId(Type.bitstring("abc")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#sabc"]);
    });

    it("an item with an atom id", () => {
      const node = loopItem(itemWithId(Type.atom("abc")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#aabc"]);
    });

    it("an item with an identifier id", () => {
      const node = loopItem(
        itemWithId(Type.tuple([Type.atom("post"), Type.integer(7)])),
        [keyedElement("li", 0)],
      );

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#tapost,i7"]);
    });

    it("an integer id and a string id with the same text give different keys", () => {
      const integerNode = loopItem(itemWithId(Type.integer(1)), [
        keyedElement("li", 0),
      ]);

      const stringNode = loopItem(itemWithId(Type.bitstring("1")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(integerNode)), ["1a2b3c:0#i1"]);
      assert.deepStrictEqual(keysOf(render(stringNode)), ["1a2b3c:0#s1"]);
    });

    it("a struct's id comes behind its module", () => {
      const item = Type.map([
        [Type.atom("__struct__"), Type.alias("MyApp.Comment")],
        [Type.atom("id"), Type.integer(1)],
      ]);

      const node = loopItem(item, [keyedElement("li", 0)]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#mElixir.MyApp.Comment#i1",
      ]);
    });

    it("the characters keys are delimited by are escaped", () => {
      const node = loopItem(itemWithId(Type.bitstring("a#b:c,d\\e")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#sa\\#b\\:c\\,d\\\\e",
      ]);
    });

    it("an atom id is escaped", () => {
      const node = loopItem(itemWithId(Type.atom("a#b:c,d")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#aa\\#b\\:c\\,d"]);
    });

    it("a struct's module is escaped", () => {
      const item = Type.map([
        [Type.atom("__struct__"), Type.atom("Elixir.A#B")],
        [Type.atom("id"), Type.integer(1)],
      ]);

      const node = loopItem(item, [keyedElement("li", 0)]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#mElixir.A\\#B#i1",
      ]);
    });

    it("an item whose id can't be a key keeps the plain key", () => {
      const items = [
        itemWithId(Type.nil()),
        itemWithId(Type.boolean(true)),
        itemWithId(Type.boolean(false)),
        itemWithId(Type.float(1.5)),
        itemWithId(Bitstring.fromBytes([255])),
        itemWithId(Type.list([Type.integer(1)])),
        itemWithId(Type.tuple([Type.atom("post"), Type.nil()])),
        itemWithId(Type.tuple([Type.integer(1), Type.integer(2)])),
        Type.map([[Type.atom("name"), Type.bitstring("no id")]]),
        Type.integer(5),
        Type.keywordList([[Type.atom("id"), Type.integer(1)]]),
      ];

      for (const item of items) {
        const node = loopItem(item, [keyedElement("li", 0)]);

        assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0"]);
      }
    });

    it("an item without a source keeps the plain key", () => {
      const node = loopItem(null, [keyedElement("li", 0)]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0"]);
    });

    it("an element's children keep their plain keys", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        keyedElement("li", 0, [keyedElement("span", 1)]),
      ]);

      const [li] = render(node);

      assert.equal(li.key, "1a2b3c:0#i1");
      assert.equal(li.children[0].key, "1a2b3c:1");
    });

    it("a loop directly in an item's body adds the inner item's part, then the outer one's", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(itemWithId(Type.integer(7)), [keyedElement("li", 0)]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i7#i1"]);
    });

    it("an outer item's part still follows an inner item that has no key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(null, [keyedElement("li", 0)]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i1"]);
    });

    it("a loop inside an element of an item's body starts without the outer item's part", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        keyedElement("ul", 0, [
          loopItem(itemWithId(Type.integer(7)), [keyedElement("li", 1)]),
        ]),
      ]);

      const [ul] = render(node);

      assert.equal(ul.key, "1a2b3c:0#i1");
      assert.equal(ul.children[0].key, "1a2b3c:1#i7");
    });

    it("the nodes a component's slot renders take the item's key", () => {
      const component = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module68"),
        Type.list(),
        Type.list([keyedElement("li", 0)]),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [component]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i1"]);
    });

    it("a slot inside a loop item of forwarded slot content is expanded", () => {
      const slotElement = Type.tuple([
        Type.atom("element"),
        Type.bitstring("slot"),
        Type.list(),
        Type.list(),
      ]);

      const component = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module68"),
        Type.list(),
        Type.list([loopItem(itemWithId(Type.integer(1)), [slotElement])]),
      ]);

      const outerSlots = Type.keywordList([
        [Type.atom("default"), Type.list([keyedElement("li", 0)])],
      ]);

      const result = Renderer.renderDom(
        component,
        context,
        outerSlots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(keysOf(result), ["1a2b3c:0#i1"]);
    });

    it("a negative integer id", () => {
      const node = loopItem(itemWithId(Type.integer(-5)), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i-5"]);
    });

    it("a big integer id", () => {
      const node = loopItem(itemWithId(Type.integer(2n ** 64n)), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#i18446744073709551616",
      ]);
    });

    it("a non-ASCII string id", () => {
      const node = loopItem(itemWithId(Type.bitstring("zażółć😀")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#szażółć😀"]);
    });

    it("a non-ASCII atom id", () => {
      const node = loopItem(itemWithId(Type.atom("zażółć")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#azażółć"]);
    });

    it("an atom id and a string id with the same text give different keys", () => {
      const atomNode = loopItem(itemWithId(Type.atom("abc")), [
        keyedElement("li", 0),
      ]);

      const stringNode = loopItem(itemWithId(Type.bitstring("abc")), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(atomNode)), ["1a2b3c:0#aabc"]);
      assert.deepStrictEqual(keysOf(render(stringNode)), ["1a2b3c:0#sabc"]);
    });

    it("two struct types with the same id give different keys", () => {
      const struct = (module) =>
        Type.map([
          [Type.atom("__struct__"), Type.alias(module)],
          [Type.atom("id"), Type.integer(1)],
        ]);

      const commentNode = loopItem(struct("MyApp.Comment"), [
        keyedElement("li", 0),
      ]);

      const likeNode = loopItem(struct("MyApp.Like"), [keyedElement("li", 0)]);

      assert.deepStrictEqual(keysOf(render(commentNode)), [
        "1a2b3c:0#mElixir.MyApp.Comment#i1",
      ]);

      assert.deepStrictEqual(keysOf(render(likeNode)), [
        "1a2b3c:0#mElixir.MyApp.Like#i1",
      ]);
    });

    it("a non-binary bitstring id keeps the plain key", () => {
      const node = loopItem(itemWithId(Type.bitstring([1, 0, 1])), [
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0"]);
    });

    it("the nodes a stateless component renders take the item's key", () => {
      const component = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module5",
        ),
        Type.list(),
        Type.list(),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [component]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#i1"]);
    });

    it("a dynamic tag resolving to an element takes the item's key", () => {
      const dynamicTag = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring("li")]),
        Type.list([
          Type.tuple([
            Type.bitstring("$key"),
            Type.keywordList([[Type.atom("text"), Type.bitstring("1a2b3c:0")]]),
          ]),
        ]),
        Type.list(),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [dynamicTag]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i1"]);
    });

    it("the nodes a dynamic tag resolving to a component renders take the item's key", () => {
      const dynamicTag = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([
          Type.alias(
            "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module5",
          ),
        ]),
        Type.list(),
        Type.list(),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [dynamicTag]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#i1"]);
    });

    it("the nodes of a page node take the item's key", () => {
      const page = Type.tuple([
        Type.atom("page"),
        Type.list([keyedElement("li", 0)]),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [page]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i1"]);
    });

    it("items with ids keep their own keys among an element's children", () => {
      const node = keyedElement("ul", 9, [
        Type.list([
          loopItem(itemWithId(Type.integer(1)), [keyedElement("li", 0)]),
          loopItem(itemWithId(Type.integer(2)), [keyedElement("li", 0)]),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node).children), [
        "1a2b3c:0#i1",
        "1a2b3c:0#i2",
      ]);
    });

    it("items without keys fall back to their position among an element's children", () => {
      const node = keyedElement("ul", 9, [
        Type.list([
          loopItem(null, [keyedElement("li", 0)]),
          loopItem(null, [keyedElement("li", 0)]),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node).children), [
        "1a2b3c:0",
        "1a2b3c:0:1",
      ]);
    });
  });

  describe("explicit keys", () => {
    const module5 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module5",
    );

    const loopItem = (item, nodes) =>
      Type.tuple([
        Type.atom("loop_item"),
        item === null ? Type.nil() : Type.tuple([item]),
        Type.list(nodes),
      ]);

    const itemWithId = (id) => Type.map([[Type.atom("id"), id]]);

    const textPart = (text) => [Type.atom("text"), Type.bitstring(text)];

    const expressionPart = (value) => [
      Type.atom("expression"),
      Type.tuple([value]),
    ];

    const multiValueExpressionPart = (...values) => [
      Type.atom("expression"),
      Type.tuple(values),
    ];

    const keyAttr = (...parts) =>
      Type.tuple([Type.bitstring("$key"), Type.keywordList(parts)]);

    const cidAttr = (value) =>
      Type.tuple([Type.bitstring("cid"), Type.keywordList([textPart(value)])]);

    const elementWithAttrs = (tagName, attrs) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring(tagName),
        Type.list(attrs),
        Type.list(),
      ]);

    const explicitlyKeyed = (tagName, slotKey, value) =>
      elementWithAttrs(tagName, [
        keyAttr(textPart(slotKey), expressionPart(value)),
      ]);

    const explicitlyKeyedByValues = (tagName, slotKey, ...values) =>
      elementWithAttrs(tagName, [
        keyAttr(textPart(slotKey), multiValueExpressionPart(...values)),
      ]);

    const component = (module, props) =>
      Type.tuple([
        Type.atom("component"),
        module,
        Type.list(props),
        Type.list(),
      ]);

    const render = (node) =>
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

    const keysOf = (vnodes) => vnodes.map((node) => node.key);

    it("an element's $key takes the place of the item's own part", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("li", "1a2b3c:0", Type.bitstring("abc")),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#sabc"]);
    });

    it("an integer $key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("li", "1a2b3c:0", Type.integer(5)),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i5"]);
    });

    it("an atom $key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("li", "1a2b3c:0", Type.atom("abc")),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#aabc"]);
    });

    it("an identifier $key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyedByValues(
          "li",
          "1a2b3c:0",
          Type.atom("post"),
          Type.integer(7),
        ),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#tapost,i7"]);
    });

    it("an identifier $key in the one-value form gives the same key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed(
          "li",
          "1a2b3c:0",
          Type.tuple([Type.atom("post"), Type.integer(7)]),
        ),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#tapost,i7"]);
    });

    it("an identifier $key with several values", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyedByValues(
          "li",
          "1a2b3c:0",
          Type.atom("cell"),
          Type.integer(1),
          Type.bitstring("b"),
        ),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#tacell,i1,sb"]);
    });

    it("a string in an identifier $key is escaped", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyedByValues(
          "li",
          "1a2b3c:0",
          Type.atom("a"),
          Type.bitstring("x,y"),
        ),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#taa,sx\\,y"]);
    });

    it("a string $key is escaped", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("li", "1a2b3c:0", Type.bitstring("x,y")),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#sx\\,y"]);
    });

    it("a map $key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed(
          "li",
          "1a2b3c:0",
          Type.map([
            [Type.atom("id"), Type.integer(7)],
            [Type.atom("name"), Type.bitstring("a")],
          ]),
        ),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#i7"]);
    });

    it("a struct $key", () => {
      const item = Type.map([
        [Type.atom("__struct__"), Type.alias("MyApp.Comment")],
        [Type.atom("id"), Type.integer(7)],
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("li", "1a2b3c:0", item),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#mElixir.MyApp.Comment#i7",
      ]);
    });

    it("an enclosing item's part follows a struct $key", () => {
      const item = Type.map([
        [Type.atom("__struct__"), Type.alias("MyApp.Comment")],
        [Type.atom("id"), Type.integer(7)],
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(Type.tuple([item, Type.integer(0)]), [
          explicitlyKeyed("li", "1a2b3c:0", item),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#mElixir.MyApp.Comment#i7#i1",
      ]);
    });

    it("a sibling without $key keeps the item's own part", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        explicitlyKeyed("dt", "1a2b3c:0", Type.bitstring("abc")),
        keyedElement("dd", 1),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "1a2b3c:0#sabc",
        "1a2b3c:1#i1",
      ]);
    });

    it("an enclosing item's part follows the $key", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(itemWithId(Type.integer(7)), [
          explicitlyKeyed("li", "1a2b3c:0", Type.bitstring("abc")),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#sabc#i1"]);
    });

    it("a $key outside a loop item", () => {
      const result = render(
        explicitlyKeyed("li", "1a2b3c:0", Type.bitstring("abc")),
      );

      assert.equal(result.key, "1a2b3c:0#sabc");
    });

    it("a dynamic tag resolving to an element takes its $key", () => {
      const dynamicTag = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring("li")]),
        Type.list([
          keyAttr(textPart("1a2b3c:0"), expressionPart(Type.bitstring("abc"))),
        ]),
        Type.list(),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [dynamicTag]);

      assert.deepStrictEqual(keysOf(render(node)), ["1a2b3c:0#sabc"]);
    });

    it("a stateless component's $key keys every top-level node it renders", () => {
      const module6 = Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module6",
      );

      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module6, [keyAttr(expressionPart(Type.bitstring("abc")))]),
      ]);

      const [div, p] = render(node);

      assert.equal(div.key, "7a8b9c:0#sabc");
      assert.equal(div.children[0].key, "7a8b9c:1");
      assert.equal(p.key, "7a8b9c:2#sabc");
    });

    it("a component's identifier $key", () => {
      const node = component(module5, [
        keyAttr(multiValueExpressionPart(Type.atom("post"), Type.integer(7))),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#tapost,i7"]);
    });

    it("a component's struct $key", () => {
      const item = Type.map([
        [Type.atom("__struct__"), Type.alias("MyApp.Comment")],
        [Type.atom("id"), Type.integer(7)],
      ]);

      const node = component(module5, [keyAttr(expressionPart(item))]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "4d5e6f:0#mElixir.MyApp.Comment#i7",
      ]);
    });

    it("a component's $key under an outer item", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(itemWithId(Type.integer(7)), [
          component(module5, [keyAttr(expressionPart(Type.bitstring("abc")))]),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#sabc#i1"]);
    });

    it("a component's $key doesn't reach the component's siblings", () => {
      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module5, [keyAttr(expressionPart(Type.bitstring("abc")))]),
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "4d5e6f:0#sabc",
        "1a2b3c:0#i1",
      ]);
    });

    it("a stateless component's $key outside a loop item", () => {
      const node = component(module5, [
        keyAttr(expressionPart(Type.bitstring("abc"))),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#sabc"]);
    });

    it("a dynamic tag resolving to a component takes the $key behind the tag's place", () => {
      const dynamicTag = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([module5]),
        Type.list([
          keyAttr(textPart("1a2b3c:0"), expressionPart(Type.bitstring("abc"))),
        ]),
        Type.list(),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [dynamicTag]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#sabc"]);
    });

    it("a stateful component in a loop item is keyed by its cid", () => {
      initComponentRegistryEntry(Type.bitstring("my_component"), module5);

      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module5, [cidAttr("my_component")]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#smy_component"]);
    });

    it("a stateful component's cid doesn't reach the component's siblings", () => {
      initComponentRegistryEntry(Type.bitstring("my_component"), module5);

      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module5, [cidAttr("my_component")]),
        keyedElement("li", 0),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "4d5e6f:0#smy_component",
        "1a2b3c:0#i1",
      ]);
    });

    it("a stateful component with an integer cid", () => {
      initComponentRegistryEntry(Type.integer(5), module5);

      const cid = Type.tuple([
        Type.bitstring("cid"),
        Type.keywordList([expressionPart(Type.integer(5))]),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module5, [cid]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#i5"]);
    });

    it("a stateful component with an identifier cid", () => {
      const cidValue = Type.tuple([Type.atom("post"), Type.integer(7)]);

      initComponentRegistryEntry(cidValue, module5);

      const cid = Type.tuple([
        Type.bitstring("cid"),
        Type.keywordList([
          multiValueExpressionPart(Type.atom("post"), Type.integer(7)),
        ]),
      ]);

      const node = loopItem(itemWithId(Type.integer(1)), [
        component(module5, [cid]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0#tapost,i7"]);
    });

    it("a stateful component outside a loop item keeps the plain key", () => {
      initComponentRegistryEntry(Type.bitstring("my_component"), module5);

      const node = component(module5, [cidAttr("my_component")]);

      assert.deepStrictEqual(keysOf(render(node)), ["4d5e6f:0"]);
    });

    it("a stateful component's cid takes the place of the item's own part under an outer item", () => {
      initComponentRegistryEntry(Type.bitstring("my_component"), module5);

      const node = loopItem(itemWithId(Type.integer(1)), [
        loopItem(itemWithId(Type.integer(7)), [
          component(module5, [cidAttr("my_component")]),
        ]),
      ]);

      assert.deepStrictEqual(keysOf(render(node)), [
        "4d5e6f:0#smy_component#i1",
      ]);
    });

    it("a stateful component with $key raises", () => {
      const node = component(module5, [
        cidAttr("my_component"),
        keyAttr(expressionPart(Type.bitstring("abc"))),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "a stateful component is keyed by its cid, so it can't take $key",
      );
    });

    it("a component with $key whose cid comes from a spread raises", () => {
      const spread = Type.tuple([
        Type.atom("spread"),
        Type.tuple([
          Type.map([[Type.atom("cid"), Type.bitstring("my_component")]]),
        ]),
      ]);

      const node = component(module5, [
        spread,
        keyAttr(expressionPart(Type.bitstring("abc"))),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "a stateful component is keyed by its cid, so it can't take $key",
      );
    });

    it("a $key that can't be a key raises", () => {
      const cases = [
        [Type.float(1.5), "1.5"],
        [Type.map(), "%{} - the map has no :id that can be a key"],
        [
          Type.map([[Type.atom("name"), Type.bitstring("a")]]),
          '%{name: "a"} - the map has no :id that can be a key',
        ],
        [
          itemWithId(Type.nil()),
          "%{id: nil} - the map has no :id that can be a key",
        ],
        [
          itemWithId(Type.float(1.5)),
          "%{id: 1.5} - the map has no :id that can be a key",
        ],
        // The server prints id first. The client orders atom keys by when it first compared them, and
        // the test setup numbers __struct__ early, so here __struct__ comes first.
        [
          Type.map([
            [Type.atom("id"), Type.nil()],
            [Type.atom("__struct__"), Type.alias("MyApp.Comment")],
          ]),
          "%{__struct__: MyApp.Comment, id: nil} - the map has no :id that can be a key",
        ],
        [Type.list([Type.integer(1)]), "[1]"],
        [Type.nil(), "nil - nil, true and false can't be in an identifier"],
        [
          Type.boolean(true),
          "true - nil, true and false can't be in an identifier",
        ],
        [
          Type.boolean(false),
          "false - nil, true and false can't be in an identifier",
        ],
        [Bitstring.fromBytes([255]), "<<255>> - strings must be valid UTF-8"],
        [
          Type.tuple([Type.atom("post"), Type.nil()]),
          "{:post, nil} - nil, true and false can't be in an identifier",
        ],
        [
          Type.tuple([Type.bitstring("post"), Type.integer(1)]),
          '{"post", 1} - an identifier tuple starts with an atom',
        ],
        [
          Type.tuple([Type.atom("post")]),
          "{:post} - an identifier tuple holds an atom and at least one more value",
        ],
        [
          Type.tuple([Type.atom("post"), Type.float(1.5)]),
          "{:post, 1.5} - an identifier tuple holds only integers, strings and atoms after its atom",
        ],
        [
          Type.tuple([Type.atom("post"), Bitstring.fromBytes([255])]),
          "{:post, <<255>>} - strings must be valid UTF-8",
        ],
      ];

      for (const [value, text] of cases) {
        assertBoxedError(
          () => render(explicitlyKeyed("li", "1a2b3c:0", value)),
          "ArgumentError",
          `$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: ${text}`,
        );
      }
    });

    it("a $key that can't be a key raises on an element keyed by what it loads", () => {
      const node = elementWithAttrs("link", [
        Type.tuple([
          Type.bitstring("href"),
          Type.keywordList([textPart("/a.css")]),
        ]),
        keyAttr(textPart("1a2b3c:0"), expressionPart(Type.float(1.5))),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
      );
    });

    it("a $key that can't be a key raises before the element's children render", () => {
      const trustedHtml = Type.struct("Hologram.Template.TrustedHTML", [
        [Type.atom("html"), Type.bitstring("<b>bold</b>")],
      ]);

      const node = Type.tuple([
        Type.atom("element"),
        Type.bitstring("textarea"),
        Type.list([
          keyAttr(textPart("1a2b3c:0"), expressionPart(Type.float(1.5))),
        ]),
        Type.list([
          Type.tuple([Type.atom("expression"), Type.tuple([trustedHtml])]),
        ]),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
      );
    });

    it("a $key that can't be a key raises in the multi-value form", () => {
      const node = explicitlyKeyedByValues(
        "li",
        "1a2b3c:0",
        Type.atom("post"),
        Type.nil(),
      );

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: {:post, nil} - nil, true and false can't be in an identifier",
      );
    });

    it("a component's $key that can't be a key raises", () => {
      const node = component(module5, [
        keyAttr(expressionPart(Type.float(1.5))),
      ]);

      assertBoxedError(
        () => render(node),
        "ArgumentError",
        "$key takes an integer, a string, an identifier, like :search or {:message, 42}, or a map or struct with an :id that can be a key, got: 1.5",
      );
    });
  });

  describe("duplicate key warning", () => {
    let warnStub;

    beforeEach(() => {
      warnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      warnStub.restore();
    });

    const module5 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module5",
    );

    const loopItem = (item, nodes) =>
      Type.tuple([
        Type.atom("loop_item"),
        item === null ? Type.nil() : Type.tuple([item]),
        Type.list(nodes),
      ]);

    const itemWithId = (id) => Type.map([[Type.atom("id"), Type.integer(id)]]);

    const component = (props) =>
      Type.tuple([
        Type.atom("component"),
        module5,
        Type.list(props),
        Type.list(),
      ]);

    const keyProp = (value) =>
      Type.tuple([
        Type.bitstring("$key"),
        Type.keywordList([
          [Type.atom("expression"), Type.tuple([Type.bitstring(value)])],
        ]),
      ]);

    const renderList = (nodes) =>
      Renderer.renderDom(
        keyedElement("ul", 9, [Type.list(nodes)]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

    it("two items with the same id are logged", () => {
      renderList([
        loopItem(itemWithId(901), [keyedElement("li", 0)]),
        loopItem(itemWithId(901), [keyedElement("li", 0)]),
      ]);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        'Hologram: sibling elements share the key "1a2b3c:0#i901", so they\'re matched by position. Give each loop item a unique :id or $key.',
      );
    });

    it("two components with the same $key in one item are logged", () => {
      renderList([
        loopItem(itemWithId(902), [
          component([keyProp("renderer_warn")]),
          component([keyProp("renderer_warn")]),
        ]),
      ]);

      sinon.assert.calledOnce(warnStub);
    });

    it("one item placing the same component twice isn't logged", () => {
      renderList([loopItem(itemWithId(903), [component([]), component([])])]);

      sinon.assert.notCalled(warnStub);
    });

    it("items without keys aren't logged", () => {
      renderList([
        loopItem(null, [keyedElement("li", 0)]),
        loopItem(null, [keyedElement("li", 0)]),
      ]);

      sinon.assert.notCalled(warnStub);
    });

    it("items without keys under a keyed item aren't logged", () => {
      renderList([
        loopItem(itemWithId(904), [
          Type.list([
            loopItem(null, [keyedElement("li", 0)]),
            loopItem(null, [keyedElement("li", 0)]),
          ]),
        ]),
      ]);

      sinon.assert.notCalled(warnStub);
    });

    it("the same loop rendered twice into one list isn't logged", () => {
      const loop = () =>
        Type.list([
          loopItem(itemWithId(906), [keyedElement("li", 0)]),
          loopItem(itemWithId(907), [keyedElement("li", 0)]),
        ]);

      const result = Renderer.renderDom(
        keyedElement("ul", 9, [loop(), loop()]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        result.children.map((child) => child.key),
        [
          "1a2b3c:0#i906",
          "1a2b3c:0#i907",
          "1a2b3c:0#i906:1",
          "1a2b3c:0#i907:1",
        ],
      );

      sinon.assert.notCalled(warnStub);
    });

    // Each place the content is passed on to renders it as a list of its own, so a loop in it is
    // the same loop rendered twice, as with two slots in the template that was given the content.
    it("the same loop passed on through two slots of a nested usage isn't logged", () => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module117"),
        Type.list(),
        Type.list([
          loopItem(itemWithId(908), [keyedElement("li", 0)]),
          loopItem(itemWithId(909), [keyedElement("li", 0)]),
        ]),
      ]);

      const result = Renderer.renderDom(
        keyedElement("ul", 9, [node]),
        context,
        slots,
        defaultTarget,
        parentTagName,
      );

      assert.deepStrictEqual(
        result.children
          .map((child) => child.key)
          .filter((key) => key !== undefined),
        [
          "1a2b3c:0#i908",
          "1a2b3c:0#i909",
          "1a2b3c:0#i908:1",
          "1a2b3c:0#i909:1",
        ],
      );

      sinon.assert.notCalled(warnStub);
    });

    it("two items whose elements carry the same $key are logged", () => {
      const explicitlyKeyedLi = () =>
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("li"),
          Type.list([
            Type.tuple([
              Type.bitstring("$key"),
              Type.keywordList([
                [Type.atom("text"), Type.bitstring("1a2b3c:0")],
                [
                  Type.atom("expression"),
                  Type.tuple([Type.bitstring("renderer_dup")]),
                ],
              ]),
            ]),
          ]),
          Type.list(),
        ]);

      renderList([
        loopItem(itemWithId(908), [explicitlyKeyedLi()]),
        loopItem(itemWithId(909), [explicitlyKeyedLi()]),
      ]);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        'Hologram: sibling elements share the key "1a2b3c:0#srenderer_dup", so they\'re matched by position. Give each loop item a unique :id or $key.',
      );
    });

    it("two items without a source whose elements carry the same $key are logged", () => {
      const explicitlyKeyedLi = () =>
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("li"),
          Type.list([
            Type.tuple([
              Type.bitstring("$key"),
              Type.keywordList([
                [Type.atom("text"), Type.bitstring("1a2b3c:0")],
                [
                  Type.atom("expression"),
                  Type.tuple([Type.bitstring("renderer_dup_no_source")]),
                ],
              ]),
            ]),
          ]),
          Type.list(),
        ]);

      renderList([
        loopItem(null, [explicitlyKeyedLi()]),
        loopItem(null, [explicitlyKeyedLi()]),
      ]);

      sinon.assert.calledOnce(warnStub);
    });

    it("stateful components with their own cids aren't logged", () => {
      initComponentRegistryEntry(Type.bitstring("renderer_c1"), module5);
      initComponentRegistryEntry(Type.bitstring("renderer_c2"), module5);

      const cidProp = (cid) =>
        Type.tuple([
          Type.bitstring("cid"),
          Type.keywordList([[Type.atom("text"), Type.bitstring(cid)]]),
        ]);

      renderList([
        loopItem(itemWithId(910), [component([cidProp("renderer_c1")])]),
        loopItem(itemWithId(910), [component([cidProp("renderer_c2")])]),
      ]);

      sinon.assert.notCalled(warnStub);
    });

    it("repeated keys in a server tree aren't logged", () => {
      const li = Type.tuple([
        Type.atom("element"),
        Type.bitstring("li"),
        Type.list([
          Type.tuple([
            Type.bitstring("$key"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("1a2b3c:0#i905")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderTree(Type.list([li, li]));

      sinon.assert.notCalled(warnStub);
    });
  });

  describe("refs", () => {
    const module64 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module64",
    );
    const module118 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module118",
    );
    const module119 = Type.alias(
      "Hologram.Test.Fixtures.Template.Renderer.Module119",
    );

    // <div $ref={ref}></div>
    const refElement = (ref, children = []) =>
      Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$ref"),
            Type.keywordList([[Type.atom("expression"), Type.tuple([ref])]]),
          ]),
        ]),
        Type.list(children),
      ]);

    // <Module ref={ref}>children</Module>
    const refComponent = (module, ref, children = []) =>
      Type.tuple([
        Type.atom("component"),
        module,
        Type.list([
          Type.tuple([
            Type.bitstring("ref"),
            Type.keywordList([[Type.atom("expression"), Type.tuple([ref])]]),
          ]),
        ]),
        Type.list(children),
      ]);

    const render = (dom, parentModule = null) =>
      Renderer.renderDom(
        dom,
        context,
        slots,
        defaultTarget,
        parentTagName,
        parentModule,
        null,
      );

    const duplicateMessage = (refText, writers, example) =>
      `two elements are rendered under the ref ${refText}${writers} - ` +
      `a ref names one element, so give each element a ref of its own, like ${example} for the items of a loop`;

    it("an element's ref renders no attribute and binds the element's vnode", () => {
      const search = Type.atom("search");
      const vdom = render(refElement(search));

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(vdom.data.attrs, {});

      assert.deepStrictEqual(
        Renderer.refBindings,
        new Map([
          [Type.encodeMapKey(search), {ref: search, module: null, vnode: vdom}],
        ]),
      );
    });

    it("a ref of several parts names the same ref as the tuple it makes", () => {
      // <div $ref={:message, 42}></div>
      const severalParts = Type.tuple([
        Type.atom("element"),
        Type.bitstring("div"),
        Type.list([
          Type.tuple([
            Type.bitstring("$ref"),
            Type.keywordList([
              [
                Type.atom("expression"),
                Type.tuple([Type.atom("message"), Type.integer(42)]),
              ],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const ref = Type.tuple([Type.atom("message"), Type.integer(42)]);

      assertBoxedError(
        () => render(Type.list([severalParts, refElement(ref)])),
        "Hologram.MisuseError",
        duplicateMessage("{:message, 42}", "", "{:message, 42, item.id}"),
      );
    });

    it("raises for a value that isn't an identifier", () => {
      assertBoxedError(
        () => render(refElement(Type.bitstring("search"))),
        "Hologram.MisuseError",
        '$ref takes an identifier, like :search or {:message, 42}, got: "search"',
      );
    });

    it("raises for a value that isn't an identifier, with the reason", () => {
      assertBoxedError(
        () =>
          render(refElement(Type.tuple([Type.atom("message"), Type.nil()]))),
        "Hologram.MisuseError",
        "$ref takes an identifier, like :search or {:message, 42}, got: {:message, nil} - nil, true and false can't be in an identifier",
      );
    });

    it("raises for an Elixir reference, with a hint", () => {
      const ref = Type.reference(
        NodeTable.CLIENT_NODE,
        NodeTable.clientCreation,
        [3, 2, 1],
      );

      assertBoxedError(
        () => render(refElement(ref)),
        "Hologram.MisuseError",
        "$ref takes an identifier, like :search or {:message, 42}, got: #Reference<0.1.2.3> - an element ref is an identifier, not an Elixir reference",
      );
    });

    it("raises for a built-in ref", () => {
      for (const name of ["window", "document"]) {
        assertBoxedError(
          () => render(refElement(Type.atom(name))),
          "Hologram.MisuseError",
          `:${name} is a built-in ref, so a template can't name an element with it - JS.element(:${name}) returns the ${name}`,
        );
      }
    });

    it("raises for a ref on the component a dynamic tag renders", () => {
      const node = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module1"),
        ]),
        Type.list([
          Type.tuple([
            Type.bitstring("$ref"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("search")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      assertBoxedError(
        () => render(node),
        "Hologram.MisuseError",
        "$ref can't go on the Hologram.Test.Fixtures.Template.Renderer.Module1 component a dynamic tag renders - " +
          "a component renders no element of its own, so put $ref on an element in its template " +
          "and pass the ref as a prop, like input_ref={:search}",
      );
    });

    it("a ref on the element a dynamic tag renders", () => {
      const node = Type.tuple([
        Type.atom("dynamic_tag"),
        Type.tuple([Type.bitstring("div")]),
        Type.list([
          Type.tuple([
            Type.bitstring("$ref"),
            Type.keywordList([
              [Type.atom("expression"), Type.tuple([Type.atom("search")])],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      const vdom = render(node);

      assert.strictEqual(
        Renderer.refBindings.get(Type.encodeMapKey(Type.atom("search"))).vnode,
        vdom,
      );
    });

    it("a ref on a slot, window or document tag a dynamic tag renders with children", () => {
      for (const tagName of ["slot", "window", "document"]) {
        const node = Type.tuple([
          Type.atom("dynamic_tag"),
          Type.tuple([Type.bitstring(tagName)]),
          Type.list([
            Type.tuple([
              Type.bitstring("$ref"),
              Type.keywordList([
                [Type.atom("expression"), Type.tuple([Type.atom("root")])],
              ]),
            ]),
          ]),
          Type.list([Type.tuple([Type.atom("text"), Type.bitstring("abc")])]),
        ]);

        const vdom = render(node);

        assert.strictEqual(vdom.sel, tagName);

        assert.strictEqual(
          Renderer.refBindings.get(Type.encodeMapKey(Type.atom("root"))).vnode,
          vdom,
        );

        Renderer.refBindings.clear();
      }
    });

    it("a ref on a slot, window or document tag a dynamic tag renders with children that render nothing, in content passed through a slot", () => {
      for (const tagName of ["slot", "window", "document"]) {
        // <Module148><{"window"} $ref={:root}>{%if false}abc{/if}</{"window"}></Module148>
        const node = Type.tuple([
          Type.atom("component"),
          Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module148"),
          Type.list(),
          Type.list([
            Type.tuple([
              Type.atom("dynamic_tag"),
              Type.tuple([Type.bitstring(tagName)]),
              Type.list([
                Type.tuple([
                  Type.bitstring("$ref"),
                  Type.keywordList([
                    [Type.atom("expression"), Type.tuple([Type.atom("root")])],
                  ]),
                ]),
              ]),
              Type.list([Type.nil()]),
            ]),
          ]),
        ]);

        const [vdom] = render(node);

        assert.strictEqual(vdom.sel, tagName);

        Renderer.refBindings.clear();
      }
    });

    it("raises for a ref on a tag a dynamic tag renders that the build keeps refs off", () => {
      const messages = {
        window:
          "$ref can't go on a <window> tag, which renders no element - JS.element(:window) returns the window",
        document:
          "$ref can't go on a <document> tag, which renders no element - JS.element(:document) returns the document",
        slot: "$ref can't go on a <slot> tag, which renders no element of its own - put it on an element in the slot content",
        html: "$ref can't go on the <html> tag - JS.element(:document) returns the document, whose documentElement is the <html> element",
      };

      for (const [tagName, message] of Object.entries(messages)) {
        const node = Type.tuple([
          Type.atom("dynamic_tag"),
          Type.tuple([Type.bitstring(tagName)]),
          Type.list([
            Type.tuple([
              Type.bitstring("$ref"),
              Type.keywordList([
                [Type.atom("expression"), Type.tuple([Type.atom("root")])],
              ]),
            ]),
          ]),
          Type.list(),
        ]);

        assertBoxedError(() => render(node), "Hologram.MisuseError", message);
      }
    });

    it("raises for two elements of one template under one ref", () => {
      const search = Type.atom("search");

      assertBoxedError(
        () =>
          render(Type.list([refElement(search), refElement(search)]), module64),
        "Hologram.MisuseError",
        duplicateMessage(
          ":search",
          ', both from "Hologram.Test.Fixtures.Template.Renderer.Module64"',
          "{:search, item.id}",
        ),
      );
    });

    it("raises for elements of two components under one ref", () => {
      const search = Type.atom("search");

      assertBoxedError(
        () =>
          render(
            Type.list([
              refComponent(module118, search),
              refComponent(module119, search),
            ]),
          ),
        "Hologram.MisuseError",
        duplicateMessage(
          ":search",
          ', one from "Hologram.Test.Fixtures.Template.Renderer.Module118" and one from "Hologram.Test.Fixtures.Template.Renderer.Module119"',
          "{:search, item.id}",
        ),
      );
    });

    it("names slot content after the template that supplied it", () => {
      const search = Type.atom("search");

      assertBoxedError(
        () =>
          render(
            refComponent(module118, search, [refElement(search)]),
            module64,
          ),
        "Hologram.MisuseError",
        duplicateMessage(
          ":search",
          ', one from "Hologram.Test.Fixtures.Template.Renderer.Module118" and one from "Hologram.Test.Fixtures.Template.Renderer.Module64"',
          "{:search, item.id}",
        ),
      );
    });

    it("names an element before the elements inside it", () => {
      const search = Type.atom("search");

      assertBoxedError(
        () =>
          render(
            refElement(search, [refComponent(module119, search)]),
            module64,
          ),
        "Hologram.MisuseError",
        duplicateMessage(
          ":search",
          ', one from "Hologram.Test.Fixtures.Template.Renderer.Module64" and one from "Hologram.Test.Fixtures.Template.Renderer.Module119"',
          "{:search, item.id}",
        ),
      );
    });

    it("elements under refs that differ in their keys", () => {
      const item = (id) => Type.tuple([Type.atom("item"), Type.integer(id)]);

      render(
        Type.list([
          refElement(item(1)),
          refElement(item(2)),
          refElement(Type.atom("item")),
        ]),
      );

      assert.deepStrictEqual(Array.from(Renderer.refBindings.keys()), [
        Type.encodeMapKey(item(1)),
        Type.encodeMapKey(item(2)),
        Type.encodeMapKey(Type.atom("item")),
      ]);
    });

    it("the items of a loop render under refs of their own", () => {
      const loopItem = (id) =>
        Type.tuple([
          Type.atom("loop_item"),
          Type.tuple([Type.integer(id)]),
          Type.list([
            refElement(Type.tuple([Type.atom("item"), Type.integer(id)])),
          ]),
        ]);

      render(
        Type.tuple([
          Type.atom("element"),
          Type.bitstring("ul"),
          Type.list(),
          Type.list([Type.list([loopItem(1), loopItem(2)])]),
        ]),
      );

      assert.deepStrictEqual(Array.from(Renderer.refBindings.keys()), [
        Type.encodeMapKey(Type.tuple([Type.atom("item"), Type.integer(1)])),
        Type.encodeMapKey(Type.tuple([Type.atom("item"), Type.integer(2)])),
      ]);
    });

    it("raises for an element of the page and one of its layout under one ref", () => {
      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module120"),
      );

      initComponentRegistryEntry(Type.bitstring("layout"), module118);

      assertBoxedError(
        () =>
          Renderer.renderPage(
            Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module120"),
            Type.map(),
          ),
        "Hologram.MisuseError",
        duplicateMessage(
          ":shared",
          ', one from "Hologram.Test.Fixtures.Template.Renderer.Module118" and one from "Hologram.Test.Fixtures.Template.Renderer.Module120"',
          "{:shared, item.id}",
        ),
      );
    });

    it("each page render claims its refs afresh", () => {
      render(refElement(Type.atom("search")));

      initComponentRegistryEntry(
        Type.bitstring("page"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module14"),
      );

      initComponentRegistryEntry(
        Type.bitstring("layout"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module15"),
      );

      Renderer.renderPage(
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module14"),
        Type.map(),
      );

      assert.strictEqual(Renderer.refBindings.size, 0);
    });

    it("resolves each ref to the element its vnode was patched into", () => {
      const vdom = render(refElement(Type.atom("search")));
      const element = document.createElement("div");
      vdom.elm = element;

      assert.deepStrictEqual(
        Renderer.resolveRefBindings(),
        new Map([[Type.encodeMapKey(Type.atom("search")), element]]),
      );
    });
  });

  describe("renderTree()", () => {
    const text = (str) => Type.tuple([Type.atom("text"), Type.bitstring(str)]);

    const attribute = (name, value) =>
      Type.tuple([
        Type.bitstring(name),
        Type.keywordList([[Type.atom("text"), Type.bitstring(value)]]),
      ]);

    const treeElement = (tagName, attributes = [], childrenTree = []) =>
      Type.tuple([
        Type.atom("tree_element"),
        Type.bitstring(tagName),
        Type.list(attributes),
        Type.list(childrenTree),
      ]);

    // A page tree is the document's children, so a single node is wrapped in the list one
    // always is.
    const tree = (...nodes) => Type.list(nodes);

    it("slot element a dynamic tag rendered as an element, with its children", () => {
      // <{"slot"}><span>abc</span></{"slot"}>
      const result = Renderer.renderTree(
        Renderer.decodeTree([["slot", [], [["span", [], ["abc"]]]]]),
      );

      assert.deepStrictEqual(
        result.children[0].children[0],
        vnode("slot", {attrs: {}, on: {}}, [
          vnode("span", {attrs: {}, on: {}}, ["abc"]),
        ]),
      );
    });

    it("window element a dynamic tag rendered as an element, with its children", () => {
      // <{"window"}><span>abc</span></{"window"}>
      const result = Renderer.renderTree(
        Renderer.decodeTree([["window", [], [["span", [], ["abc"]]]]]),
      );

      assert.deepStrictEqual(
        result.children[0].children[0],
        vnode("window", {attrs: {}, on: {}}, [
          vnode("span", {attrs: {}, on: {}}, ["abc"]),
        ]),
      );
    });

    it("document element a dynamic tag rendered as an element, with its children", () => {
      // <{"document"}><span>abc</span></{"document"}>
      const result = Renderer.renderTree(
        Renderer.decodeTree([["document", [], [["span", [], ["abc"]]]]]),
      );

      assert.deepStrictEqual(
        result.children[0].children[0],
        vnode("document", {attrs: {}, on: {}}, [
          vnode("span", {attrs: {}, on: {}}, ["abc"]),
        ]),
      );
    });

    it("doesn't check nesting the server already checked", () => {
      // <p><div></div></p>
      const result = Renderer.renderTree(
        tree(treeElement("p", [], [treeElement("div")])),
      );

      const p = result.children[0].children[0];

      assert.equal(p.sel, "p");
      assert.equal(p.children[0].sel, "div");
    });

    it("keys the server composed for loop items read back unchanged", () => {
      const result = Renderer.renderTree(
        tree(
          treeElement(
            "ul",
            [],
            [
              treeElement("li", [attribute("$key", "1a2b3c:0#i7#i1")]),
              treeElement("li", [attribute("$key", "1a2b3c:0#i8#i1")]),
            ],
          ),
        ),
      );

      const ul = result.children[0].children[0];

      assert.deepStrictEqual(
        ul.children.map((li) => li.key),
        ["1a2b3c:0#i7#i1", "1a2b3c:0#i8#i1"],
      );
    });

    it("a decoded trusted HTML node renders to a range", () => {
      const result = Renderer.renderTree(
        Renderer.decodeTree([["div", [], [["h", "<b>bold"]]]]),
      );

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          vnode("div", {attrs: {}, on: {}}, [
            Vdom.trustedHtmlVnode("<b>bold", null),
          ]),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("wraps a tree naming no html element in the elements a document must have", () => {
      const result = Renderer.renderTree(tree(treeElement("div")));

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, [
          vnode("div", {attrs: {}, on: {}}, []),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("takes the html element a tree names as the document root", () => {
      const treeDom = tree(
        treeElement("html", [], [treeElement("body", [], [text("abc")])]),
      );

      const result = Renderer.renderTree(treeDom);

      const expected = vnode("html", {attrs: {}, on: {}}, [
        vnode("body", {attrs: {}, on: {}}, ["abc"]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("renders the doctype a tree carries to nothing", () => {
      const treeDom = tree(
        Type.tuple([Type.atom("doctype"), Type.bitstring("html")]),
        treeElement("html", [], []),
      );

      const result = Renderer.renderTree(treeDom);

      assert.deepStrictEqual(result, vnode("html", {attrs: {}, on: {}}, []));
    });

    it("renders an element's attributes and children", () => {
      const treeDom = tree(
        treeElement("div", [attribute("class", "big")], [text("abc")]),
      );

      const result = Renderer.renderTree(treeDom);

      assert.deepStrictEqual(result.children[0].children, [
        vnode("div", {attrs: {class: "big"}, on: {}}, ["abc"]),
      ]);
    });

    it("renders an attribute with an empty value list as a boolean attribute", () => {
      const hiddenAttribute = Type.tuple([
        Type.bitstring("hidden"),
        Type.list(),
      ]);

      const treeDom = tree(treeElement("div", [hiddenAttribute]));

      const result = Renderer.renderTree(treeDom);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(result.children[0].children[0].data.attrs, {
        hidden: true,
      });
    });

    it("merges adjacent text nodes", () => {
      const treeDom = tree(
        treeElement("div", [], [text("aaa"), text("bbb"), text("ccc")]),
      );

      const result = Renderer.renderTree(treeDom);

      assert.deepStrictEqual(result.children[0].children, [
        vnode("div", {attrs: {}, on: {}}, ["aaabbbccc"]),
      ]);
    });

    it("takes an element's $key attribute as its vnode key", () => {
      const treeDom = tree(
        treeElement("div", [attribute("$key", "1a2b3c:4")], []),
      );

      const result = Renderer.renderTree(treeDom);

      const divVnode = result.children[0].children[0];

      assert.equal(divVnode.key, "1a2b3c:4");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isUndefined(divVnode.data.attrs["$key"]);
    });

    it("numbers repeated keys by occurrence", () => {
      const item = treeElement("li", [attribute("$key", "1a2b3c:4")], []);
      const treeDom = tree(treeElement("ul", [], [item, item, item]));

      const result = Renderer.renderTree(treeDom);

      const keys = result.children[0].children[0].children.map(
        (childVnode) => childVnode.key,
      );

      assert.deepStrictEqual(keys, ["1a2b3c:4", "1a2b3c:4:1", "1a2b3c:4:2"]);
    });

    it("keys a script element by the source it loads", () => {
      const treeDom = tree(
        treeElement("script", [attribute("src", "/hologram/page-abc.js")]),
      );

      const result = Renderer.renderTree(treeDom);

      assert.equal(
        result.children[0].children[0].key,
        "__hologramScript__:/hologram/page-abc.js",
      );
    });

    it("keys an inline script element by the code it holds", () => {
      const treeDom = tree(treeElement("script", [], [text("var abc = 1;")]));

      const result = Renderer.renderTree(treeDom);

      assert.equal(
        result.children[0].children[0].key,
        "__hologramScript__:var abc = 1;",
      );
    });

    it("keys a link element by what it loads", () => {
      const treeDom = tree(
        treeElement("link", [attribute("href", "/my-stylesheet.css")]),
      );

      const result = Renderer.renderTree(treeDom);

      assert.equal(
        result.children[0].children[0].key,
        "__hologramLink__:/my-stylesheet.css",
      );
    });

    it("sets up the value hooks a controlled input needs", () => {
      const treeDom = tree(
        treeElement("input", [attribute("value", "my_value")]),
      );

      const result = Renderer.renderTree(treeDom);

      const inputVnode = result.children[0].children[0];

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isUndefined(inputVnode.data.attrs.value);

      assert.isUndefined(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        inputVnode.data.attrs["data-hologram-form-input-value"],
      );

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(typeof inputVnode.data.hook.create, "function");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(typeof inputVnode.data.hook.postpatch, "function");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.isUndefined(inputVnode.data.hook.update);
    });
  });

  describe("toBitstring()", () => {
    const toBitstring = Renderer.toBitstring;

    it("is a bitstring", () => {
      const term = Bitstring.fromBytes([97, 98, 99]);
      assert.equal(toBitstring(term), term);
    });

    it("is not a bitstring", () => {
      const term = Type.integer(123);
      assert.deepStrictEqual(toBitstring(term), Type.bitstring("123"));
    });

    it("is a binary that isn't valid UTF-8", () => {
      const term = Bitstring.fromBytes([97, 0xff]);
      assert.equal(toBitstring(term), term);
    });

    it("is a non-binary bitstring", () => {
      assert.deepStrictEqual(
        toBitstring(Type.bitstring([1, 0, 1])),
        Type.bitstring("Dummy String.Chars protocol result"),
      );
    });

    it("is a term whose String.Chars result isn't valid UTF-8", () => {
      const binary = Bitstring.fromBytes([97, 0xff]);

      const stub = sinon
        .stub(globalThis.Elixir_String_Chars, "to_string/1")
        .callsFake((_term) => binary);

      try {
        assert.equal(toBitstring(Type.map()), binary);
      } finally {
        stub.restore();
      }
    });
  });

  describe("toText()", () => {
    const dummyStringCharsProtocolResult = "Dummy String.Chars protocol result";
    const toText = Renderer.toText;

    it("anonymous function", () => {
      const clauses = ["dummy_clause_1", "dummy_clause_2"];
      const context = contextFixture();
      const term = clauseFunFixture(2, clauses, context);
      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });

    describe("atom", () => {
      it("non-boolean and non-nil", () => {
        const term = Type.atom("abc");
        const result = toText(term);

        assert.equal(result, "abc");
      });

      it("true", () => {
        const term = Type.boolean(true);
        const result = toText(term);

        assert.equal(result, "true");
      });

      it("false", () => {
        const term = Type.boolean(false);
        const result = toText(term);

        assert.equal(result, "false");
      });

      it("nil", () => {
        const term = Type.nil();
        const result = toText(term);

        assert.equal(result, "");
      });
    });

    describe("bitstring", () => {
      it("binary", () => {
        const term = Bitstring.fromBytes([97, 98, 99]);
        const result = toText(term);

        assert.equal(result, "abc");
      });

      it("binary that isn't valid UTF-8", () => {
        const term = Bitstring.fromBytes([97, 0xff, 98]);

        assert.equal(toText(term), "a\uFFFDb");
      });

      it("non-binary", () => {
        const segment1 = Type.bitstringSegment(Type.integer(97), {
          type: "integer",
          size: Type.integer(6),
          unit: 1n,
        });

        const segment2 = Type.bitstringSegment(Type.integer(98), {
          type: "integer",
          size: Type.integer(4),
          unit: 1n,
        });

        const term = Bitstring.fromSegments([segment1, segment2]);
        const result = toText(term);

        assert.equal(result, dummyStringCharsProtocolResult);
      });
    });

    describe("float", () => {
      it("with a fractional part", () => {
        const term = Type.float(1.23);
        const result = toText(term);

        assert.equal(result, "1.23");
      });

      it("whole", () => {
        const term = Type.float(1.0);
        const result = toText(term);

        assert.equal(result, "1.0");
      });

      it("large", () => {
        const term = Type.float(1.0e16);
        const result = toText(term);

        assert.equal(result, "1.0e16");
      });

      it("small", () => {
        const term = Type.float(1.0e-7);
        const result = toText(term);

        assert.equal(result, "1.0e-7");
      });

      it("negative zero", () => {
        const term = Type.float(-0.0);
        const result = toText(term);

        assert.equal(result, "-0.0");
      });
    });

    it("integer", () => {
      const term = Type.integer(123);
      const result = toText(term);

      assert.equal(result, "123");
    });

    it("list", () => {
      const term = Type.charlist("abc");
      const result = toText(term);

      assert.equal(result, "abc");
    });

    it("map", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });

    it("PID", () => {
      const term = Type.pid("my_node", [0, 11, 222]);
      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });

    it("port", () => {
      const term = Type.port("my_node", [0, 11]);
      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });

    it("term whose String.Chars result isn't valid UTF-8", () => {
      const stub = sinon
        .stub(globalThis.Elixir_String_Chars, "to_string/1")
        .callsFake((_term) => Bitstring.fromBytes([97, 0xff]));

      try {
        assert.equal(toText(Type.map()), "a\uFFFD");
      } finally {
        stub.restore();
      }
    });

    it("reference", () => {
      const term = Type.reference("my_node", [0, 1, 2, 3], "server");
      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });

    it("tuple", () => {
      const term = Type.tuple([Type.integer(1), Type.integer(2)]);
      const result = toText(term);

      assert.equal(result, dummyStringCharsProtocolResult);
    });
  });

  describe("validateDeclaredState()", () => {
    const componentProxy = Interpreter.moduleProxy(
      Type.alias("Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9"),
    );

    const pageProxy = Interpreter.moduleProxy(
      Type.alias(
        "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module10",
      ),
    );

    it("declared keys", () => {
      const state = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.isUndefined(
        Renderer.validateDeclaredState(state, componentProxy, "action :x"),
      );
    });

    it("undeclared keys, the smallest one is named", () => {
      const state = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("c"), Type.integer(3)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        'state "b" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9", but action :x put it - declare it with state/2 or state/3',
      );
    });

    it("undeclared key named like a prop", () => {
      const state = Type.map([[Type.atom("label"), Type.bitstring("abc")]]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        'state "label" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9", but action :x put it - "label" is a prop, read it from component.props instead',
      );
    });

    it("undeclared key named cid", () => {
      const state = Type.map([[Type.atom("cid"), Type.bitstring("my_cid")]]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        'state "cid" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9", but action :x put it - "cid" is a prop, read it from component.props instead',
      );
    });

    it("undeclared key named like a page param", () => {
      const state = Type.map([[Type.atom("id"), Type.integer(1)]]);

      assertBoxedError(
        () => Renderer.validateDeclaredState(state, pageProxy, "action :x"),
        "Hologram.StateError",
        'state "id" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module10", but action :x put it - "id" is a param, read it from component.props instead',
      );
    });

    it("undeclared cid key of a page", () => {
      const state = Type.map([[Type.atom("cid"), Type.bitstring("my_cid")]]);

      assertBoxedError(
        () => Renderer.validateDeclaredState(state, pageProxy, "action :x"),
        "Hologram.StateError",
        'state "cid" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module10", but action :x put it - "cid" is the layout\'s cid prop, put the value under another name',
      );
    });

    it("undeclared key that isn't an atom", () => {
      const state = Type.map([[Type.bitstring("b"), Type.integer(2)]]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        'state key "b" isn\'t an atom, but action :x put it in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9" - state is declared with atom names',
      );
    });

    it("undeclared keys of different types, the smallest in term order is named", () => {
      const state = Type.map([
        [Type.bitstring("b"), Type.integer(2)],
        [Type.atom("c"), Type.integer(3)],
      ]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        'state "c" isn\'t declared in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9", but action :x put it - declare it with state/2 or state/3',
      );
    });

    it("undeclared function keys, the smallest in term order is named", () => {
      const capture = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        contextFixture(),
      );

      const closure = clauseFunFixture(1, [], contextFixture());

      const state = Type.map([
        [capture, Type.integer(1)],
        [closure, Type.integer(2)],
      ]);

      assertBoxedError(
        () =>
          Renderer.validateDeclaredState(state, componentProxy, "action :x"),
        "Hologram.StateError",
        `state key #Function<${closure.index}.${closure.oldUniq}/1 in MyModule> isn't an atom, but action :x put it in "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module9" - state is declared with atom names`,
      );
    });
  });

  describe("valueDomToBitstring()", () => {
    it("text", () => {
      const dom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("aaa")],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("aaa"));
    });

    it("expression", () => {
      const dom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("123"));
    });

    it("float expression", () => {
      const dom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.float(1.0)])],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("1.0"));
    });

    it("text, expression", () => {
      const dom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("aaa")],
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("aaa123"));
    });

    it("expression, text", () => {
      const dom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        [Type.atom("text"), Type.bitstring("aaa")],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("123aaa"));
    });

    it("text, expression, text", () => {
      const dom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("aaa")],
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        [Type.atom("text"), Type.bitstring("bbb")],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("aaa123bbb"));
    });

    it("expression, text, expression", () => {
      const dom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.integer(123)])],
        [Type.atom("text"), Type.bitstring("aaa")],
        [Type.atom("expression"), Type.tuple([Type.integer(987)])],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.deepStrictEqual(result, Type.bitstring("123aaa987"));
    });

    it("binary that isn't valid UTF-8 between texts", () => {
      const dom = Type.keywordList([
        [Type.atom("text"), Type.bitstring("a")],
        [Type.atom("expression"), Type.tuple([Bitstring.fromBytes([0xff])])],
        [Type.atom("text"), Type.bitstring("b")],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 0xff, 98]));
    });

    it("character split over two expressions", () => {
      const dom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Bitstring.fromBytes([0xc3])])],
        [Type.atom("expression"), Type.tuple([Bitstring.fromBytes([0xa9])])],
      ]);

      const result = Renderer.valueDomToBitstring(dom);

      assert.equal(Bitstring.toText(result), "é");
    });

    describe("is not escaped (client-side escaping is delegated to Snabbdom)", () => {
      it("text", () => {
        const dom = Type.keywordList([
          [Type.atom("text"), Type.bitstring("abc < xyz")],
        ]);

        const result = Renderer.valueDomToBitstring(dom);

        assert.deepStrictEqual(result, Type.bitstring("abc < xyz"));
      });

      it("expression", () => {
        const dom = Type.keywordList([
          [Type.atom("expression"), Type.tuple([Type.bitstring("abc < xyz")])],
        ]);

        const result = Renderer.valueDomToBitstring(dom);

        assert.deepStrictEqual(result, Type.bitstring("abc < xyz"));
      });

      it("mixed text and expression", () => {
        const dom = Type.keywordList([
          [Type.atom("text"), Type.bitstring("a < b")],
          [Type.atom("expression"), Type.tuple([Type.bitstring(" < c < ")])],
          [Type.atom("text"), Type.bitstring("d < e")],
        ]);

        const result = Renderer.valueDomToBitstring(dom);

        assert.deepStrictEqual(result, Type.bitstring("a < b < c < d < e"));
      });
    });
  });

  describe("queuing actions from client-side init/2", () => {
    beforeEach(() => {
      ActionQueue.entries = [];
    });

    it("does not queue action when init/2 doesn't set next action", () => {
      const cid = Type.bitstring("my_component");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias("Hologram.Test.Fixtures.Template.Renderer.Module3"),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      // Render the component - should trigger init/2 without next_action
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // Check that no action was queued
      assert.strictEqual(ActionQueue.entries.length, 0);
    });

    it("does not queue action when component is already initialized", () => {
      const cid = Type.bitstring("my_component");

      // Pre-initialize the component in registry
      const entry = componentRegistryEntryFixture({
        module: Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module1",
        ),
        state: Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
      });
      ComponentRegistry.putEntry(cid, entry);

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module1",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      // Render the component - should not trigger init/2 since already initialized
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // Check that no action was queued
      assert.strictEqual(ActionQueue.entries.length, 0);
    });

    it("queues action when init/2 sets next action", () => {
      const cid = Type.bitstring("my_component");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module1",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      // Render the component - should trigger init/2 and queue the action
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // Check that action was queued with original target preserved

      assert.strictEqual(ActionQueue.entries.length, 1);

      const queuedAction = ActionQueue.entries[0].action;

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("name"), queuedAction),
        Type.atom("test_action_from_init"),
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("target"), queuedAction),
        Type.bitstring("custom_target_from_init"),
      );

      assert.equal(ActionQueue.entries[0].epoch, PageEpochs.registryEpoch);
    });

    it("sets the current component as the target when init/2 sets next action that doesn't have target specified", () => {
      const cid = Type.bitstring("my_component");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module2",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      // Render the component - should trigger init/2 and queue the action
      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      // Check that action was queued with target added

      assert.strictEqual(ActionQueue.entries.length, 1);

      const queuedAction = ActionQueue.entries[0].action;

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("name"), queuedAction),
        Type.atom("targetless_action_from_init"),
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("target"), queuedAction),
        cid,
      );
    });

    it("raises BadMapError when init/2 sets next action that isn't a map", () => {
      const module =
        globalThis.Elixir_Hologram_Test_Fixtures_Template_Renderer_ClientOnly_Module1;

      const init = module["init/2"];

      module["init/2"] = () =>
        Type.componentStruct({nextAction: Type.atom("abc")});

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module1",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([
              [Type.atom("text"), Type.bitstring("my_component")],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      try {
        assertBoxedError(
          () =>
            Renderer.renderDom(
              node,
              context,
              slots,
              defaultTarget,
              parentTagName,
            ),
          "BadMapError",
          "expected a map, got:\n\n    :abc\n",
        );
      } finally {
        module["init/2"] = init;
      }
    });

    it("clears next_action from the component struct in the registry after queueing", () => {
      const cid = Type.bitstring("my_component");

      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module1",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

      const struct = ComponentRegistry.getComponentStruct(cid);

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("next_action"), struct),
        Type.nil(),
      );
    });

    const cid = Type.bitstring("my_component");

    const renderPutting = (...puts) => {
      const node = Type.tuple([
        Type.atom("component"),
        Type.alias(
          "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module11",
        ),
        Type.list([
          Type.tuple([
            Type.bitstring("cid"),
            Type.keywordList([[Type.atom("text"), cid]]),
          ]),
          Type.tuple([
            Type.bitstring("puts"),
            Type.keywordList([
              [
                Type.atom("expression"),
                Type.tuple([Type.list(puts.map((put) => Type.atom(put)))]),
              ],
            ]),
          ]),
        ]),
        Type.list(),
      ]);

      Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);
    };

    describe("with a command or a page", () => {
      const command = Type.commandStruct({
        name: Type.atom("command_from_init"),
      });

      const page = Type.tuple([
        Type.alias("MyPage"),
        Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
      ]);

      const initResultEntry = (nextCommand, nextPage) => ({
        action: null,
        epoch: PageEpochs.registryEpoch,
        actorKeyChanges: 0,
        needsExactCount: false,
        pendingEntry: null,
        initResult: {target: cid, nextCommand, nextPage},
      });

      const assertFieldsCleared = () => {
        const struct = ComponentRegistry.getComponentStruct(cid);

        for (const field of ["next_action", "next_command", "next_page"]) {
          assert.deepStrictEqual(
            Erlang_Maps["get/2"](Type.atom(field), struct),
            Type.nil(),
          );
        }
      };

      it("queues the command", () => {
        renderPutting("command");

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(command, Type.nil()),
        ]);

        assertFieldsCleared();
      });

      it("queues the page", () => {
        renderPutting("page");

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(Type.nil(), page),
        ]);

        assertFieldsCleared();
      });

      it("queues the command and the page before the action", () => {
        renderPutting("action", "command", "page");

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(command, page),
          {
            action: Type.actionStruct({
              name: Type.atom("action_from_init"),
              target: cid,
            }),
            epoch: PageEpochs.registryEpoch,
            actorKeyChanges: 0,
            needsExactCount: false,
            pendingEntry: null,
          },
        ]);

        assertFieldsCleared();
      });
    });

    describe("during the served state's render", () => {
      let scheduleStub;

      beforeEach(() => {
        scheduleStub = sinon.stub(ActionScheduler, "schedule");
        Renderer.isServedStateRender = true;
      });

      afterEach(() => {
        Renderer.isServedStateRender = false;
        scheduleStub.restore();
      });

      for (const put of ["action", "command", "delayed_action", "page"]) {
        it(`queues nothing for the ${put.replace("_", " ")} put in init/2`, () => {
          renderPutting(put);

          // The component did run its init/2.
          assert.isNotNull(ComponentRegistry.getComponentStruct(cid));

          assert.deepStrictEqual(ActionQueue.entries, []);
          sinon.assert.notCalled(scheduleStub);
        });
      }
    });

    // A delay in init/2 means "this long after the render", and an entry runs as soon as it can.
    it("schedules a delayed action instead of queueing it", () => {
      const scheduleActionStub = sinon.stub(ActionScheduler, "schedule");

      try {
        const cid = Type.bitstring("my_component");

        const node = Type.tuple([
          Type.atom("component"),
          Type.alias(
            "Hologram.Test.Fixtures.Template.Renderer.ClientOnly.Module4",
          ),
          Type.list([
            Type.tuple([
              Type.bitstring("cid"),
              Type.keywordList([[Type.atom("text"), cid]]),
            ]),
          ]),
          Type.list(),
        ]);

        Renderer.renderDom(node, context, slots, defaultTarget, parentTagName);

        sinon.assert.calledOnce(scheduleActionStub);

        const [scheduledAction, epoch] = scheduleActionStub.firstCall.args;

        assert.deepStrictEqual(
          Erlang_Maps["get/2"](Type.atom("name"), scheduledAction),
          Type.atom("delayed_action_from_init"),
        );

        assert.deepStrictEqual(
          Erlang_Maps["get/2"](Type.atom("target"), scheduledAction),
          cid,
        );

        assert.equal(epoch, PageEpochs.registryEpoch);
        assert.strictEqual(ActionQueue.entries.length, 0);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });
});
