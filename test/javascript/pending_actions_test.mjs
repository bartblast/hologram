"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import PendingActions from "../../assets/js/pending_actions.mjs";

defineRuntimeGlobals();

describe("PendingActions", () => {
  const action1 = "action_1";
  const action2 = "action_2";
  const action3 = "action_3";

  describe("add()", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({now: 1000});
    });

    afterEach(() => clock.restore());

    it("adds an entry at the end of the epoch's list and returns it", () => {
      const entry1 = PendingActions.add(3, action1, 1, 500, false);
      const entry2 = PendingActions.add(3, action2, 2, 0, true);

      assert.deepStrictEqual(entry1, {
        action: action1,
        actorKeyChanges: 1,
        dueAt: 1500,
        needsExactCount: false,
        origin: null,
      });

      assert.deepStrictEqual(entry2, {
        action: action2,
        actorKeyChanges: 2,
        dueAt: 1000,
        needsExactCount: true,
        origin: null,
      });

      const list = PendingActions.list(3);

      assert.equal(list.length, 2);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
    });

    it("keeps the origin of the process that dispatched the action", () => {
      const origin = {epoch: 3, actorKeyChanges: 1};
      const entry = PendingActions.add(3, action1, 1, 0, true, null, origin);

      assert.strictEqual(entry.origin, origin);
    });

    it("leaves the lists of other epochs alone", () => {
      PendingActions.add(3, action1, 0, 0, false);

      assert.deepStrictEqual(PendingActions.list(4), []);
    });
  });

  describe("has()", () => {
    it("tells entries apart by identity", () => {
      const entry = PendingActions.add(3, action1, 0, 0, false);

      assert.isTrue(PendingActions.has(3, entry));
      assert.isFalse(PendingActions.has(3, {...entry}));
      assert.isFalse(PendingActions.has(4, entry));
    });
  });

  describe("isSamePage()", () => {
    it("is true for a page's visit and its restore", () => {
      PendingActions.restore(2, PendingActions.list(1));

      assert.isTrue(PendingActions.isSamePage(1, 2));
    });

    it("is false for two pages, also when neither waits for anything", () => {
      assert.isFalse(PendingActions.isSamePage(1, 2));
    });
  });

  describe("list()", () => {
    it("returns the same array each time", () => {
      const list = PendingActions.list(3);
      const entry = PendingActions.add(3, action1, 0, 0, false);

      assert.strictEqual(PendingActions.list(3), list);
      assert.strictEqual(list[0], entry);
    });
  });

  describe("remove()", () => {
    it("takes only the given entry off the list", () => {
      const entry1 = PendingActions.add(3, action1, 0, 0, false);
      const entry2 = PendingActions.add(3, action1, 0, 0, false);

      PendingActions.remove(3, entry2);

      assert.isTrue(PendingActions.has(3, entry1));
      assert.isFalse(PendingActions.has(3, entry2));
    });

    it("does nothing for an entry that isn't on the list", () => {
      const entry = PendingActions.add(3, action1, 0, 0, false);

      PendingActions.remove(3, null);
      PendingActions.remove(4, entry);

      assert.isTrue(PendingActions.has(3, entry));
    });
  });

  describe("onRun()", () => {
    it("returns the callback the entry was added with", () => {
      const onRun = () => {};
      const entry = PendingActions.add(3, action1, 0, 0, true, onRun);

      assert.strictEqual(PendingActions.onRun(entry), onRun);
    });

    it("returns undefined for an entry with no callback, and for no entry", () => {
      const entry = PendingActions.add(3, action1, 0, 0, true);

      assert.isUndefined(PendingActions.onRun(entry));
      assert.isUndefined(PendingActions.onRun(null));
    });

    // The entries are stored with their page's snapshot, and a function can't be.
    it("keeps the callback out of the entry", () => {
      const entry = PendingActions.add(3, action1, 0, 0, true, () => {});

      assert.hasAllKeys(entry, [
        "action",
        "actorKeyChanges",
        "dueAt",
        "needsExactCount",
        "origin",
      ]);
    });
  });

  describe("restore()", () => {
    it("makes the given array the epoch's list", () => {
      const entry = PendingActions.add(3, action1, 0, 0, false);
      const list = PendingActions.list(3);

      PendingActions.restore(5, list);

      assert.strictEqual(PendingActions.list(5), list);
      assert.isTrue(PendingActions.has(5, entry));

      PendingActions.remove(5, entry);

      assert.isFalse(PendingActions.has(3, entry));
    });

    it("moves the entries the epoch already has into the array", () => {
      const entry1 = PendingActions.add(3, action1, 0, 0, false);
      const entry2 = PendingActions.add(5, action2, 0, 0, false);
      const entry3 = PendingActions.add(5, action3, 0, 0, false);
      const list = PendingActions.list(3);

      PendingActions.restore(5, list);

      assert.equal(list.length, 3);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
      assert.strictEqual(list[2], entry3);
    });
  });

  describe("stamp()", () => {
    it("keeps the null count of an action any user may run", () => {
      const entry = PendingActions.add(3, action1, null, 0, true);

      PendingActions.stamp(PendingActions.list(3), 5);

      assert.isNull(entry.actorKeyChanges);
    });

    it("sets the count of changes of the logged-in user on the entries in place", () => {
      const entry1 = PendingActions.add(3, action1, 0, 0, false);
      const entry2 = PendingActions.add(3, action2, 1, 0, true);
      const list = PendingActions.list(3);

      PendingActions.stamp(list, 2);

      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
      assert.equal(entry1.actorKeyChanges, 2);
      assert.equal(entry2.actorKeyChanges, 2);
    });
  });

  describe("takeOver()", () => {
    it("gives the entries the origin's count, and the origin to those from a process", () => {
      const origin = {epoch: 5, actorKeyChanges: 2};

      const addFrom = (entryOrigin, actorKeyChanges = 7) =>
        PendingActions.add(
          3,
          action1,
          actorKeyChanges,
          0,
          true,
          null,
          entryOrigin,
        );

      const entry1 = addFrom({epoch: 9, actorKeyChanges: 7});
      const entry2 = addFrom({epoch: 9, actorKeyChanges: 7});
      const entry3 = addFrom(null);
      const entry4 = addFrom(null, null);

      PendingActions.takeOver(PendingActions.list(3), origin);

      assert.strictEqual(entry1.origin, origin);
      assert.strictEqual(entry2.origin, origin);
      assert.isNull(entry3.origin);
      assert.isNull(entry4.origin);

      assert.deepStrictEqual(
        [entry1, entry2, entry3, entry4].map((entry) => entry.actorKeyChanges),
        [2, 2, 2, null],
      );
    });
  });
});
