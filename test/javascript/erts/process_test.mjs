"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Mailbox from "../../../assets/js/erts/mailbox.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import Process from "../../../assets/js/erts/process.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Process", () => {
  it("constructor", () => {
    const pid = Type.pid(NodeTable.CLIENT_NODE, [
      5,
      0,
      NodeTable.clientCreation,
    ]);
    const entry = () => null;
    const args = [1, 2];
    const process = new Process(pid, 5, entry, args);

    assert.strictEqual(process.pid, pid);
    assert.strictEqual(process.id, 5);
    assert.deepStrictEqual(process.stack, []);
    assert.strictEqual(process.next, entry);
    assert.deepStrictEqual(process.x, [1, 2]);
    assert.notStrictEqual(process.x, args);
    assert.strictEqual(process.status, "runnable");
    assert.isFalse(process.isResident);
    assert.isNull(process.stopReason);
    assert.isNull(process.onDroppedMessage);
    assert.isFalse(process.isQueued);
    assert.isNull(process.result);
    assert.isNull(process.error);
    assert.isNull(process.exitReason);
    assert.isFalse(process.trapExit);
    assert.isNull(process.flags);
    assert.isNull(process.links);
    assert.isNull(process.monitors);
    assert.isNull(process.monitoredBy);
    assert.isNull(process.aliases);
    assert.isNull(process.suspending);
    assert.isNull(process.suspendedBy);
    assert.isFalse(process.isPaused);
    assert.deepStrictEqual(process.mailbox, new Mailbox());
    assert.isFalse(process.waitingForMessage);
    assert.isNull(process.awaiting);
    assert.isNull(process.receiveTimer);
    assert.isNull(process.timeoutNext);
    assert.isNull(process.timers);
    assert.isNull(process.registeredName);
    assert.isNull(process.parent);
    assert.isNull(process.origin);
    assert.isFalse(process.worksForPage);
    assert.deepStrictEqual(process.frames, []);
    assert.isNull(process.dictionary);
    assert.isNull(process.handler);
    assert.isNull(process.onEnd);
    assert.isNull(process.switchIn);
    assert.isNull(process.switchOut);
  });
});
