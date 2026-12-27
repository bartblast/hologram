"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import ClickHold from "../../assets/js/click_hold.mjs";
import Client from "../../assets/js/client.mjs";
import FocusEvent from "../../assets/js/events/focus_event.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PagePrefetch from "../../assets/js/page_prefetch.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";

defineRuntimeGlobals();

const cid1 = Type.bitstring("my_component_1");
const module7 = Type.alias("Hologram.Test.Fixtures.Module7");

describe("UiEvents", () => {
  describe("handle()", () => {
    let executeActionStub,
      clientSendCommandStub,
      loadStub,
      originalNavigationCount,
      prefetchStub,
      scheduleActionStub;

    const actionSpecDom = Type.keywordList([
      [Type.atom("text"), Type.bitstring("my_action")],
    ]);

    // Example: $click={nil}
    const disabledSpecDom = Type.keywordList([
      [Type.atom("expression"), Type.tuple([Type.nil()])],
    ]);

    // Example: $click={command: :my_command}
    // Spec DOM: [expression: {[command: :my_command]}],
    // which is equivalent to [{:expression, {[{:command, :my_command}]}}]
    const commandSpecDom = Type.keywordList([
      [
        Type.atom("expression"),
        Type.tuple([
          Type.keywordList([[Type.atom("command"), Type.atom("my_command")]]),
        ]),
      ],
    ]);

    const defaultTarget = cid1;
    const eventType = "click";

    // What commandSpecDom dispatches for notIgnoredEvent below.
    const expectedCommand = Type.commandStruct({
      name: Type.atom("my_command"),
      params: Type.map([
        [
          Type.atom("event"),
          Type.map([
            [Type.atom("client_x"), Type.float(10)],
            [Type.atom("client_y"), Type.float(20)],
            [Type.atom("movement_x"), Type.float(5)],
            [Type.atom("movement_y"), Type.float(15)],
            [Type.atom("offset_x"), Type.float(30)],
            [Type.atom("offset_y"), Type.float(40)],
            [Type.atom("page_x"), Type.float(1)],
            [Type.atom("page_y"), Type.float(2)],
            [Type.atom("pointer_type"), Type.atom("mouse")],
            [Type.atom("screen_x"), Type.float(100)],
            [Type.atom("screen_y"), Type.float(200)],
          ]),
        ],
      ]),
      target: defaultTarget,
    });

    const notIgnoredEvent = {
      button: 0,
      clientX: 10,
      clientY: 20,
      isPrimary: true,
      movementX: 5,
      movementY: 15,
      offsetX: 30,
      offsetY: 40,
      pageX: 1,
      pageY: 2,
      pointerType: "mouse",
      screenX: 100,
      screenY: 200,
      preventDefault: () => null,
      target: {id: "dummy_node"},
    };

    beforeEach(() => {
      originalNavigationCount = Navigation.count;

      clientSendCommandStub = sinon
        .stub(Client, "sendCommand")
        .callsFake((_command) => null);

      executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      loadStub = sinon
        .stub(PagePrefetch, "load")
        .callsFake((_action, _eventTargetNode) => null);

      prefetchStub = sinon
        .stub(PagePrefetch, "prefetch")
        .callsFake((_action, _eventTargetNode) => null);

      scheduleActionStub = sinon
        .stub(ActionScheduler, "schedule")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      ClickHold.release();

      Client.sendCommand.restore();
      ActionRunner.execute.restore();
      PagePrefetch.load.restore();
      PagePrefetch.prefetch.restore();
      ActionScheduler.schedule.restore();

      // A dispatch made mid-transition waits in the queue, and would be ahead of the next test's.
      ActionQueue.entries = [];

      Navigation.count = originalNavigationCount;
    });

    it("event is ignored", () => {
      const ignoredEvent = {
        clientX: 10,
        clientY: 20,
        movementX: 5,
        movementY: 15,
        offsetX: 30,
        offsetY: 40,
        pageX: 1,
        pageY: 2,
        pointerType: "mouse",
        screenX: 100,
        screenY: 200,
        ctrlKey: true,
        preventDefault: () => null,
      };

      UiEvents.handle(ignoredEvent, eventType, actionSpecDom, defaultTarget);

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(loadStub);
      sinon.assert.notCalled(prefetchStub);
      sinon.assert.notCalled(scheduleActionStub);
    });

    // A focus or blur the runtime causes while applying $focused or autofocus reports nothing
    // back: the state already says where focus is.
    describe("while the runtime moves focus", () => {
      beforeEach(() => {
        FocusEvent.isRuntimeFocusChange = true;
      });

      afterEach(() => {
        FocusEvent.isRuntimeFocusChange = false;
      });

      it("ignores a blur event", () => {
        assert.isNull(
          UiEvents.handle(
            notIgnoredEvent,
            "blur",
            actionSpecDom,
            defaultTarget,
          ),
        );
      });

      it("ignores a focus event", () => {
        assert.isNull(
          UiEvents.handle(
            notIgnoredEvent,
            "focus",
            actionSpecDom,
            defaultTarget,
          ),
        );
      });

      // A field that loses focus can fire change for what the user typed into it, which is the
      // user's doing and has to reach its binding.
      it("still dispatches an event of another kind", () => {
        const input = {tagName: "INPUT", type: "text", value: "abc"};
        const changeEvent = {currentTarget: input, target: input};

        const dispatch = UiEvents.handle(
          changeEvent,
          "change",
          actionSpecDom,
          defaultTarget,
        );

        assert.isFunction(dispatch);
      });
    });

    describe("binding that evaluates to a boolean", () => {
      // Example: $click={true}
      const trueSpecDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
      ]);

      // Example: $click={false}
      const falseSpecDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
      ]);

      it("raises for true", () => {
        assert.throw(
          () =>
            UiEvents.handle(
              notIgnoredEvent,
              eventType,
              trueSpecDom,
              defaultTarget,
            ),
          HologramRuntimeError,
          "an event binding evaluated to true, which is not an action or command name",
        );

        sinon.assert.notCalled(executeActionStub);
      });

      it("adds the $focused hint for a focus binding", () => {
        assert.throw(
          () =>
            UiEvents.handle(
              notIgnoredEvent,
              "focus",
              trueSpecDom,
              defaultTarget,
            ),
          HologramRuntimeError,
          "an event binding evaluated to true, which is not an action or command name - to control focus, use $focused",
        );
      });

      // Whether false should disable the binding the way nil does is a separate question, so it
      // dispatches as it always did: as an action named false.
      it("leaves false to dispatch as it did", () => {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          falseSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnce(executeActionStub);

        const action = executeActionStub.firstCall.args[0];

        assert.deepStrictEqual(
          Type.mapGet(action, Type.atom("name")),
          Type.atom("false"),
        );
      });
    });

    it("regular action without delay", () => {
      const dispatch = UiEvents.handle(
        notIgnoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(loadStub);
      sinon.assert.notCalled(prefetchStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map([
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        expectedAction,
        0,
        0,
      );
      sinon.assert.notCalled(scheduleActionStub);
    });

    // The window a forward navigation opens: the destination's markup is on screen and clickable
    // while the registry still answers for the page being left, so the click waits for the mount
    // rather than resolving against a page that never carried the button.
    it("holds a click that lands while the destination is still mounting", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageEpochs.domEpoch = 1;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);

        // A held click and a dropped one both leave ActionRunner.execute uncalled. The absence of the
        // warning is what says this one is waiting for its page.
        sinon.assert.notCalled(warnStub);
      } finally {
        PageEpochs.domEpoch = 0;
        warnStub.restore();
      }
    });

    // The mirror window, opened by a history restoration: the registry has moved on to the page
    // being restored while the page the user clicked is still on screen, so the click is aimed at
    // a page that has been left and nothing can answer for it.
    it("drops a click from a page a restore has moved past", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageEpochs.registryEpoch = 1;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        PageEpochs.registryEpoch = 0;
        warnStub.restore();
      }
    });

    // The whole reason the stamp is read when the event fires rather than when the dispatch runs:
    // a debounce or a throttle can hold a dispatch across a navigation, and it still belongs to
    // the page the user was looking at. Reading the epoch late would silently re-home it to
    // whatever page is on screen by then.
    it("stamps a deferred dispatch with the page the event happened on", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        // A navigation between the event and the dispatch it was held back from.
        PageEpochs.domEpoch = 1;

        dispatch();

        // Dropped, because it belongs to the page that has been left. Read late, the stamp would
        // have matched the destination and this would have been held for its mount instead.
        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        PageEpochs.domEpoch = 0;
        warnStub.restore();
      }
    });

    // A debounce or a throttle can hold a dispatch while someone logs in or out. It was made as the
    // user the event happened for, so it is stamped with that user, not the one the timer fires for.
    describe("a change of the logged-in user before a deferred dispatch", () => {
      let actorKeyChanges, warnStub;

      beforeEach(() => {
        actorKeyChanges = 0;
        Hologram.dataLayer = {actorKeyChanges: () => actorKeyChanges};
        warnStub = sinon.stub(console, "warn");
      });

      afterEach(() => {
        Hologram.dataLayer = null;
        warnStub.restore();
      });

      it("drops the action", () => {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        actorKeyChanges = 1;
        dispatch();

        sinon.assert.notCalled(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":my_action",
        );
      });

      it("drops the command", () => {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        actorKeyChanges = 1;
        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
          ":my_command",
        );
      });

      it("sends the command when the user didn't change", () => {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          0,
        );

        sinon.assert.notCalled(warnStub);
      });
    });

    it("regular action with delay", () => {
      const delayedActionSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_delayed_action")],
              [Type.atom("delay"), Type.integer(500)],
            ]),
          ]),
        ],
      ]);

      const dispatch = UiEvents.handle(
        notIgnoredEvent,
        eventType,
        delayedActionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(loadStub);
      sinon.assert.notCalled(prefetchStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_delayed_action"),
        params: Type.map([
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
        delay: Type.integer(500),
      });

      // The epoch is the page the user acted on, recorded when the event fired rather than when
      // the delay elapses.
      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        expectedAction,
        PageEpochs.domEpoch,
        0,
      );

      sinon.assert.notCalled(executeActionStub);
    });

    it("navigate to prefetched page action", () => {
      // Spec DOM: [expression: {[action: :__load_prefetched_page__, params: %{to: MyPage}]}],
      // which is equivalent to [{:expression, {[{:action, :__load_prefetched_page__}, {:params, %{to: MyPage}}]}}]
      const actionSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("__load_prefetched_page__")],
              [
                Type.atom("params"),
                Type.map([[Type.atom("to"), Type.alias("MyPage")]]),
              ],
            ]),
          ]),
        ],
      ]);

      const dispatch = UiEvents.handle(
        notIgnoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(prefetchStub);
      sinon.assert.notCalled(scheduleActionStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("__load_prefetched_page__"),
        params: Type.map([
          [Type.atom("to"), Type.alias("MyPage")],
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        loadStub,
        expectedAction,
        notIgnoredEvent.target,
      );
    });

    describe("prefetch page action", () => {
      // Spec DOM: [expression: {[action: :__prefetch_page__, params: %{to: MyPage}]}],
      // which is equivalent to [{:expression, {[{:action, :__prefetch_page__}, {:params, %{to: MyPage}}]}}]
      const prefetchSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("__prefetch_page__")],
              [
                Type.atom("params"),
                Type.map([[Type.atom("to"), Type.alias("MyPage")]]),
              ],
            ]),
          ]),
        ],
      ]);

      // The presses that can't become a click that navigates.
      const notNavigatingPresses = [
        ["a middle button press", {button: 1}],
        ["a right button press", {button: 2}],
        ["a press with alt held", {altKey: true}],
        ["a press with ctrl held", {ctrlKey: true}],
        ["a press with meta held", {metaKey: true}],
        ["a press with shift held", {shiftKey: true}],
        [
          "a press of a second finger",
          {isPrimary: false, pointerType: "touch"},
        ],
      ];

      it("runs for a plain mouse press", () => {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          "pointerdown",
          prefetchSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);
        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(loadStub);
        sinon.assert.notCalled(scheduleActionStub);

        const expectedAction = Type.actionStruct({
          name: Type.atom("__prefetch_page__"),
          params: Type.map([
            [Type.atom("to"), Type.alias("MyPage")],
            [
              Type.atom("event"),
              Type.map([
                [Type.atom("client_x"), Type.float(10)],
                [Type.atom("client_y"), Type.float(20)],
                [Type.atom("movement_x"), Type.float(5)],
                [Type.atom("movement_y"), Type.float(15)],
                [Type.atom("offset_x"), Type.float(30)],
                [Type.atom("offset_y"), Type.float(40)],
                [Type.atom("page_x"), Type.float(1)],
                [Type.atom("page_y"), Type.float(2)],
                [Type.atom("pointer_type"), Type.atom("mouse")],
                [Type.atom("screen_x"), Type.float(100)],
                [Type.atom("screen_y"), Type.float(200)],
              ]),
            ],
          ]),
          target: defaultTarget,
        });

        sinon.assert.calledOnceWithExactly(
          prefetchStub,
          expectedAction,
          notIgnoredEvent.target,
        );
      });

      it("runs for a press of the first finger", () => {
        const dispatch = UiEvents.handle(
          {...notIgnoredEvent, pointerType: "touch"},
          "pointerdown",
          prefetchSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnce(prefetchStub);
      });

      for (const [name, eventProps] of notNavigatingPresses) {
        it(`doesn't run for ${name}`, () => {
          const dispatch = UiEvents.handle(
            {...notIgnoredEvent, ...eventProps},
            "pointerdown",
            prefetchSpecDom,
            defaultTarget,
          );

          dispatch();

          sinon.assert.notCalled(prefetchStub);
        });

        it(`leaves an app's own action to run for ${name}`, () => {
          const dispatch = UiEvents.handle(
            {...notIgnoredEvent, ...eventProps},
            "pointerdown",
            actionSpecDom,
            defaultTarget,
          );

          dispatch();

          sinon.assert.calledOnce(executeActionStub);
        });
      }
    });

    it("command", () => {
      const dispatch = UiEvents.handle(
        notIgnoredEvent,
        eventType,
        commandSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(loadStub);
      sinon.assert.notCalled(prefetchStub);
      sinon.assert.notCalled(scheduleActionStub);

      sinon.assert.calledOnceWithExactly(
        clientSendCommandStub,
        expectedCommand,
        0,
      );
    });

    // The reply's actions carry this stamp, so they are dropped if the page the user clicked on
    // has been left by the time they land.
    it("sends a command stamped with the page the event happened on", () => {
      try {
        PageEpochs.domEpoch = 2;
        PageEpochs.registryEpoch = 2;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          2,
        );
      } finally {
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // A statement about the registries, not a scenario the browser reaches: the markup a forward
    // navigation patches in carries no bindings until the mount wires them. What it pins is that
    // a command is never built from a registry that answers for another page than the one on
    // screen.
    it("drops a command dispatched while the destination is still mounting", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageEpochs.domEpoch = 1;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        PageEpochs.domEpoch = 0;
        warnStub.restore();
      }
    });

    // The mount that follows a history restore counts the restored page as the mounted one from
    // its start, but the left page's markup, with its bindings, stays on screen until the mount's
    // first render replaces it a frame later. A click on it in that frame carries the restored
    // page's epoch.
    it("drops a command dispatched before the mount's first render", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageMount.isMounting = true;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        PageMount.isMounting = false;
        warnStub.restore();
      }
    });

    // The mirror window, opened by a history restoration: the registry has moved on to the page
    // being restored while the page the user clicked is still on screen, so the command comes from
    // a page that has been left and is not sent at all.
    it("drops a command from a page a restore has moved past", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageEpochs.registryEpoch = 1;

        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        PageEpochs.registryEpoch = 0;
        warnStub.restore();
      }
    });

    // A debounce or a throttle can hold the dispatch across a navigation. The command still
    // belongs to the page the user was looking at, which has been left by the time it fires.
    it("drops a deferred command whose page was left before it fired", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        const dispatch = UiEvents.handle(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        // A navigation between the event and the dispatch it was held back from.
        PageEpochs.domEpoch = 1;

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        PageEpochs.domEpoch = 0;
        warnStub.restore();
      }
    });

    it("does not prevent default when isDefaultAllowed is true", () => {
      // KeyboardEvent.isDefaultAllowed is true
      const preventDefault = sinon.spy();

      const keyboardEvent = {
        altKey: false,
        code: "Enter",
        ctrlKey: false,
        key: "Enter",
        metaKey: false,
        repeat: false,
        shiftKey: false,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = UiEvents.handle(
        keyboardEvent,
        "keydown",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("prevents default when isDefaultAllowed is false", () => {
      // SubmitEvent.isDefaultAllowed is false, so a native form submit is prevented by default

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      UiEvents.handle(submitEvent, "submit", actionSpecDom, defaultTarget);

      sinon.assert.calledOnce(preventDefault);
    });

    it("allows the default when allowDefault is set", () => {
      // The binding's allow_default modifier opts out of the framework preventDefault, even for
      // an isDefaultAllowed: false event like submit.

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      const dispatch = UiEvents.handle(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
        true,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("prevents the default of a drop", () => {
      // DropEvent.isDefaultAllowed is false, so the browser doesn't open the dropped file or link

      const preventDefault = sinon.spy();

      const dropEvent = {
        type: "drop",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      UiEvents.handle(dropEvent, "drop", actionSpecDom, defaultTarget);

      sinon.assert.calledOnce(preventDefault);
    });

    it("allows the default of a drop when allowDefault is set", () => {
      const preventDefault = sinon.spy();

      const dropEvent = {
        type: "drop",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = UiEvents.handle(
        dropEvent,
        "drop",
        actionSpecDom,
        defaultTarget,
        true,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("doesn't prevent the default of a dragstart", () => {
      // DragEvent.isDefaultAllowed is true, since a dragstart's default starts the drag

      const preventDefault = sinon.spy();

      const dragStartEvent = {
        type: "dragstart",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = UiEvents.handle(
        dragStartEvent,
        "dragstart",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("puts the placeholder on a dragstart and leaves it out of the payload", () => {
      // DragEvent.prepareEvent puts the placeholder a drag needs to start in Firefox.

      const items = [];
      const types = [];

      const dataTransfer = {
        dropEffect: "none",
        effectAllowed: "uninitialized",
        getData: () => "hologram",
        items,
        setData: sinon.spy((type) => {
          items.push({kind: "string", type});
          types.push(type);
        }),
        types,
      };

      const dragStartEvent = {
        ...notIgnoredEvent,
        type: "dragstart",
        dataTransfer,
      };

      const dispatch = UiEvents.handle(
        dragStartEvent,
        "dragstart",
        commandSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.calledOnceWithExactly(
        dataTransfer.setData,
        "application/x-hologram",
        "hologram",
      );

      const dataTransferDetails = Type.map([
        [Type.atom("data"), Type.map()],
        [Type.atom("drop_effect"), Type.atom("none")],
        [
          Type.atom("effects_allowed"),
          Type.map([
            [Type.atom("copy"), Type.boolean(true)],
            [Type.atom("link"), Type.boolean(true)],
            [Type.atom("move"), Type.boolean(true)],
          ]),
        ],
        [Type.atom("files"), Type.list()],
        [Type.atom("items"), Type.list()],
        [Type.atom("types"), Type.list()],
      ]);

      const expectedEvent = Type.map([
        [Type.atom("client_x"), Type.float(10)],
        [Type.atom("client_y"), Type.float(20)],
        [Type.atom("data_transfer"), dataTransferDetails],
        [Type.atom("movement_x"), Type.float(5)],
        [Type.atom("movement_y"), Type.float(15)],
        [Type.atom("offset_x"), Type.float(30)],
        [Type.atom("offset_y"), Type.float(40)],
        [Type.atom("page_x"), Type.float(1)],
        [Type.atom("page_y"), Type.float(2)],
        [Type.atom("screen_x"), Type.float(100)],
        [Type.atom("screen_y"), Type.float(200)],
      ]);

      sinon.assert.calledOnceWithExactly(
        clientSendCommandStub,
        Type.commandStruct({
          name: Type.atom("my_command"),
          params: Type.map([[Type.atom("event"), expectedEvent]]),
          target: defaultTarget,
        }),
        0,
      );
    });

    it("doesn't prepare a dragstart for a disabled binding", () => {
      // A nil $drag_start leaves the drag alone, so it doesn't start in Firefox.

      const dataTransfer = {setData: sinon.spy(), types: []};

      const dragStartEvent = {
        type: "dragstart",
        dataTransfer,
        preventDefault: () => null,
        target: {id: "dummy_node"},
      };

      UiEvents.handle(
        dragStartEvent,
        "dragstart",
        disabledSpecDom,
        defaultTarget,
      );

      sinon.assert.notCalled(dataTransfer.setData);
    });

    it("prevents the default when forcePreventDefault is set", () => {
      // The binding's prevent_default modifier forces the framework preventDefault, even for an
      // isDefaultAllowed: true event like keydown.

      const preventDefault = sinon.spy();

      const keyboardEvent = {
        altKey: false,
        code: "Enter",
        ctrlKey: false,
        key: "Enter",
        metaKey: false,
        repeat: false,
        shiftKey: false,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = UiEvents.handle(
        keyboardEvent,
        "keydown",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("does not stop propagation by default", () => {
      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      const dispatch = UiEvents.handle(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(stopPropagation);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("stops propagation when stopPropagation is set", () => {
      // The binding's stop_propagation modifier stops the event from bubbling past the bound
      // element while the action still dispatches.

      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      const dispatch = UiEvents.handle(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(stopPropagation);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("does not stop propagation when the event is ignored", () => {
      // ClickEvent ignores a Ctrl+click, so the event edge work doesn't run for it.

      const stopPropagation = sinon.spy();

      const ignoredEvent = {
        clientX: 10,
        clientY: 20,
        movementX: 5,
        movementY: 15,
        offsetX: 30,
        offsetY: 40,
        pageX: 1,
        pageY: 2,
        pointerType: "mouse",
        screenX: 100,
        screenY: 200,
        ctrlKey: true,
        preventDefault: () => null,
        stopPropagation,
      };

      UiEvents.handle(
        ignoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      sinon.assert.notCalled(stopPropagation);
    });

    it("tolerates an event payload without a stopPropagation method", () => {
      // A resize binding's ResizeObserverEntry is not a DOM event and has no stopPropagation
      // method, so the call is skipped instead of crashing.

      const resizeObserverEntry = {
        target: {},
        borderBoxSize: [{blockSize: 10, inlineSize: 20}],
        contentBoxSize: [{blockSize: 8, inlineSize: 18}],
        devicePixelContentBoxSize: [{blockSize: 20, inlineSize: 40}],
      };

      const dispatch = UiEvents.handle(
        resizeObserverEntry,
        "resize",
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(executeActionStub);
    });

    it("tolerates an event payload without a preventDefault method", () => {
      // A resize binding's ResizeObserverEntry is not a DOM event and has no preventDefault
      // method, so a forced preventDefault is skipped instead of crashing.

      const resizeObserverEntry = {
        target: {},
        borderBoxSize: [{blockSize: 10, inlineSize: 20}],
        contentBoxSize: [{blockSize: 8, inlineSize: 18}],
        devicePixelContentBoxSize: [{blockSize: 20, inlineSize: 40}],
      };

      const dispatch = UiEvents.handle(
        resizeObserverEntry,
        "resize",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(executeActionStub);
    });

    it("returns null for a disabled binding", () => {
      const result = UiEvents.handle(
        notIgnoredEvent,
        eventType,
        disabledSpecDom,
        defaultTarget,
      );

      assert.isNull(result);

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(loadStub);
      sinon.assert.notCalled(prefetchStub);
      sinon.assert.notCalled(scheduleActionStub);
    });

    it("does not prevent default for a disabled binding", () => {
      // SubmitEvent.isDefaultAllowed is false, so an enabled binding would prevent the default.

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      UiEvents.handle(submitEvent, "submit", disabledSpecDom, defaultTarget);

      sinon.assert.notCalled(preventDefault);
    });

    it("does not stop propagation for a disabled binding when stopPropagation is set", () => {
      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      UiEvents.handle(
        submitEvent,
        "submit",
        disabledSpecDom,
        defaultTarget,
        false,
        true,
      );

      sinon.assert.notCalled(stopPropagation);
    });

    describe("while a click is held", () => {
      const specDomOf = (entries) =>
        Type.keywordList([
          [
            Type.atom("expression"),
            Type.tuple([
              Type.keywordList(
                entries.map(([key, value]) => [Type.atom(key), value]),
              ),
            ]),
          ],
        ]);

      const toModule7 = Type.map([[Type.atom("to"), module7]]);

      // What a click on <Link to={Module7}> dispatches.
      const linkSpecDom = specDomOf([
        ["action", Type.atom("__load_prefetched_page__")],
        ["params", toModule7],
      ]);

      // What a pointerdown on <Link to={Module7}> dispatches.
      const prefetchSpecDom = specDomOf([
        ["action", Type.atom("__prefetch_page__")],
        ["params", toModule7],
      ]);

      const dispatchClick = (specDom) =>
        UiEvents.handle(notIgnoredEvent, eventType, specDom, defaultTarget)();

      beforeEach(() => {
        ClickHold.hold(new window.MouseEvent("click"), {}, 0);
      });

      it("actions, commands and links wait and run in the order they were dispatched", () => {
        dispatchClick(linkSpecDom);
        dispatchClick(commandSpecDom);
        dispatchClick(actionSpecDom);

        sinon.assert.notCalled(loadStub);
        sinon.assert.notCalled(clientSendCommandStub);
        sinon.assert.notCalled(executeActionStub);

        ClickHold.release();

        sinon.assert.calledOnce(loadStub);

        assert.equal(loadStub.firstCall.args[1], notIgnoredEvent.target);

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          PageEpochs.domEpoch,
        );

        sinon.assert.calledOnce(executeActionStub);

        sinon.assert.callOrder(
          loadStub,
          clientSendCommandStub,
          executeActionStub,
        );
      });

      it("an action with a delay is scheduled at the release", () => {
        dispatchClick(
          specDomOf([
            ["action", Type.atom("my_action")],
            ["delay", Type.integer(100)],
          ]),
        );

        sinon.assert.notCalled(scheduleActionStub);

        ClickHold.release();

        sinon.assert.calledOnce(scheduleActionStub);
      });

      it("a prefetch doesn't wait", () => {
        dispatchClick(prefetchSpecDom);

        sinon.assert.calledOnce(prefetchStub);
      });

      it("a link takes over from an earlier navigation at the click", () => {
        const earlierNavigation = Navigation.begin();

        dispatchClick(linkSpecDom);

        assert.isAbove(Navigation.count, earlierNavigation);
      });

      it("an action or a command takes over from no navigation at the click", () => {
        const earlierNavigation = Navigation.begin();

        dispatchClick(actionSpecDom);
        dispatchClick(commandSpecDom);

        assert.equal(Navigation.count, earlierNavigation);
      });

      it("a dispatch that raises stops no later one, and the first error is raised", () => {
        executeActionStub.throws(new Error("action failed"));
        clientSendCommandStub.throws(new Error("command failed"));

        dispatchClick(actionSpecDom);
        dispatchClick(commandSpecDom);
        dispatchClick(linkSpecDom);

        assert.throws(() => ClickHold.release(), Error, "action failed");

        sinon.assert.calledOnce(clientSendCommandStub);
        sinon.assert.calledOnce(loadStub);
      });
    });

    it("dispatches a reach event with an empty payload", () => {
      const dispatch = UiEvents.handle(
        {target: {id: "dummy_node"}},
        "reach_bottom",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map([[Type.atom("event"), Type.map()]]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        expectedAction,
        0,
        0,
      );
    });
  });
});
