"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";

defineRuntimeGlobals();

describe("ActionQueue", () => {
  const action1 = "action_1";
  const action2 = "action_2";
  const action3 = "action_3";

  beforeEach(() => {
    ActionQueue.entries = [];
  });

  // The entries here are plain strings, which the runner in another file would read as actions.
  afterEach(() => {
    ActionQueue.entries = [];
  });

  describe("append()", () => {
    it("adds the entries at the end, in their order", () => {
      ActionQueue.enqueue(action1, 3, 1);

      ActionQueue.append([
        {
          action: action2,
          epoch: 4,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action3,
          epoch: 5,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action2,
          epoch: 4,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action3,
          epoch: 5,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });

    it("leaves the queue as it is given no entries", () => {
      ActionQueue.enqueue(action1, 3, 1);

      ActionQueue.append([]);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });
  });

  describe("drain()", () => {
    it("returns the entries in their order and empties the queue", () => {
      ActionQueue.enqueue(action1, 3, 1);
      ActionQueue.enqueue(action2, 4, 1);

      assert.deepStrictEqual(ActionQueue.drain(), [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action2,
          epoch: 4,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);

      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("returns an empty list with no entries", () => {
      assert.deepStrictEqual(ActionQueue.drain(), []);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });
  });

  describe("enqueue()", () => {
    it("appends an entry holding the action, its epoch and its count of user changes", () => {
      ActionQueue.enqueue(action1, 3, 1);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });

    it("marks an entry the server pushed", () => {
      ActionQueue.enqueue(action1, 3, 1, true);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: true,
          pendingEntry: null,
        },
      ]);
    });

    it("keeps the order of arrival", () => {
      ActionQueue.enqueue(action1, 3, 1);
      ActionQueue.enqueue(action2, 4, 1);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action2,
          epoch: 4,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });
  });

  it("enqueueInitResult()", () => {
    ActionQueue.enqueue(action1, 3, 1);
    ActionQueue.enqueueInitResult("my_target", "my_command", "my_page", 4, 2);

    assert.deepStrictEqual(ActionQueue.entries, [
      {
        action: action1,
        epoch: 3,
        actorKeyChanges: 1,
        needsExactCount: false,
        pendingEntry: null,
      },
      {
        action: null,
        epoch: 4,
        actorKeyChanges: 2,
        needsExactCount: false,
        pendingEntry: null,
        initResult: {
          target: "my_target",
          nextCommand: "my_command",
          nextPage: "my_page",
        },
      },
    ]);
  });

  describe("removeAt()", () => {
    it("removes and returns the entry at the position", () => {
      ActionQueue.enqueue(action1, 3, 1);
      ActionQueue.enqueue(action2, 4, 1);
      ActionQueue.enqueue(action3, 5, 1);

      assert.deepStrictEqual(ActionQueue.removeAt(1), {
        action: action2,
        epoch: 4,
        actorKeyChanges: 1,
        needsExactCount: false,
        pendingEntry: null,
      });

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action3,
          epoch: 5,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });

    it("returns undefined for a position past the end", () => {
      ActionQueue.enqueue(action1, 3, 1);

      assert.isUndefined(ActionQueue.removeAt(1));
      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 3,
          actorKeyChanges: 1,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });
  });
});
