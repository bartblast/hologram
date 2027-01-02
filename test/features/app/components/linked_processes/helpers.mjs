const helpers = {
  // Settles once the test calls globalThis.__releaseAnswer().
  hold() {
    return new Promise((resolve) => {
      globalThis.__releaseAnswer = resolve;
    });
  },

  // Tells the test that the process has sent its answer.
  markAnswered() {
    globalThis.__answered = true;
  },

  // Keeps each count outside the pages, so that the test can see a process count after its page was left.
  recordCount(counter, count) {
    globalThis.__counts ??= {};
    (globalThis.__counts[counter] ??= []).push(count);
  },
};

export default helpers;
