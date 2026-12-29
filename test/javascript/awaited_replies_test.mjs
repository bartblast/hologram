"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import AwaitedReplies from "../../assets/js/awaited_replies.mjs";

defineRuntimeGlobals();

describe("AwaitedReplies", () => {
  describe("add()", () => {
    it("adds an entry at the end of the epoch's list and returns it", () => {
      const entry1 = AwaitedReplies.add(3, "command_1");
      const entry2 = AwaitedReplies.add(3, "command_2");

      assert.deepStrictEqual(entry1, {command: "command_1"});
      assert.deepStrictEqual(entry2, {command: "command_2"});

      const list = AwaitedReplies.list(3);

      assert.equal(list.length, 2);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
    });

    it("leaves the lists of other epochs alone", () => {
      AwaitedReplies.add(3, "command_1");

      assert.deepStrictEqual(AwaitedReplies.list(4), []);
    });
  });

  describe("dropOldFailures()", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance"]});
    });

    afterEach(() => {
      clock.restore();
    });

    it("takes only the commands that failed more than 5 seconds ago off the list, in place", () => {
      const list = AwaitedReplies.list(3);

      const inFlight = AwaitedReplies.add(3, "in_flight");
      const old1 = AwaitedReplies.add(3, "old_1");
      const old2 = AwaitedReplies.add(3, "old_2");
      const recent = AwaitedReplies.add(3, "recent");

      AwaitedReplies.markFailed(old1);
      AwaitedReplies.markFailed(old2);
      clock.tick(1);
      AwaitedReplies.markFailed(recent);
      clock.tick(5_000);

      AwaitedReplies.dropOldFailures(3);

      assert.strictEqual(AwaitedReplies.list(3), list);
      assert.equal(list.length, 2);
      assert.strictEqual(list[0], inFlight);
      assert.strictEqual(list[1], recent);
    });

    it("keeps an old failure that came after the last beforeunload, until the next one", () => {
      const entry = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.noteBeforeunload();
      clock.tick(6_000);
      AwaitedReplies.markFailed(entry);
      clock.tick(6_000);

      AwaitedReplies.dropOldFailures(3);
      assert.deepStrictEqual(AwaitedReplies.list(3), [entry]);

      AwaitedReplies.noteBeforeunload();
      AwaitedReplies.dropOldFailures(3);
      assert.deepStrictEqual(AwaitedReplies.list(3), []);
    });

    it("keeps an old failure the leaving caused, however many times beforeunload fires after it", () => {
      const entry = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.noteBeforeunload();
      clock.tick(10);
      AwaitedReplies.markFailed(entry);

      for (let count = 0; count < 3; count++) {
        clock.tick(6_000);
        AwaitedReplies.noteBeforeunload();
        AwaitedReplies.dropOldFailures(3);
      }

      assert.deepStrictEqual(AwaitedReplies.list(3), [entry]);
    });

    it("leaves the lists of other epochs alone", () => {
      const entry = AwaitedReplies.add(4, "old");
      AwaitedReplies.markFailed(entry);
      clock.tick(5_001);

      AwaitedReplies.dropOldFailures(3);

      assert.deepStrictEqual(AwaitedReplies.list(4), [entry]);
    });
  });

  describe("hasFailureFromLeaving()", () => {
    it("is true for a list with a command the leaving failed", () => {
      AwaitedReplies.add(3, "in_flight");
      const entry = AwaitedReplies.add(3, "failed");

      AwaitedReplies.noteBeforeunload();
      AwaitedReplies.markFailed(entry);

      assert.isTrue(
        AwaitedReplies.hasFailureFromLeaving(AwaitedReplies.list(3)),
      );
    });

    it("is false for a list with a command in flight and one that failed with no leaving", () => {
      AwaitedReplies.add(3, "in_flight");
      AwaitedReplies.markFailed(AwaitedReplies.add(3, "failed"));

      assert.isFalse(
        AwaitedReplies.hasFailureFromLeaving(AwaitedReplies.list(3)),
      );
    });

    it("is false for an empty list", () => {
      assert.isFalse(AwaitedReplies.hasFailureFromLeaving([]));
    });
  });

  describe("hasRecentBeforeunload()", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance"]});
    });

    afterEach(() => {
      clock.restore();
    });

    it("is false when beforeunload never fired", () => {
      assert.isFalse(AwaitedReplies.hasRecentBeforeunload());
    });

    it("is true up to 5 seconds after the last beforeunload", () => {
      AwaitedReplies.noteBeforeunload();
      clock.tick(3_000);
      AwaitedReplies.noteBeforeunload();
      clock.tick(5_000);

      assert.isTrue(AwaitedReplies.hasRecentBeforeunload());

      clock.tick(1);

      assert.isFalse(AwaitedReplies.hasRecentBeforeunload());
    });
  });

  describe("isLive()", () => {
    it("is true for the list of an epoch", () => {
      assert.isTrue(AwaitedReplies.isLive(AwaitedReplies.list(3)));
    });

    it("is false for a copy of an epoch's list", () => {
      AwaitedReplies.add(3, "command_1");

      const copy = structuredClone(AwaitedReplies.list(3));

      assert.isFalse(AwaitedReplies.isLive(copy));
    });

    it("is true for a copy a restore took", () => {
      AwaitedReplies.add(3, "command_1");

      const copy = structuredClone(AwaitedReplies.list(3));
      AwaitedReplies.restore(5, copy);

      assert.isTrue(AwaitedReplies.isLive(copy));
    });
  });

  describe("list()", () => {
    it("returns the same array each time", () => {
      const list = AwaitedReplies.list(3);
      const entry = AwaitedReplies.add(3, "command_1");

      assert.strictEqual(AwaitedReplies.list(3), list);
      assert.strictEqual(list[0], entry);
    });
  });

  describe("markFailed()", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance"]});
    });

    afterEach(() => {
      clock.restore();
    });

    it("notes the time on the entry in place", () => {
      const entry = AwaitedReplies.add(3, "command_1");
      clock.tick(7);
      AwaitedReplies.markFailed(entry);

      assert.deepStrictEqual(AwaitedReplies.list(3), [
        {command: "command_1", failedAt: 7, isFromLeaving: false},
      ]);
    });

    it("takes a failure up to 5 seconds after a beforeunload for one the leaving caused", () => {
      const entry1 = AwaitedReplies.add(3, "command_1");
      const entry2 = AwaitedReplies.add(3, "command_2");

      AwaitedReplies.noteBeforeunload();
      clock.tick(5_000);
      AwaitedReplies.markFailed(entry1);
      clock.tick(1);
      AwaitedReplies.markFailed(entry2);

      assert.isTrue(entry1.isFromLeaving);
      assert.isFalse(entry2.isFromLeaving);
    });
  });

  describe("markFailuresOfLeaving()", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance"]});
    });

    afterEach(() => {
      clock.restore();
    });

    it("counts a failure since the last beforeunload, however long after it, and none from before it", () => {
      const before = AwaitedReplies.add(3, "before");
      const after = AwaitedReplies.add(3, "after");

      AwaitedReplies.markFailed(before);
      clock.tick(1);
      AwaitedReplies.noteBeforeunload();
      clock.tick(5_001);
      AwaitedReplies.markFailed(after);

      AwaitedReplies.markFailuresOfLeaving();

      assert.isFalse(before.isFromLeaving);
      assert.isTrue(after.isFromLeaving);
    });

    it("counts every failure when beforeunload never fired", () => {
      const entry = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.markFailed(entry);
      clock.tick(60_000);
      AwaitedReplies.markFailuresOfLeaving();

      assert.isTrue(entry.isFromLeaving);
    });

    it("counts the failures of every page", () => {
      const entry1 = AwaitedReplies.add(3, "command_1");
      const entry2 = AwaitedReplies.add(4, "command_2");

      AwaitedReplies.markFailed(entry1);
      AwaitedReplies.markFailed(entry2);
      AwaitedReplies.markFailuresOfLeaving();

      assert.isTrue(entry1.isFromLeaving);
      assert.isTrue(entry2.isFromLeaving);
    });

    it("leaves a command in flight as it is", () => {
      const entry = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.markFailuresOfLeaving();

      assert.deepStrictEqual(entry, {command: "command_1"});
    });
  });

  describe("noteBeforeunload()", () => {
    it("notes the time of the last one", () => {
      const clock = sinon.useFakeTimers({toFake: ["performance"]});

      try {
        AwaitedReplies.noteBeforeunload();
        clock.tick(7);
        AwaitedReplies.noteBeforeunload();

        assert.equal(AwaitedReplies.beforeunloadAt, 7);
      } finally {
        clock.restore();
      }
    });
  });

  describe("remove()", () => {
    it("takes only the given entry off the list", () => {
      const entry1 = AwaitedReplies.add(3, "command_1");
      const entry2 = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.remove(3, entry2);

      const list = AwaitedReplies.list(3);

      assert.equal(list.length, 1);
      assert.strictEqual(list[0], entry1);
    });

    it("does nothing for an entry that isn't on the list", () => {
      const entry = AwaitedReplies.add(3, "command_1");

      AwaitedReplies.remove(4, entry);

      assert.deepStrictEqual(AwaitedReplies.list(3), [entry]);
    });
  });

  describe("restore()", () => {
    it("makes the given array the epoch's list", () => {
      const entry = AwaitedReplies.add(3, "command_1");
      const list = AwaitedReplies.list(3);

      AwaitedReplies.restore(5, list);

      assert.strictEqual(AwaitedReplies.list(5), list);

      AwaitedReplies.remove(5, entry);

      assert.deepStrictEqual(AwaitedReplies.list(3), []);
    });

    it("moves the entries the epoch already has into the array", () => {
      const entry1 = AwaitedReplies.add(3, "command_1");
      const entry2 = AwaitedReplies.add(5, "command_2");
      const entry3 = AwaitedReplies.add(5, "command_3");
      const list = AwaitedReplies.list(3);

      AwaitedReplies.restore(5, list);

      assert.equal(list.length, 3);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
      assert.strictEqual(list[2], entry3);
    });
  });
});
