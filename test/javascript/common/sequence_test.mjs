"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Sequence from "../../../assets/js/common/sequence.mjs";

defineRuntimeGlobals();

describe("Sequence", () => {
  describe("advanceTo()", () => {
    it("moves the sequence up to the given number", () => {
      const sequence = new Sequence();

      sequence.next();
      sequence.advanceTo(5);

      assert.equal(sequence.current(), 5);
      assert.equal(sequence.next(), 6);
    });

    it("keeps the sequence when it is already past the given number", () => {
      const sequence = new Sequence();

      sequence.next();
      sequence.next();
      sequence.next();
      sequence.advanceTo(2);

      assert.equal(sequence.current(), 3);
      assert.equal(sequence.next(), 4);
    });
  });

  it("current()", () => {
    const sequence = new Sequence();

    assert.equal(sequence.current(), 0);

    sequence.next();
    sequence.next();

    assert.equal(sequence.current(), 2);
  });

  it("next()", () => {
    const sequence = new Sequence();

    assert.equal(sequence.next(), 1);
    assert.equal(sequence.next(), 2);
  });

  it("reset()", () => {
    const sequence = new Sequence();

    sequence.next();
    sequence.next();
    sequence.reset();

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.equal(sequence.value, 0);
  });
});
