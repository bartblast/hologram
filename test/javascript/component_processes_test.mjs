"use strict";

import {
  assert,
  defineRuntimeGlobals,
  runWaitingTurn,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import BackForward from "../../assets/js/back_forward.mjs";
import ComponentProcesses from "../../assets/js/component_processes.mjs";
import ERTS from "../../assets/js/erts.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import PendingActions from "../../assets/js/pending_actions.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("ComponentProcesses", () => {
  const cid1 = Type.bitstring("my_component_1");
  const cid2 = Type.bitstring("my_component_2");
  const module1 = Type.alias("MyApp.Component1");
  const module2 = Type.alias("MyApp.Component2");

  const kill = (process) =>
    Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

  beforeEach(() => {
    PendingActions.lists.clear();
    ComponentProcesses.reset();
    Scheduler.reset();
    ERTS.scheduler = Scheduler;
  });

  afterEach(() => {
    sinon.restore();
    PendingActions.lists.clear();
    ComponentProcesses.reset();
    Scheduler.reset();
    ERTS.scheduler = null;
  });

  it("reset()", () => {
    const process = ComponentProcesses.take(1, cid1, module1);

    ComponentProcesses.reset();

    assert.notStrictEqual(ComponentProcesses.take(1, cid1, module1), process);
    assert.isNull(process.exitReason);
  });

  describe("retire()", () => {
    it("ends the component's process with the reason :shutdown", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      ComponentProcesses.retire(1, cid1);

      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
      assert.isNull(Scheduler.lookup(process.pid));
    });

    it("gives the component a new process afterwards", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      ComponentProcesses.retire(1, cid1);

      const newProcess = ComponentProcesses.take(1, cid1, module1);

      assert.notStrictEqual(newProcess, process);
      assert.isNull(newProcess.exitReason);
    });

    it("lets a turn that is under way finish first", async () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      const promise = runWaitingTurn(process);

      ComponentProcesses.retire(1, cid1);

      assert.isNull(process.exitReason);

      assert.notStrictEqual(ComponentProcesses.take(1, cid1, module1), process);

      Scheduler.send(process.pid, Type.atom("go_on"));

      assert.deepStrictEqual(await promise, Type.atom("finished"));
      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
    });

    it("leaves the processes of other components and pages alone", () => {
      const otherComponent = ComponentProcesses.take(1, cid2, module1);
      const otherPage = ComponentProcesses.take(2, cid1, module1);
      ComponentProcesses.take(1, cid1, module1);

      ComponentProcesses.retire(1, cid1);

      assert.isNull(otherComponent.exitReason);
      assert.isNull(otherPage.exitReason);
    });

    it("does nothing when the process has ended", () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      kill(process);

      ComponentProcesses.retire(1, cid1);

      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
    });

    it("does nothing when the component has no process, also with no scheduler", () => {
      ERTS.scheduler = null;

      ComponentProcesses.retire(1, cid1);

      ERTS.scheduler = Scheduler;
      ComponentProcesses.take(1, cid1, module1);
      ERTS.scheduler = null;

      ComponentProcesses.retire(1, cid2);
    });
  });

  describe("retireAll()", () => {
    it("ends the processes of all pages with the reason :shutdown", () => {
      sinon.stub(BackForward, "restorableSnapshots").returns([{}]);

      const processes = [
        ComponentProcesses.take(1, cid1, module1),
        ComponentProcesses.take(1, cid2, module1),
        ComponentProcesses.take(2, cid1, module1),
      ];

      ComponentProcesses.retireAll();

      processes.forEach((process) =>
        assert.deepStrictEqual(process.exitReason, Type.atom("shutdown")),
      );
    });

    it("gives the components new processes afterwards", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      ComponentProcesses.retireAll();

      const newProcess = ComponentProcesses.take(1, cid1, module1);

      assert.notStrictEqual(newProcess, process);
      assert.isNull(newProcess.exitReason);
    });

    it("lets a turn that is under way finish first", async () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      const promise = runWaitingTurn(process);

      ComponentProcesses.retireAll();
      assert.isNull(process.exitReason);

      Scheduler.send(process.pid, Type.atom("go_on"));

      assert.deepStrictEqual(await promise, Type.atom("finished"));
      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
    });

    it("does nothing when there are no processes, also with no scheduler", () => {
      ERTS.scheduler = null;

      ComponentProcesses.retireAll();
    });
  });

  describe("retireLeftPages()", () => {
    // The lists of pending actions of the pages with a snapshot to restore them from.
    let restorablePages;

    beforeEach(() => {
      restorablePages = [];

      sinon
        .stub(BackForward, "restorableSnapshots")
        .callsFake((epoch) =>
          restorablePages.includes(PendingActions.list(epoch)) ? [{}] : [],
        );
    });

    it("ends the processes of a left page that can't be restored with the reason :shutdown", () => {
      const process1 = ComponentProcesses.take(1, cid1, module1);
      const process2 = ComponentProcesses.take(1, cid2, module1);

      ComponentProcesses.retireLeftPages(2);

      assert.deepStrictEqual(process1.exitReason, Type.atom("shutdown"));
      assert.deepStrictEqual(process2.exitReason, Type.atom("shutdown"));
    });

    it("keeps the processes of a left page that can be restored", () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      restorablePages.push(PendingActions.list(1));

      ComponentProcesses.retireLeftPages(2);

      assert.isNull(process.exitReason);
      assert.strictEqual(ComponentProcesses.take(1, cid1, module1), process);
    });

    it("keeps the processes of the mounted page", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      ComponentProcesses.retireLeftPages(1);

      assert.isNull(process.exitReason);
    });

    it("keeps the processes of a restored page", () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      PendingActions.restore(3, PendingActions.list(1));

      ComponentProcesses.retireLeftPages(3);

      assert.strictEqual(ComponentProcesses.take(3, cid1, module1), process);
    });

    it("tells each left page apart", () => {
      const process1 = ComponentProcesses.take(1, cid1, module1);
      const process2 = ComponentProcesses.take(2, cid1, module1);
      restorablePages.push(PendingActions.list(2));

      ComponentProcesses.retireLeftPages(3);

      assert.deepStrictEqual(process1.exitReason, Type.atom("shutdown"));
      assert.isNull(process2.exitReason);
    });

    it("lets a turn that is under way finish first", async () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      const promise = runWaitingTurn(process);

      ComponentProcesses.retireLeftPages(2);
      assert.isNull(process.exitReason);

      Scheduler.send(process.pid, Type.atom("go_on"));

      assert.deepStrictEqual(await promise, Type.atom("finished"));
      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
    });
  });

  describe("take()", () => {
    it("makes an idle resident process on first use", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      assert.isTrue(process.isResident);
      assert.equal(process.status, "idle");
      assert.strictEqual(Scheduler.lookup(process.pid), process);
    });

    it("returns the same process again", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      // The terms are equal, not the same.
      const result = ComponentProcesses.take(
        1,
        Type.bitstring("my_component_1"),
        Type.alias("MyApp.Component1"),
      );

      assert.strictEqual(result, process);
    });

    it("makes a new process once the old one has ended", () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      kill(process);

      const newProcess = ComponentProcesses.take(1, cid1, module1);

      assert.notStrictEqual(newProcess, process);
      assert.isNull(newProcess.exitReason);
      assert.strictEqual(ComponentProcesses.take(1, cid1, module1), newProcess);
    });

    it("gives each component a process of its own", () => {
      assert.notStrictEqual(
        ComponentProcesses.take(1, cid1, module1),
        ComponentProcesses.take(1, cid2, module1),
      );
    });

    it("gives the same cid another process on another page", () => {
      assert.notStrictEqual(
        ComponentProcesses.take(1, cid1, module1),
        ComponentProcesses.take(2, cid1, module1),
      );
    });

    it("finds the process again on the restored page", () => {
      const process = ComponentProcesses.take(1, cid1, module1);

      PendingActions.restore(3, PendingActions.list(1));

      assert.strictEqual(ComponentProcesses.take(3, cid1, module1), process);
    });

    it("ends the process of another module and makes a new one", () => {
      const process = ComponentProcesses.take(1, cid1, module1);
      const newProcess = ComponentProcesses.take(1, cid1, module2);

      assert.notStrictEqual(newProcess, process);
      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
      assert.isNull(newProcess.exitReason);
    });

    it("ends the process made before the logged-in user changed and makes a new one", () => {
      const countStub = sinon.stub(PageUser, "actorKeyChanges").returns(0);
      const process = ComponentProcesses.take(1, cid1, module1);

      countStub.returns(1);
      const newProcess = ComponentProcesses.take(1, cid1, module1);

      assert.notStrictEqual(newProcess, process);
      assert.deepStrictEqual(process.exitReason, Type.atom("shutdown"));
      assert.strictEqual(ComponentProcesses.take(1, cid1, module1), newProcess);
    });
  });

  describe("the warning of a dropped message", () => {
    let warnStub;

    const warningWith = (text) =>
      `Hologram: dropped a message that no action of MyApp.Component1 (cid: "my_component_1") was waiting for: ${text}. To reach the component from a process, use Hologram.dispatch_action/3.`;

    const sendDropped = async (message) => {
      const {pid} = ComponentProcesses.take(1, cid1, module1);
      Scheduler.send(pid, message);
      await waitForEventLoop();
    };

    beforeEach(() => {
      warnStub = sinon.stub(console, "warn");
    });

    it("names the component and shows the message", async () => {
      await sendDropped(Type.tuple([Type.atom("tick"), Type.integer(1)]));

      sinon.assert.calledOnceWithExactly(warnStub, warningWith("{:tick, 1}"));
    });

    it("is given for each message", async () => {
      await sendDropped(Type.atom("tick"));
      await sendDropped(Type.atom("tick"));

      sinon.assert.calledTwice(warnStub);
    });

    it("shows a text of the longest length whole", async () => {
      const limit = ComponentProcesses.MAX_MESSAGE_LENGTH;
      const text = `"${"a".repeat(limit - 2)}"`;

      await sendDropped(Type.bitstring("a".repeat(limit - 2)));

      sinon.assert.calledOnceWithExactly(warnStub, warningWith(text));
    });

    it("cuts a longer text", async () => {
      const limit = ComponentProcesses.MAX_MESSAGE_LENGTH;

      await sendDropped(Type.bitstring("a".repeat(limit - 1)));

      sinon.assert.calledOnceWithExactly(
        warnStub,
        warningWith(`"${"a".repeat(limit - 1)}...`),
      );
    });

    it("is given without the text of a message whose inspect raises", async () => {
      const message = Type.atom("uninspectable");
      const original = Interpreter.inspect;

      sinon.stub(Interpreter, "inspect").callsFake((term, ...rest) => {
        if (term === message) {
          throw new Error("boom");
        }

        return original(term, ...rest);
      });

      await sendDropped(message);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        warningWith("(a message that can't be inspected)"),
      );
    });
  });
});
