"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import Timer from "../../../assets/js/erts/timer.mjs";

defineRuntimeGlobals();

const MAX_DELAY = 2 ** 31 - 1;

describe("Timer", () => {
  let clock, onExpire;

  beforeEach(() => {
    clock = sinon.useFakeTimers({
      toFake: ["setTimeout", "clearTimeout", "performance"],
    });

    onExpire = sinon.spy();
  });

  afterEach(() => {
    sinon.restore();
    clock.restore();
  });

  // Takes performance.now() off the fake clock, so a test sets its value on its own.
  function stubNow(value) {
    clock.restore();
    clock = sinon.useFakeTimers({toFake: ["setTimeout", "clearTimeout"]});

    return sinon.stub(performance, "now").returns(value);
  }

  describe("expiring", () => {
    it("expires after the deadline and not before", () => {
      clock.tick(100);
      new Timer(150, onExpire);

      clock.tick(49);
      sinon.assert.notCalled(onExpire);

      clock.tick(2);
      sinon.assert.calledOnceWithExactly(onExpire);
    });

    it("expires once", () => {
      new Timer(10, onExpire);
      clock.tick(1_000);

      sinon.assert.calledOnce(onExpire);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("expires for a deadline in the past, but not before the constructor returns", () => {
      clock.tick(100);
      new Timer(50, onExpire);
      sinon.assert.notCalled(onExpire);

      clock.tick(1);
      sinon.assert.calledOnce(onExpire);
    });

    // Browsers wrap a delay below -2^31 to a positive one. Node doesn't, so this checks the delay itself.
    it("sets no negative delay for a deadline that passed longer ago than the longest JS timeout", () => {
      stubNow(MAX_DELAY + 1_000);
      const setTimeoutSpy = sinon.spy(globalThis, "setTimeout");
      new Timer(0, onExpire);

      sinon.assert.calledOnceWithExactly(setTimeoutSpy, sinon.match.func, 0);

      clock.tick(0);
      sinon.assert.calledOnce(onExpire);
    });

    it("waits again when the JS timeout fires before the deadline", () => {
      const now = stubNow(0);
      new Timer(10, onExpire);

      // The JS timeout fires, but the clock the deadline is in is behind.
      now.returns(9.5);
      clock.tick(11);
      sinon.assert.notCalled(onExpire);
      assert.strictEqual(clock.countTimers(), 1);

      now.returns(10);
      clock.tick(2);
      sinon.assert.calledOnce(onExpire);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("expires in deadline order when the time left has a floating-point error", () => {
      const now = stubNow(28.3);
      const firstDeadline = 28.3 + 100;
      assert.isAbove(firstDeadline - 28.3, 100);

      const expired = [];
      new Timer(firstDeadline, () => expired.push("first"));

      // This one has no error, so only the first one could wait longer than it should.
      now.returns(29);
      new Timer(29 + 100, () => expired.push("second"));

      now.returns(1_000);
      clock.tick(1_000);
      assert.deepStrictEqual(expired, ["first", "second"]);
    });

    it("expires for a deadline longer away than the longest JS timeout", () => {
      const deadline = 2 * MAX_DELAY + 1_000;
      new Timer(deadline, onExpire);

      clock.tick(deadline - 1);
      sinon.assert.notCalled(onExpire);

      clock.tick(2);
      sinon.assert.calledOnce(onExpire);
    });
  });

  describe("cancel()", () => {
    it("before the deadline", () => {
      const timer = new Timer(10, onExpire);
      timer.cancel();

      assert.strictEqual(clock.countTimers(), 0);
      assert.isNull(timer.onExpire);

      clock.tick(1_000);
      sinon.assert.notCalled(onExpire);
    });

    it("after a JS timeout that fired before the deadline", () => {
      const timer = new Timer(MAX_DELAY + 1_000, onExpire);
      clock.tick(MAX_DELAY);
      timer.cancel();

      assert.strictEqual(clock.countTimers(), 0);
    });

    it("after the timer expired", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(11);
      timer.cancel();

      clock.tick(1_000);
      sinon.assert.calledOnce(onExpire);
    });

    it("twice", () => {
      const timer = new Timer(10, onExpire);
      timer.cancel();
      timer.cancel();

      clock.tick(1_000);
      sinon.assert.notCalled(onExpire);
    });
  });

  describe("pause()", () => {
    it("keeps the timer from expiring", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(4);
      timer.pause();
      assert.strictEqual(clock.countTimers(), 0);

      clock.tick(1_000);
      sinon.assert.notCalled(onExpire);
    });

    it("keeps the time left when called twice", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(4);
      timer.pause();

      clock.tick(3);
      timer.pause();

      assert.strictEqual(timer.timeLeft(), 6);
    });

    it("does nothing after the timer expired", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(11);
      timer.pause();
      timer.resume();

      assert.isNull(timer.pausedTimeLeft);
      assert.strictEqual(clock.countTimers(), 0);
      sinon.assert.calledOnce(onExpire);
    });

    it("does nothing after the timer was cancelled", () => {
      const timer = new Timer(10, onExpire);
      timer.cancel();
      timer.pause();
      timer.resume();

      assert.isNull(timer.pausedTimeLeft);
      assert.strictEqual(clock.countTimers(), 0);
    });
  });

  describe("resume()", () => {
    it("goes on with the time left at the pause", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(4);
      timer.pause();

      clock.tick(1_000);
      timer.resume();
      assert.strictEqual(timer.timeLeft(), 6);

      clock.tick(5);
      sinon.assert.notCalled(onExpire);

      clock.tick(2);
      sinon.assert.calledOnceWithExactly(onExpire);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("keeps a fraction of a millisecond", () => {
      const now = stubNow(0);
      const timer = new Timer(10, onExpire);

      now.returns(3.75);
      timer.pause();

      now.returns(100);
      timer.resume();

      assert.strictEqual(timer.deadline, 106.25);
    });

    it("keeps the order of timers with the same deadline when they get the same now", () => {
      const now = stubNow(0);
      const expired = [];
      const first = new Timer(10, () => expired.push("first"));
      const second = new Timer(10, () => expired.push("second"));

      first.pause(3.5);
      second.pause(3.5);

      // The clock crosses a whole millisecond of the time left between the two calls.
      now.returns(50);
      first.resume(50);
      now.returns(50.6);
      second.resume(50);

      assert.strictEqual(first.deadline, 56.5);
      assert.strictEqual(second.deadline, 56.5);

      now.returns(100);
      clock.tick(100);
      assert.deepStrictEqual(expired, ["first", "second"]);
    });

    it("goes on after each of several pauses", () => {
      const timer = new Timer(10, onExpire);

      clock.tick(4);
      timer.pause();
      clock.tick(100);
      timer.resume();

      clock.tick(3);
      timer.pause();
      clock.tick(100);
      timer.resume();
      assert.strictEqual(timer.timeLeft(), 3);

      clock.tick(4);
      sinon.assert.calledOnce(onExpire);
    });

    it("expires a timer whose deadline had passed at the pause, but not before it returns", () => {
      const now = stubNow(0);
      const timer = new Timer(10, onExpire);

      // The deadline passes, but the JS timeout hasn't fired yet.
      now.returns(15);
      timer.pause();

      now.returns(100);
      clock.tick(1_000);
      timer.resume();
      sinon.assert.notCalled(onExpire);

      clock.tick(1);
      sinon.assert.calledOnce(onExpire);
    });

    it("does nothing when the timer isn't paused", () => {
      const timer = new Timer(10, onExpire);
      clock.tick(4);
      timer.resume();

      assert.strictEqual(timer.deadline, 10);
      assert.strictEqual(clock.countTimers(), 1);
    });

    it("does nothing after the paused timer was cancelled", () => {
      const timer = new Timer(10, onExpire);
      timer.pause();
      timer.cancel();
      assert.isNull(timer.pausedTimeLeft);

      timer.resume();
      assert.strictEqual(clock.countTimers(), 0);

      clock.tick(1_000);
      sinon.assert.notCalled(onExpire);
    });
  });

  describe("timeLeft()", () => {
    it("gives the milliseconds until the deadline", () => {
      const timer = new Timer(10, onExpire);
      assert.strictEqual(timer.timeLeft(), 10);

      clock.tick(4);
      assert.strictEqual(timer.timeLeft(), 6);
    });

    it("rounds up", () => {
      const now = stubNow(0);
      const timer = new Timer(10, onExpire);

      now.returns(8.9);
      assert.strictEqual(timer.timeLeft(), 2);

      now.returns(9.9);
      assert.strictEqual(timer.timeLeft(), 1);
    });

    it("doesn't round a floating-point error up to a whole millisecond", () => {
      const now = 28.3;
      const deadline = now + 100;
      assert.isAbove(deadline - now, 100);

      stubNow(now);
      const timer = new Timer(deadline, onExpire);

      assert.strictEqual(timer.timeLeft(), 100);
    });

    it("doesn't round the bigger floating-point error of a far deadline up", () => {
      const now = 1.3;
      const time = 2 ** 35 - 1;
      const deadline = now + time;
      assert.isAbove(deadline - now, time + 1e-6);

      stubNow(now);
      const timer = new Timer(deadline, onExpire);

      assert.strictEqual(timer.timeLeft(), time);
    });

    it("stands still while the timer is paused", () => {
      const now = stubNow(0);
      const timer = new Timer(10, onExpire);

      now.returns(3.75);
      timer.pause();
      assert.strictEqual(timer.timeLeft(), 7);

      now.returns(1_000);
      assert.strictEqual(timer.timeLeft(), 7);
    });

    it("gives 0 for a timer paused past the deadline", () => {
      const now = stubNow(0);
      const timer = new Timer(10, onExpire);

      now.returns(15);
      timer.pause();

      assert.strictEqual(timer.timeLeft(), 0);
    });

    it("gives 0 at the deadline and past it", () => {
      const timer = new Timer(10, onExpire);

      clock.tick(10);
      assert.strictEqual(timer.timeLeft(), 0);

      clock.tick(5);
      assert.strictEqual(timer.timeLeft(), 0);
    });
  });
});
