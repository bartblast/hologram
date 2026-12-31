"use strict";

// One wait on the browser's event loop, with a JS timeout of its own. It knows nothing about
// processes: the scheduler (erts/scheduler.mjs) builds receive timeouts and message timers on it.
//
// The deadline is in performance.now() milliseconds, the clock Erlang's monotonic time is built on. The
// two differ by ERTS.clockOffset, see ERTS.monotonicTime().
//
// A timer never expires before its deadline, but it can expire late. The JS timeout runs when the
// main thread is free, and browsers slow timeouts down in background tabs.
//
// Fields:
// - deadline: the time it expires at.
// - onExpire: the function to call when it expires. Null once it has expired or been cancelled.
// - timeoutId: the ID of the pending JS timeout. Null once it has expired or been cancelled.

// The longest delay setTimeout takes. Browsers convert the delay to a signed 32-bit integer, so a
// longer one wraps, and the callback can run at once or at some wrong time.
const MAX_DELAY = 2 ** 31 - 1;

// The lowest rounding error wholeTimeLeft() allows for. Less than any clock step that matters.
const MIN_ROUNDING_ERROR = 1e-6;

export default class Timer {
  constructor(deadline, onExpire) {
    this.deadline = deadline;
    this.onExpire = onExpire;
    this.timeoutId = null;

    this.schedule();
  }

  // Makes the timer never expire. Does nothing when it has expired or been cancelled already.
  cancel() {
    clearTimeout(this.timeoutId);
    this.timeoutId = null;
    this.onExpire = null;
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

  // The extra millisecond matches the BEAM, which rounds a timeout up to its next clock tick. It
  // also covers Node and Firefox, where a JS timeout can fire up to 1 ms early by performance.now().
  //
  // The delay can't be negative, because one below -2^31 would wrap to a positive one, and a deadline
  // that passed that long ago would expire late instead of at once.
  schedule() {
    const delay = this.wholeTimeLeft() + 1;

    this.timeoutId = setTimeout(
      () => this.handleTimeout(),
      Math.min(Math.max(delay, 0), MAX_DELAY),
    );
  }

  // The whole milliseconds left until the deadline, rounded up. 0 once the deadline has passed.
  timeLeft() {
    return Math.max(this.wholeTimeLeft(), 0);
  }

  // The whole milliseconds left until the deadline, rounded up. Negative once the deadline has passed.
  //
  // The deadline is usually performance.now() plus a whole number of milliseconds, and the time left
  // computed back from it can be off by a floating-point rounding error, which would round up to a
  // whole millisecond. The error grows with the deadline.
  wholeTimeLeft() {
    const roundingError = Math.max(
      Math.abs(this.deadline) * Number.EPSILON,
      MIN_ROUNDING_ERROR,
    );

    return Math.ceil(this.deadline - performance.now() - roundingError);
  }
}
