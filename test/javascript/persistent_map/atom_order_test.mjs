"use strict";

import {
  assert,
  defineRuntimeGlobals,
  freshAtomName,
} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";

defineRuntimeGlobals();

describe("AtomOrder", () => {
  describe("number()", () => {
    it("numbers atoms in the order they're first seen", () => {
      const c = freshAtomName();
      const a = freshAtomName();
      const b = freshAtomName();

      const numberC = AtomOrder.number(c);
      const numberB = AtomOrder.number(b);
      const numberA = AtomOrder.number(a);

      assert.isBelow(numberC, numberB);
      assert.isBelow(numberB, numberA);
    });

    it("gives the same name the same number", () => {
      const a = freshAtomName();
      const b = freshAtomName();

      const numberA = AtomOrder.number(a);
      const numberB = AtomOrder.number(b);

      assert.equal(AtomOrder.number(a), numberA);
      assert.equal(AtomOrder.number(b), numberB);
    });

    it("numbers the seeded atoms in the seeded order", () => {
      assert.isBelow(AtomOrder.number("__struct__"), AtomOrder.number("a"));
      assert.isBelow(AtomOrder.number("a"), AtomOrder.number("b"));
      assert.isBelow(AtomOrder.number("y"), AtomOrder.number("z"));
    });
  });
});
