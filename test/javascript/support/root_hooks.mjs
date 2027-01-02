"use strict";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";
import AwaitedReplies from "../../../assets/js/awaited_replies.mjs";
import AwaitingActions from "../../../assets/js/awaiting_actions.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import LeftPageStores from "../../../assets/js/left_page_stores.mjs";
import PendingActions from "../../../assets/js/pending_actions.mjs";

import {defineRuntimeGlobals} from "./runtime_globals.mjs";

// The client numbers atoms by when it first compares them (see AtomOrder), and a flat map sorts its
// top-level atom keys by those numbers. Numbering these atoms here, before any test file loads,
// gives them the same order whether a test runs alone or in the full run, where files that ran
// before would have numbered them in another order. A test that asserts an order coming from a map
// with two or more atom keys uses only atoms on this list: add to the list rather than reshaping
// the test.
const SEEDED_ATOMS = [
  "__struct__",
  "__exception__",
  ..."abcdefghijklmnopqrstuvwxyz",
  "calendar",
  "day",
  "month",
  "year",
  "original",
  "reason",
];

for (const name of SEEDED_ATOMS) {
  AtomOrder.number(name);
}

// Defined here, before any test file loads, so that every test file has the runtime globals, also
// when it runs alone. The call comes after the loop above, so that it can't number an atom before
// the seeded ones.
defineRuntimeGlobals();

// The real timer functions, kept before the wrappers below take their place on globalThis.
const REAL_TIMERS = {
  clearInterval: globalThis.clearInterval,
  clearTimeout: globalThis.clearTimeout,
  setInterval: globalThis.setInterval,
  setTimeout: globalThis.setTimeout,
};

// A real timer a test sets and leaves pending is a leak: it fires in a later test, often in
// another file, and nothing points back to the test that set it. #2337's identity asks used up a
// later test's stubbed fetch answers that way. The wrappers below track each timer set while a
// test runs, and root afterEach clears the ones still pending and fails the test by name, with
// where each timer was set.
//
// Only the timers jsdom sets for storage, selectionchange and toggle events are left out: nothing in
// the runtime listens to those events, and about 280 tests queue one through Logger and the session
// storage writes. Any other timer jsdom sets counts, like the one for a history move, which fires
// popstate. The guard decides by the timer's direct caller only, so a runtime listener that jsdom's
// event dispatch calls is still tracked.
//
// Only a passed test's timers are reported. Any other test's are only cleared: a test that failed,
// or whose beforeEach hook failed, often leaves a deadline or a retry armed, and a throwing root
// afterEach ends the whole run, which would hide every failure after it.
//
// Known limit: work a test leaves running on a promise can arm a timer after the check, and that
// timer belongs to no test or to a later one. No test does that today.
const pendingTimers = new Map();

let currentTest = null;

// The first stack line outside this file and outside sinon, whose spies and stubs on setTimeout add
// their own frames.
function directCaller(callSite) {
  const lines = callSite.stack.split("\n").slice(1);

  return (
    lines.find(
      (line) =>
        !line.includes("root_hooks.mjs") && !/[\\/]sinon[\\/]/.test(line),
    ) ?? lines[0]
  );
}

const IGNORED_JSDOM_EVENT_SOURCE =
  /node_modules[\\/]jsdom[\\/]lib[\\/]jsdom[\\/]living[\\/](?:webstorage[\\/]Storage-impl|selection[\\/]Selection-impl|nodes[\\/]HTMLDetailsElement-impl)\.js:/;

// Whether jsdom set the timer for a storage, selectionchange or toggle event.
function isIgnoredJsdomEventTimer(caller) {
  return IGNORED_JSDOM_EVENT_SOURCE.test(caller);
}

// "at fn (file:///.../test/javascript/x.mjs:1:2)" becomes "test/javascript/x.mjs:1:2".
function formatCaller(caller) {
  const location = caller
    .trim()
    .replace(/^at /, "")
    .replace(/^.*\((.*)\)$/, "$1");

  return location.replace(
    /^(?:file:\/\/)?.*?[\\/](?=(?:test|assets)[\\/])/,
    "",
  );
}

