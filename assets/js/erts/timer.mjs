"use strict";

// One wait on the browser's event loop, with a JS timeout of its own. It knows nothing about
// processes: the scheduler (erts/scheduler.mjs) builds receive timeouts and message timers on it.
//
// The deadline is in performance.now() milliseconds, the clock Erlang's monotonic time is built on. The
// two differ by ERTS.clockOffset, see ERTS.monotonicTime().
//
// A timer never expires before its deadline, but it can expire late. The JS timeout runs when the
// timer's thread is free, and browsers slow timeouts down in background tabs.
//
// A paused timer doesn't expire, and the time it has left stands still. Once resumed, it goes on with
// that time.
//
// Fields:
// - deadline: the time it expires at. While it's paused, the one it had at the pause.
// - onExpire: the function to call when it expires. Null once it has expired or been cancelled.
// - pausedTimeLeft: the milliseconds it had left at the pause, not rounded, and negative when the
//   deadline had passed. Null when it isn't paused.
// - timeoutId: the ID of the pending JS timeout. Null while it's paused, and once it has expired or
//   been cancelled.

// The longest delay setTimeout takes. Browsers convert the delay to a signed 32-bit integer, so a
// longer one wraps, and the callback can run at once or at some wrong time.
const MAX_DELAY = 2 ** 31 - 1;

// The lowest rounding error wholeTimeLeft() allows for. Less than any clock step that matters.
const MIN_ROUNDING_ERROR = 1e-6;

export default class Timer {
  constructor(deadline, onExpire) {
    this.deadline = deadline;
    this.onExpire = onExpire;
    this.pausedTimeLeft = null;
    this.timeoutId = null;

    this.schedule();
  }

  // Makes the timer never expire. Does nothing when it has expired or been cancelled already.
  cancel() {
    clearTimeout(this.timeoutId);
    this.timeoutId = null;
    this.onExpire = null;
    this.pausedTimeLeft = null;
  }

  // Runs when the JS timeout fires, which can be before the deadline: when the delay was capped, or
  // when the clock is coarse.
  handleTimeout() {
    if (performance.now() < this.deadline) {
      this.schedule();
      return;
    }

    const onExpire = this.onExpire;
    this.timeoutId = null;
    this.onExpire = null;

    onExpire();
  }

  // Stops the time until resume(). Does nothing when the timer is paused already, or has expired or
  // been cancelled. To pause several timers at once, give each the same now, and then the same one to
  // resume() too: timers with the same deadline then still expire in the order they are resumed in.
  pause(now = performance.now()) {
    if (this.onExpire === null || this.pausedTimeLeft !== null) {
      return;
    }

    clearTimeout(this.timeoutId);
    this.timeoutId = null;
    this.pausedTimeLeft = this.deadline - now;
  }

  // Goes on with the time left at the pause. When the deadline had passed by then, the timer expires
  // soon after, but not before this returns. Does nothing when the timer isn't paused. For now, see
  // pause().
  resume(now = performance.now()) {
    if (this.pausedTimeLeft === null) {
      return;
    }

    this.deadline = now + this.pausedTimeLeft;
    this.pausedTimeLeft = null;

    this.schedule(now);
  }

  // The extra millisecond matches the BEAM, which rounds a timeout up to its next clock tick. It
  // also covers Node and Firefox, where a JS timeout can fire up to 1 ms early by performance.now().
  //
  // The delay can't be negative, because one below -2^31 would wrap to a positive one, and a deadline
  // that passed that long ago would expire late instead of at once.
  schedule(now = performance.now()) {
    const delay = this.wholeTimeLeft(now) + 1;

    this.timeoutId = setTimeout(
      () => this.handleTimeout(),
      Math.min(Math.max(delay, 0), MAX_DELAY),
    );
  }

  // The whole milliseconds left until the deadline, rounded up. 0 once the deadline has passed. While
  // the timer is paused, the ones it had left at the pause.
  timeLeft() {
    return Math.max(this.wholeTimeLeft(), 0);
  }

  // The whole milliseconds left until the deadline, rounded up. Negative once the deadline has passed.
  // While the timer is paused, the ones it had left at the pause.
  //
  // The deadline is usually performance.now() plus a whole number of milliseconds, and the time left
  // computed back from it can be off by a floating-point rounding error, which would round up to a
  // whole millisecond. The error grows with the deadline.
  wholeTimeLeft(now = performance.now()) {
    const timeLeft = this.pausedTimeLeft ?? this.deadline - now;

    const roundingError = Math.max(
      Math.abs(this.deadline) * Number.EPSILON,
      MIN_ROUNDING_ERROR,
    );

    return Math.ceil(timeLeft - roundingError);
  }
}
