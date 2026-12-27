const helpers = {
  neverSettle() {
    return new Promise(() => {});
  },

  // A test that has to choose when the value arrives sets globalThis.pendingSlowValues to a list, and
  // calls the functions collected there instead of waiting for the timer.
  slowValue(ms) {
    return new Promise((resolve) => {
      const settle = () => resolve(ms);

      if (globalThis.pendingSlowValues) {
        globalThis.pendingSlowValues.push(settle);
      } else {
        setTimeout(settle, ms);
      }
    });
  },
};

export default helpers;
