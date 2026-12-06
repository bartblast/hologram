"use strict";

// What a fake clock replaces and a test must give back. A test that leaves one of these faked
// breaks every file after it: the runtime's timers are armed for real and cleared through a fake
// that does not know them, so a retry or a watchdog nothing can cancel fires in a later test. A
// throwing root afterEach stops the run, so the run ends at the test that leaked, named in the
// error, and the leak is fixed where it is made. The original is still put back, for the root
// hooks Mocha runs after that.
const ORIGINALS = {
  Date: globalThis.Date,
  clearInterval: globalThis.clearInterval,
  clearTimeout: globalThis.clearTimeout,
  setInterval: globalThis.setInterval,
  setTimeout: globalThis.setTimeout,
};

// The sync settings the client reads through globalThis.Hologram.sync. A file that leaves them
// changed makes a later file's test pass or fail depending on which file ran before it. Each test
// is checked against the value it started with, and each top-level suite against the run's
// starting value, which catches a before hook with no after hook to undo it. The value is put
// back either way, and the leak is failed by name.
const SYNC_LEAK = "globalThis.Hologram.sync changed";

function currentSync() {
  return globalThis.Hologram?.sync;
}

function restoreSync(value) {
  if (globalThis.Hologram) {
    globalThis.Hologram.sync = value;
  }
}

let runStartSync;
let testStartSync;

export const mochaHooks = {
  beforeAll() {
    runStartSync = currentSync();

    for (const suite of this.test.parent.suites) {
      suite.afterAll("check the sync global", () => {
        if (currentSync() !== runStartSync) {
          restoreSync(runStartSync);

          throw new Error(
            `${suite.fullTitle()} (${suite.file}) left ${SYNC_LEAK}`,
          );
        }
      });
    }
  },

  beforeEach() {
    testStartSync = currentSync();
  },

  afterEach() {
    const leaks = [];

    for (const [name, original] of Object.entries(ORIGINALS)) {
      if (globalThis[name] !== original) {
        globalThis[name] = original;
        leaks.push(`globalThis.${name} replaced`);
      }
    }

    if (currentSync() !== testStartSync) {
      restoreSync(testStartSync);
      leaks.push(SYNC_LEAK);
    }

    if (leaks.length > 0) {
      throw new Error(
        `${this.currentTest.fullTitle()} left ${leaks.join(", ")}`,
      );
    }
  },
};
