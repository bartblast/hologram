const helpers = {
  // Settles once the test calls globalThis.__releaseReports().
  hold() {
    return new Promise((resolve) => {
      globalThis.__releaseReports = resolve;
    });
  },

  // Tells the test that the process has made all its calls.
  markReported() {
    globalThis.__reported = true;
  },
};

export default helpers;
