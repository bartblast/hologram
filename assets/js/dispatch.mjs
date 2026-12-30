"use strict";

import Bitstring from "./bitstring.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Interpreter from "./interpreter.mjs";
import JsInterop from "./js_interop.mjs";
import Renderer from "./renderer.mjs";
import Type from "./type.mjs";

// What an event binding makes when its event fires - an action, run on the client, or a
// command, run on the server. The class parses the binding's spec into the boxed struct the
// runtime dispatches, in each of the syntaxes a template may write it in.
//
// Named for what it produces rather than what it is: "operation" is the data layer's word for
// a policy verb (`can?(user, :archive, doc)`), and since the permission check is evaluated on
// the client both senses would otherwise live in one bundle.
export default class Dispatch {
  #defaultTarget;
  #eventParam;
  #specDom;

  static fromSpecDom(specDom, defaultTarget, eventParam) {
    const dispatch = new Dispatch();

    dispatch.#defaultTarget = defaultTarget;
    dispatch.#eventParam = eventParam;
    dispatch.#specDom = specDom;

    if (Dispatch.#isTextSyntax(specDom)) {
      dispatch.#constructFromTextSyntaxSpec();
    } else if (Dispatch.#isExpressionShorthandSyntax(specDom)) {
      dispatch.#constructFromExpressionShorthandSyntaxSpec();
    } else if (Dispatch.#isExpressionLonghandSyntax(specDom)) {
      return dispatch.#constructFromExpressionLonghandSyntaxSpec(specDom);
    } else {
      dispatch.#constructFromMultiChunkSyntaxSpec();
    }

    return Type.actionStruct({
      name: dispatch.name,
      params: dispatch.params,
      target: dispatch.target,
      delay: dispatch.delay,
    });
  }

  // Deps: [:maps.get/2]
  static isAction(dispatch) {
    return (
      Type.atomToString(
        Erlang_Maps["get/2"](Type.atom("__struct__"), dispatch),
      ) === "Elixir.Hologram.Component.Action"
    );
  }

