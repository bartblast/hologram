"use strict";

import {assert, sinon} from "./support/helpers.mjs";

import Clock from "../../assets/js/clock.mjs";

describe("Clock", () => {
  // A wall clock frozen at a known millisecond, so every expectation below is that millisecond's
  // stamp rather than whatever the machine's clock happens to read.
  const nowMs = 1_756_100_000_123;

  let timers;

  beforeEach(() => {
    Clock.reset();
    timers = sinon.useFakeTimers(nowMs);
  });

  afterEach(() => {
    timers.restore();
  });

  describe("last()", () => {
    it("answers zero before anything is stamped or observed", () => {
      assert.equal(Clock.last(), 0);
    });

    it("answers the stamp just issued", () => {
      Clock.stamp();

      assert.equal(Clock.last(), nowMs * 1000);
    });

    it("answers a stamp observed above the last issued", () => {
      Clock.stamp();
      Clock.observe(nowMs * 1000 + 5000);

      assert.equal(Clock.last(), nowMs * 1000 + 5000);
    });
  });

  describe("observe()", () => {
    it("lifts the clock above a stamp ahead of the wall clock", () => {
      Clock.observe(nowMs * 1000 + 5000);

      assert.equal(Clock.stamp(), nowMs * 1000 + 5001);
    });

    it("leaves the clock alone for a stamp behind it", () => {
      Clock.observe(nowMs * 1000 - 5000);

      assert.equal(Clock.stamp(), nowMs * 1000);
    });

    it("leaves the clock alone for a stamp it has already authored", () => {
      const stamp = Clock.stamp();

      Clock.observe(stamp);

      assert.equal(Clock.stamp(), stamp + 1);
    });
  });

  describe("reset()", () => {
    it("forgets what the clock authored", () => {
      Clock.stamp();
      Clock.stamp();
      Clock.reset();

      assert.equal(Clock.stamp(), nowMs * 1000);
    });

    it("forgets what the clock observed", () => {
      Clock.observe(nowMs * 1000 + 5000);
      Clock.reset();

      assert.equal(Clock.stamp(), nowMs * 1000);
    });
  });

  describe("stamp()", () => {
    it("increases strictly within one millisecond", () => {
      assert.equal(Clock.stamp(), nowMs * 1000);
      assert.equal(Clock.stamp(), nowMs * 1000 + 1);
      assert.equal(Clock.stamp(), nowMs * 1000 + 2);
    });

    it("stays under the largest integer JavaScript holds exactly", () => {
      assert.isBelow(Clock.stamp(), Number.MAX_SAFE_INTEGER);
    });

    it("answers the wall clock in microseconds", () => {
      assert.equal(Clock.stamp(), nowMs * 1000);
    });

    it("goes on increasing after the wall clock steps back", () => {
      Clock.stamp();
      timers.setSystemTime(nowMs - 60_000);

      assert.equal(Clock.stamp(), nowMs * 1000 + 1);
    });

    it("takes the wall clock forward with it", () => {
      Clock.stamp();
      timers.tick(1);

      assert.equal(Clock.stamp(), (nowMs + 1) * 1000);
    });
  });
});
