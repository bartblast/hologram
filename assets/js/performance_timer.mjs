"use strict";

export default class PerformanceTimer {
  static diff(startTime, endTime = performance.now()) {
    const diff = endTime - startTime;

    if (diff < 1) {
      return `${Math.round(diff * 1000)} μs`;
    }

    return `${Math.round(diff)} ms`;
  }

  static start() {
    return performance.now();
  }
}