  // An event binding is disabled when its dispatch name resolves to nil: the whole value
  // (e.g. $click={nil}), the shorthand name slot (e.g. $click={nil, a: 1}), or the longhand
  // action/command key (e.g. $click={action: nil}). The longhand branch mirrors the name
  // resolution in #constructFromExpressionLonghandSyntaxSpec, so this predicate and the
  // dispatch itself can never disagree on which key names it.
  static isDisabled(specDom) {
    if (Dispatch.#isExpressionShorthandSyntax(specDom)) {
      return Type.isNil(Type.tupleGet(Dispatch.#expression(specDom), 0));
    }

    if (Dispatch.#isExpressionLonghandSyntax(specDom)) {
      const specKeywordList = Type.tupleGet(Dispatch.#expression(specDom), 0);

      const actionName = Interpreter.accessKeywordListElement(
        specKeywordList,
        Type.atom("action"),
      );

      const name =
        actionName !== null
          ? actionName
          : Interpreter.accessKeywordListElement(
              specKeywordList,
              Type.atom("command"),
            );

      return name === null || Type.isNil(name);
    }

    return false;
  }

  // An event binding whose operation name resolves to true (e.g. $click={true}, or $focus={@x}
  // with @x true) names no action or command. false is deliberately not judged here - whether it
  // should disable the binding the way nil does is a separate question.
  static isTrue(specDom) {
    return (
      Dispatch.#isExpressionShorthandSyntax(specDom) &&
      Type.isTrue(Type.tupleGet(Dispatch.#expression(specDom), 0))
    );
  }

  // Deps: [:maps.from_list/1, :maps.put/3]
  #buildParamsMap(paramsKeywordList) {
    this.params = Erlang_Maps["put/3"](
      Type.atom("event"),
      this.#eventParam,
      Erlang_Maps["from_list/1"](paramsKeywordList),
    );
  }

  // Example: $click={action: :my_action, target: "my_target", params: %{a: 1, b: 2}}
  // Spec DOM: [expression: {[action: :my_action, target: "my_target", params: %{a: 1, b: 2}]}],
  // which is equivalent to [{:expression, {[{:action, :my_action}, {:target, "my_target"}, {:params, %{a: 1, b: 2}}]}}]
  // Deps: [:maps.put/3]
  #constructFromExpressionLonghandSyntaxSpec(specDom) {
    const specKeywordList = Type.tupleGet(Dispatch.#expression(specDom), 0);

    const actionName = Interpreter.accessKeywordListElement(
      specKeywordList,
      Type.atom("action"),
    );

    const name =
      actionName !== null
        ? actionName
        : Interpreter.accessKeywordListElement(
            specKeywordList,
            Type.atom("command"),
          );

    const params = Erlang_Maps["put/3"](
      Type.atom("event"),
      this.#eventParam,
      Interpreter.accessKeywordListElement(
        specKeywordList,
        Type.atom("params"),
        Type.map(),
      ),
    );

    const target = Interpreter.accessKeywordListElement(
      specKeywordList,
      Type.atom("target"),
      this.#defaultTarget,
    );

    const delay = Interpreter.accessKeywordListElement(
      specKeywordList,
      Type.atom("delay"),
      Type.integer(0),
    );

    if (actionName !== null) {
      return Type.actionStruct({
        name: name,
        params: params,
        target: target,
        delay: delay,
      });
    } else {
      if (!Interpreter.isStrictlyEqual(delay, Type.integer(0))) {
        throw new HologramInterpreterError(
          "Command delay is not yet implemented in Hologram",
          {isUnported: true},
        );
      }

      return Type.commandStruct({name: name, params: params, target: target});
    }
  }

  // Example: $click={:my_action, a: 1, b: 2}
  // Spec DOM: [expression: {:my_action, a: 1, b: 2}],
  // which is equivalent to [{:expression, {:my_action, [{:a, 1}, {:b, 2}]}}]
  #constructFromExpressionShorthandSyntaxSpec() {
    const expression = Dispatch.#expression(this.#specDom);

    this.name = Type.tupleGet(expression, 0);
    this.target = this.#defaultTarget;
    this.delay = Type.integer(0);

    const paramsKeywordList =
      Type.tupleSize(expression) > 1
        ? Type.tupleGet(expression, 1)
        : Type.keywordList();

    this.#buildParamsMap(paramsKeywordList);
  }

  // Example: $click="aaa{123}bbb"
  // Spec DOM: [text: "aaa", expression: {123}, text: "bbb"],
  // which is equivalent to [{:text, "aaa"}, {:expression, {123}}, {:text, "bbb"}]
  // Deps: [:erlang._binary_atom_text/2]
  #constructFromMultiChunkSyntaxSpec() {
    const nameBitstring = Renderer.valueDomToBitstring(this.#specDom);
    const nameText = Bitstring.toText(nameBitstring);

    // A value in the name can hold bytes that aren't valid UTF-8, which no atom can have. Raises what
    // binary_to_atom/2 raises, which for a name that is too long as well is system_limit. The empty
    // caller keeps the running function's frame in the stacktrace, see JsInterop.atomFromName().
    if (nameText === false) {
      const encoding = Type.atom("utf8");

      Interpreter.raiseBifError(
        Erlang["_binary_atom_text/2"](nameBitstring, encoding).error,
        "erlang",
        "binary_to_atom",
        [nameBitstring, encoding],
        undefined,
        null,
        {},
      );
    }

    this.name = JsInterop.atomFromName(nameText);
    this.params = Type.map([[Type.atom("event"), this.#eventParam]]);
    this.target = this.#defaultTarget;
    this.delay = Type.integer(0);
  }

  // Example: $click="my_action"
  // Spec DOM: [text: "my_action"], which is equivalent to [{:text, "my_action"}]
  #constructFromTextSyntaxSpec() {
    const nameBitstring = Type.tupleGet(Type.listHead(this.#specDom), 1);
    const nameText = Bitstring.toText(nameBitstring);

    this.name = JsInterop.atomFromName(nameText);
    this.params = Type.map([[Type.atom("event"), this.#eventParam]]);
    this.target = this.#defaultTarget;
    this.delay = Type.integer(0);
  }

  // The expression tuple of a spec DOM that is a single {:expression, tuple} node.
  static #expression(specDom) {
    return Type.tupleGet(Type.listHead(specDom), 1);
  }

  // The first element of the expression tuple of a spec DOM that is a single
  // {:expression, tuple} node, or null for any other spec DOM.
  // An empty expression tuple gives undefined, so the syntax checks throw on it.
  static #expressionHead(specDom) {
    if (!Dispatch.#isSingleNodeOfKind(specDom, "expression")) {
      return null;
    }

    return Type.tupleGet(Dispatch.#expression(specDom), 0);
  }

  // Example: $click={action: :my_action, target: "my_target", params: %{a: 1, b: 2}}
  // Spec DOM: [expression: {[action: :my_action, target: "my_target", params: %{a: 1, b: 2}]}],
  // which is equivalent to [{:expression, {[{:action, :my_action}, {:target, "my_target"}, {:params, %{a: 1, b: 2}}]}}]
  static #isExpressionLonghandSyntax(specDom) {
    const head = Dispatch.#expressionHead(specDom);

    return head !== null && Type.isList(head);
  }

  // Example: $click={:my_action, a: 1, b: 2}
  // Spec DOM: [expression: {:my_action, a: 1, b: 2}],
  // which is equivalent to [{:expression, {:my_action, [{:a, 1}, {:b, 2}]}}]
  static #isExpressionShorthandSyntax(specDom) {
    const head = Dispatch.#expressionHead(specDom);

    return head !== null && Type.isAtom(head);
  }

  static #isSingleNodeOfKind(specDom, kind) {
    return (
      Type.listLength(specDom) === 1 &&
      Type.atomToString(Type.tupleGet(Type.listHead(specDom), 0)) === kind
    );
  }

  // Example: $click="my_action"
  // Spec DOM: [text: "my_action"], which is equivalent to [{:text, "my_action"}]
  static #isTextSyntax(specDom) {
    return Dispatch.#isSingleNodeOfKind(specDom, "text");
  }
}
