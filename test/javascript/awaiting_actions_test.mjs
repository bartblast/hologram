"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import AwaitingActions from "../../assets/js/awaiting_actions.mjs";

defineRuntimeGlobals();

describe("AwaitingActions", () => {
  const target1 = "my_component_1";
  const target2 = "my_component_2";
  const target3 = "my_component_3";

  describe("add()", () => {
    it("adds an entry at the end of the epoch's list and returns it", () => {
      const entry1 = AwaitingActions.add(3, target1, 1);
      const entry2 = AwaitingActions.add(3, target2, 2);

      assert.deepStrictEqual(entry1, {actorKeyChanges: 1, target: target1});
      assert.deepStrictEqual(entry2, {actorKeyChanges: 2, target: target2});

      const list = AwaitingActions.list(3);

      assert.equal(list.length, 2);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
    });

    it("leaves the lists of other epochs alone", () => {
      AwaitingActions.add(3, target1, 0);

      assert.deepStrictEqual(AwaitingActions.list(4), []);
    });
  });

  describe("isLive()", () => {
    it("is true for the list of an epoch", () => {
      assert.isTrue(AwaitingActions.isLive(AwaitingActions.list(3)));
    });

    it("is false for a copy of an epoch's list", () => {
      AwaitingActions.add(3, target1, 0);

      const copy = structuredClone(AwaitingActions.list(3));

      assert.isFalse(AwaitingActions.isLive(copy));
    });

    it("is true for a copy a restore took", () => {
      AwaitingActions.add(3, target1, 0);

      const copy = structuredClone(AwaitingActions.list(3));
      AwaitingActions.restore(5, copy);

      assert.isTrue(AwaitingActions.isLive(copy));
    });
  });

  describe("list()", () => {
    it("returns the same array each time", () => {
      const list = AwaitingActions.list(3);
      const entry = AwaitingActions.add(3, target1, 0);

      assert.strictEqual(AwaitingActions.list(3), list);
      assert.strictEqual(list[0], entry);
    });
  });

  describe("remove()", () => {
    it("takes only the given entry off the list", () => {
      const entry1 = AwaitingActions.add(3, target1, 0);
      const entry2 = AwaitingActions.add(3, target1, 0);

      AwaitingActions.remove(3, entry2);

      const list = AwaitingActions.list(3);

      assert.equal(list.length, 1);
      assert.strictEqual(list[0], entry1);
    });

    it("does nothing for an entry that isn't on the list", () => {
      const entry = AwaitingActions.add(3, target1, 0);

      AwaitingActions.remove(4, entry);

      assert.deepStrictEqual(AwaitingActions.list(3), [entry]);
    });
  });

  describe("restore()", () => {
    it("makes the given array the epoch's list", () => {
      const entry = AwaitingActions.add(3, target1, 0);
      const list = AwaitingActions.list(3);

      AwaitingActions.restore(5, list);

      assert.strictEqual(AwaitingActions.list(5), list);

      AwaitingActions.remove(5, entry);

      assert.deepStrictEqual(AwaitingActions.list(3), []);
    });

    it("moves the entries the epoch already has into the array", () => {
      const entry1 = AwaitingActions.add(3, target1, 0);
      const entry2 = AwaitingActions.add(5, target2, 0);
      const entry3 = AwaitingActions.add(5, target3, 0);
      const list = AwaitingActions.list(3);

      AwaitingActions.restore(5, list);

      assert.equal(list.length, 3);
      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
      assert.strictEqual(list[2], entry3);
    });
  });

  describe("stamp()", () => {
    it("sets the count of changes of the logged-in user on the entries in place", () => {
      const entry1 = AwaitingActions.add(3, target1, 0);
      const entry2 = AwaitingActions.add(3, target2, 1);
      const list = AwaitingActions.list(3);

      AwaitingActions.stamp(list, 2);

      assert.strictEqual(list[0], entry1);
      assert.strictEqual(list[1], entry2);
      assert.equal(entry1.actorKeyChanges, 2);
      assert.equal(entry2.actorKeyChanges, 2);
    });
  });
});
