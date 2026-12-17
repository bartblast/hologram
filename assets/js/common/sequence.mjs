"use strict";

export default class Sequence {
  // Made public to make tests easier
  value = 0;

  // Moves the sequence up to n, so that the next number is larger than n. A sequence already past
  // n stays where it is.
  advanceTo(n) {
    this.value = Math.max(this.value, n);
  }

  current() {
    return this.value;
  }

  next() {
    return ++this.value;
  }

  reset() {
    this.value = 0;
  }
}
