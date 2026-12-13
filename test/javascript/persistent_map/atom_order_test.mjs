"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";

defineRuntimeGlobals();

describe("AtomOrder", () => {
  beforeEach(() => {
    AtomOrder.reset();
  });

  describe("number()", () => {
    it("numbers atoms in the order they're first seen", () => {
      assert.equal(AtomOrder.number("c"), 0);
      assert.equal(AtomOrder.number("a"), 1);
      assert.equal(AtomOrder.number("b"), 2);
    });

    it("gives the same name the same number", () => {
      AtomOrder.number("a");
      AtomOrder.number("b");

      assert.equal(AtomOrder.number("a"), 0);
      assert.equal(AtomOrder.number("b"), 1);
    });
  });

  describe("reset()", () => {
    it("forgets the numbers given so far", () => {
      AtomOrder.number("a");
      AtomOrder.number("b");

      AtomOrder.reset();

      assert.equal(AtomOrder.number("b"), 0);
      assert.equal(AtomOrder.number("a"), 1);
    });
  });
});
