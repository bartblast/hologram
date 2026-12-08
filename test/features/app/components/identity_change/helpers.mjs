const helpers = {
  // Settles once the test calls globalThis.__releaseHold().
  hold() {
    return new Promise((resolve) => {
      globalThis.__releaseHold = resolve;
    });
  },
};

export default helpers;
