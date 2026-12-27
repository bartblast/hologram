"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import PerformanceTimer from "../../assets/js/performance_timer.mjs";

defineRuntimeGlobals();

describe("PerformanceTimer", () => {
  let performanceNowStub;

  beforeEach(() => {
    performanceNowStub = sinon.stub(performance, "now");
    performanceNowStub.onCall(0).returns(1_000); // start time
  });

  afterEach(() => {
    sinon.restore();
  });

  describe("diff()", () => {
    it("returns time in microseconds when difference is less than 1 ms", () => {
      performanceNowStub.onCall(1).returns(1_000.5); // end time

      const startTime = PerformanceTimer.start();
      const result = PerformanceTimer.diff(startTime);

      assert.equal(result, "500 μs");
    });

    it("returns time in milliseconds when difference is 1 ms or greater", () => {
      performanceNowStub.onCall(1).returns(1_002.7); // end time

      const startTime = PerformanceTimer.start();
      const result = PerformanceTimer.diff(startTime);

      assert.equal(result, "3 ms");
    });

    it("returns the time until the given end time", () => {
      const startTime = PerformanceTimer.start();
      const result = PerformanceTimer.diff(startTime, 1_005);

      assert.equal(result, "5 ms");
    });
  });

  describe("record()", () => {
    afterEach(() => {
      delete globalThis.Hologram.timings;
    });

    it("adds the entry with the current time to the timings array", () => {
      globalThis.Hologram.timings = [];

      PerformanceTimer.record({kind: "render", ms: 5});

      assert.deepStrictEqual(globalThis.Hologram.timings, [
        {kind: "render", ms: 5, at: 1_000},
      ]);
    });

    it("does nothing without a timings array", () => {
      PerformanceTimer.record({kind: "render", ms: 5});

      assert.isUndefined(globalThis.Hologram.timings);
    });
  });

  describe("start()", () => {
    it("returns current timestamp", () => {
      const result = PerformanceTimer.start();

      assert.isNumber(result);
      assert.equal(result, 1_000);
    });
  });
});