function wrapSet(kind, removeOnFire) {
  const realSet = REAL_TIMERS[kind];

  return function (callback, delay, ...args) {
    if (currentTest === null || typeof callback !== "function") {
      return realSet(callback, delay, ...args);
    }

    const caller = directCaller(new Error());

    if (isIgnoredJsdomEventTimer(caller)) {
      return realSet(callback, delay, ...args);
    }

    let key;

    const wrappedCallback = removeOnFire
      ? function (...callbackArgs) {
          pendingTimers.delete(key);
          return callback.apply(this, callbackArgs);
        }
      : callback;

    const handle = realSet(wrappedCallback, delay, ...args);
    key = Number(handle);
    pendingTimers.set(key, {caller, delay, kind, test: currentTest});

    return handle;
  };
}

function wrapClear(kind) {
  const realClear = REAL_TIMERS[kind];

  return function (handle) {
    pendingTimers.delete(Number(handle));
    return realClear(handle);
  };
}

globalThis.setTimeout = wrapSet("setTimeout", true);
globalThis.setInterval = wrapSet("setInterval", false);
globalThis.clearTimeout = wrapClear("clearTimeout");
globalThis.clearInterval = wrapClear("clearInterval");

// Clears every timer the test left pending and returns how each was set.
function clearPendingTimers(test) {
  const left = [];

  for (const [key, timer] of pendingTimers) {
    if (timer.test !== test) {
      continue;
    }

    pendingTimers.delete(key);

    if (timer.kind === "setTimeout") {
      REAL_TIMERS.clearTimeout(key);
    } else {
      REAL_TIMERS.clearInterval(key);
    }

    left.push(
      `a real ${timer.kind} (${timer.delay ?? 0} ms) set at ${formatCaller(timer.caller)}`,
    );
  }

  return left;
}

// What a fake clock replaces and a test must give back: the real Date and the timer wrappers
// above. A test that leaves one of these faked breaks every file after it: the runtime's timers are
// armed for real and cleared through a fake that does not know them, so a retry or a watchdog
// nothing can cancel fires in a later test. A throwing root afterEach stops the run, so the run
// ends at the test that leaked, named in the error, and the leak is fixed where it is made. The
// original is still put back, for the root hooks Mocha runs after that.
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
    currentTest = this.currentTest;
    testStartSync = currentSync();
  },

  afterEach() {
    const leaks = [];

    // Tests put the page epochs back, so a later test's page can have the epoch of an earlier
    // test's one, and would take up what that one still waited for.
    AwaitedReplies.beforeunloadAt = null;
    AwaitedReplies.lists.clear();
    AwaitingActions.lists.clear();
    LeftPageStores.windows.clear();
    PendingActions.lists.clear();

    ERTS.callStack.backtraceDepth = ERTS.callStack.DEFAULT_BACKTRACE_DEPTH;
    ERTS.systemFlags.reset();

    for (const [name, original] of Object.entries(ORIGINALS)) {
      if (globalThis[name] !== original) {
        globalThis[name] = original;
        leaks.push(`globalThis.${name} replaced`);
      }
    }

    // The processes a test leaves behind. After the real timer functions are back, which it cancels
    // the processes' timers with, and before the check for the timers a test left.
    ERTS.scheduler.reset();

    if (currentSync() !== testStartSync) {
      restoreSync(testStartSync);
      leaks.push(SYNC_LEAK);
    }

    const timersLeft = clearPendingTimers(this.currentTest);

    if (this.currentTest.isPassed()) {
      leaks.push(...timersLeft);
    }

    currentTest = null;

    if (leaks.length > 0) {
      throw new Error(
        `${this.currentTest.fullTitle()} left ${leaks.join(", ")}`,
      );
    }
  },
};
