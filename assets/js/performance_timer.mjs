"use strict";

export default class PerformanceTimer {
  static diff(startTime, endTime = performance.now()) {
    const diff = endTime - startTime;

    if (diff < 1) {
      return `${Math.round(diff * 1000)} μs`;
    }

    return `${Math.round(diff)} ms`;
  }

  // Records a timing when a benchmark asked for them by putting an array at
  // globalThis.Hologram.timings before the page script ran. The time is unrounded, and "at" is
  // the time of the push since the navigation started.
  static record(entry) {
    const timings = globalThis.Hologram.timings;

    if (Array.isArray(timings)) {
      timings.push({...entry, at: performance.now()});
    }
  }

  static start() {
    return performance.now();
  }
}
