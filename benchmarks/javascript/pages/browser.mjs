/* eslint-disable hologram/no-term-field-access -- DevTools protocol messages and WebSocket events, not terms */

"use strict";

// The browser part of the pages benchmark, which the driver in benchmarks/pages runs as
// `node browser.mjs <spec path>`. It drives headless Chrome over the DevTools protocol and writes
// what it measured as JSON to the path the spec names.
//
// The spec: {sides: [{name, url}], pages: [path], timed: [{path, steps, navLink, oneRun}], runs,
// warmup, output: path, profile: path}. Chrome's profile goes in the folder profile names, which is
// removed at the end. Each load is in a browser context of its own, so the sides share no cookies
// or storage, and in a window 800 by 600 pixels.
//
// Sizes: each page loads once per side, and the Hologram bundles it loaded are fetched to measure
// their raw, gzip and Brotli sizes.
//
// Timings: each timed page loads on both sides in turn, first the warm-up loads, then two passes
// of counted loads, the pages one after another in each pass. A load records what the runtime's
// timing recorder pushes to globalThis.Hologram.timings, runs the page's steps, see
// benchmarks/pages/scenarios/pages.exs, then clicks its nav link, and turns the entries into the
// load's samples: per measurement name, the times in milliseconds. oneRun names the measurements
// the steps can take only once per load, and a load that has one any other number of times fails
// the run. A side whose Hologram records nothing has no recorder, and then no timings are taken.
//
// A page reaches only its own origin: every other origin and the site's own analytics script are
// blocked, so third-party scripts neither count nor run. Its frames, workers and WebSockets could
// still reach the other side's server, and nothing else. A load fails the run when the page
// throws or logs a console error, or its document answers with an error status, since a broken
// bundle would make every number meaningless.

import {spawn} from "node:child_process";
import {readFileSync, rmSync, writeFileSync} from "node:fs";
import zlib from "node:zlib";

const DEFAULT_CHROME_PATH =
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

// Where Hologram serves its runtime, page and chunk bundles.
const HOLOGRAM_STATIC_PATH = "/hologram/";

// How long a load may take to fire its load event, and then to go quiet.
const LOAD_TIMEOUT_MS = 30_000;

// How long the page must make no requests after its load event before it counts as loaded, so
// the bundles it imports after boot are listed too.
const QUIET_MS = 500;

// How long Chrome may take to print its DevTools address.
const LAUNCH_TIMEOUT_MS = 30_000;

// How long Chrome may take to answer a command. A page whose main thread never yields answers none,
// and its own time limits never fire. Far longer than the longest command that does end: a repeat
// step takes a few seconds, and a wait for sync gives up after a minute.
const COMMAND_TIMEOUT_MS = 300_000;

// How long Chrome may take to answer the commands that close a page or Chrome itself, which a stuck
// page could hold up.
const CLOSE_TIMEOUT_MS = 10_000;

// The window each load gets. Narrower than a desktop layout's breakpoint, so a page's drawer
// menu and its actions are there to measure.
const VIEWPORT = {deviceScaleFactor: 1, height: 600, mobile: false, width: 800};

// How long a step may wait for the page: for the entries it waits for, for the sync stream to say
// the browser holds everything, and for a navigation to render the next page.
const WAIT_TIMEOUT_MS = 20_000;
const SYNC_TIMEOUT_MS = 30_000;
const NAVIGATION_TIMEOUT_MS = 10_000;

// What a wait for a document's boot render says when none came.
const NO_RENDER = "no render was recorded";

// How long a page whose navigation failed may take to tell its state, and to draw a frame for it.
const STATE_TIMEOUT_MS = 5_000;
const FRAME_TIMEOUT_MS = 1_000;

// How long the page must make no requests and record nothing before its nav link is clicked, so
// what it wrote is saved, and no late render of the page being left, like one confirming a write,
// is taken for the next page's.
const SETTLE_MS = 300;

// The longest random wait between a frame and the click on the nav link, about three frames long,
// so the clicks spread over the whole frame.
const MAX_CLICK_DELAY_MS = 50;

// How long the page must make no IndexedDB writes after the sync stream says it holds everything,
// so the browser has saved what the stream sent.
const STORAGE_QUIET_MS = 500;

// Key codes of the named keys a step may press. A one-character key types its character.
const KEY_CODES = {
  ArrowDown: 40,
  ArrowLeft: 37,
  ArrowRight: 39,
  ArrowUp: 38,
  Backspace: 8,
  Delete: 46,
  Enter: 13,
  Escape: 27,
  Tab: 9,
};

// Runs in a timed load's every document before the page's own scripts. It gives the runtime the
// array its timing recorder pushes to, and keeps what the steps wait on in
// globalThis.__pagesBenchmark: when the sync stream first said the browser holds everything, the
// runtime's IndexedDB writes in progress, when the last one ended and how many failed, whether its
// database was opened, the last pointerdown, how many times each action ran, and waiters the pushes
// and those events wake. For a navigation that fails it also keeps the last pointer events and the
// file operations in progress, since the runtime saves the page being left to a file before it
// shows the next one.
const RECORDER_SCRIPT = `(() => {
  const bench = {
    abortedWrites: 0,
    counts: new Map(),
    databaseOpened: false,
    fileOperations: new Map(),
    lastPointerDownAt: null,
    lastPushAt: 0,
    lastWriteAt: 0,
    navigatedAt: null,
    pointerEvents: [],
    pushedRender: null,
    syncedAt: null,
    taskRender: null,
    waiters: new Set(),
    writes: 0,
  };

  const currentPath = () => location.pathname + location.search;

  const timings = [];

  timings.push = function (...entries) {
    const before = this.length;
    const length = Array.prototype.push.apply(this, entries);

    for (const [index, entry] of entries.entries()) {
      if (entry.kind === "action") {
        bench.counts.set(entry.name, bench.count(entry.name) + 1);
      } else if (bench.taskRender === null && this[before + index - 1]?.kind !== "action") {
        // Held until the running script ends, for a push of the history that follows in it.
        bench.taskRender = entry;
        queueMicrotask(() => (bench.taskRender = null));
      }
    }

    bench.lastPushAt = performance.now();
    bench.notify();
    return length;
  };

  bench.notify = () => {
    for (const waiter of [...bench.waiters]) {
      waiter();
    }
  };

  // Resolves once the test passes, checked now, on every push or event, and every pollMs when
  // given, for what nothing announces, like a URL change. Rejects after timeoutMs.
  bench.until = (test, timeoutMs, what, pollMs = null) =>
    new Promise((resolve, reject) => {
      if (test()) {
        resolve();
        return;
      }

      const done = () => {
        clearTimeout(timer);
        clearInterval(poll);
        bench.waiters.delete(waiter);
      };

      const waiter = () => {
        if (test()) {
          done();
          resolve();
        }
      };

      const timer = setTimeout(() => {
        done();
        reject(new Error(what + " within " + timeoutMs + " ms"));
      }, timeoutMs);

      const poll = pollMs === null ? null : setInterval(waiter, pollMs);

      bench.waiters.add(waiter);
    });

  bench.count = (action) => bench.counts.get(action) ?? 0;

  // The first element the selector finds that's shown, scrolled into view, with its middle in the
  // window, or null when there's none.
  bench.locate = (selector) => {
    for (const element of document.querySelectorAll(selector)) {
      if (!element.checkVisibility()) {
        continue;
      }

      element.scrollIntoView({behavior: "instant", block: "center", inline: "center"});

      const rect = element.getBoundingClientRect();
      const x = rect.left + rect.width / 2;
      const y = rect.top + rect.height / 2;

      if (rect.width > 0 && rect.height > 0 && x >= 0 && y >= 0 && x < innerWidth && y < innerHeight) {
        return {element, x, y};
      }
    }

    return null;
  };

  // Runs the steps of a repeat step the given times, and returns how long that took and the waits of
  // every run, each with the action, its entries recorded before the run and how many it waited for.
  // The steps run in the page, with events made here, since driving each from outside takes several round trips.
  // The runtime times an action and its render itself, so how the event came doesn't count. The
  // page gets a turn between runs, for what it has waiting. An element is located again only when
  // it isn't the first shown that matches, since locating makes the browser lay out the page. For the
  // same reason it goes unnoticed when that first one loses its size, or only moves, since a click is
  // sent to the element itself. A mouse_down locates every time, since its action is likely to read where it was.
  bench.repeat = async (times, steps, timeoutMs) => {
    const startAt = performance.now();
    const located = new Map();
    const turn = new MessageChannel();
    const waits = [];
    let mouse = null;

    const locate = (selector) => {
      const isShown = (element) => element.matches(selector) && element.checkVisibility();
      const first = [...document.querySelectorAll(selector)].find(isShown);

      // The one located can be a later one, since it has to have a size, which the first may get.
      if (first === undefined || located.get(selector)?.element !== first) {
        const location = bench.locate(selector);

        if (location === null) {
          throw new Error("nothing shown matches " + selector);
        }

        located.set(selector, location);
      }

      return located.get(selector);
    };

    const dispatch = ({element, x, y}, type, buttons) => {
      const init = {bubbles: true, buttons, cancelable: true, clientX: x, clientY: y, composed: true, view: window};

      element.dispatchEvent(
        new PointerEvent("pointer" + type, {
          ...init,
          button: type === "move" ? -1 : 0,
          isPrimary: true,
          pointerId: 1,
          pointerType: "mouse",
        }),
      );

      element.dispatchEvent(new MouseEvent("mouse" + type, init));
    };

    for (let run = 0; run < times; run++) {
      const before = new Map(bench.counts);

      for (const [name, ...args] of steps) {
        switch (name) {
          case "click": {
            const location = locate(args[0]);
            dispatch(location, "down", 1);
            dispatch(location, "up", 0);
            location.element.click();
            break;
          }

          case "wait": {
            const [action, total] = args;
            const recorded = before.get(action) ?? 0;
            const target = recorded + total;

            waits.push([action, recorded, total]);

            if (bench.count(action) < target) {
              await bench.until(
                () => bench.count(action) >= target,
                timeoutMs,
                "run " + (run + 1) + " of a repeat recorded no " + total + " " + action + " entries",
              );
            }
            break;
          }

          case "mouse_down":
            located.delete(args[0]);
            mouse = locate(args[0]);
            dispatch(mouse, "down", 1);
            break;

          case "mouse_up":
            dispatch(mouse, "up", 0);
            break;

          default:
            throw new Error("a repeat can't take the step " + name);
        }
      }

      await new Promise((resolve) => {
        turn.port1.onmessage = resolve;
        turn.port2.postMessage(null);
      });
    }

    turn.port1.close();

    return {ms: performance.now() - startAt, waits};
  };

  // Resolves once the given time has passed since what lastAt returns, which may move meanwhile.
  bench.quiet = async (lastAt, quietMs, timeoutMs, what) => {
    const deadline = performance.now() + timeoutMs;

    for (;;) {
      const idle = performance.now() - lastAt();

      if (idle >= quietMs) {
        return;
      }

      if (performance.now() + quietMs - idle > deadline) {
        throw new Error(what + " within " + timeoutMs + " ms");
      }

      await new Promise((resolve) => setTimeout(resolve, quietMs - idle));
    }
  };

  // The render that showed the page a click navigated to: the first that follows no action after
  // the history moved to the link's URL since the click. The page being left can still render after
  // the click, until the runtime has the next page and pushes its entry. A page whose code the
  // runtime holds already, like the one the link is on, renders right before that push, in the same
  // script.
  bench.navigationRender = (path, clickAt) =>
    currentPath() === path && bench.navigatedAt > clickAt
      ? (bench.pushedRender ??
        timings.find(
          (entry, index) =>
            entry.kind === "render" &&
            entry.at > bench.navigatedAt &&
            timings[index - 1]?.kind !== "action",
        ))
      : undefined;

  // What tells why a navigation didn't end, with how many milliseconds ago each thing happened, so
  // it reads the same when the click loaded another document, which holds nothing from before it:
  // where the page is and whether it still draws frames, what the click hit, what its storage is
  // doing, and the last entries.
  bench.navigationState = async (frameTimeoutMs) => {
    // Before the wait for a frame, so the times line up with those of the requests.
    const now = performance.now();

    const frame = await Promise.race([
      new Promise((resolve) => requestAnimationFrame(() => resolve("drawn"))),
      new Promise((resolve) =>
        setTimeout(() => resolve("none within " + frameTimeoutMs + " ms"), frameTimeoutMs),
      ),
    ]);

    const ago = (at) => (at === null ? null : Math.round(now - at));

    return {
      documentLoadedAgo: ago(0),
      fileOperationsWaiting: [...bench.fileOperations.values()].map(({at, name}) => [name, ago(at)]),
      frame,
      indexedDbWritesWaiting: bench.writes,
      lastEntries: timings.slice(-5).map(({at, kind, name}) => [kind, name, ago(at)]),
      path: currentPath(),
      navigatedAgo: ago(bench.navigatedAt),
      pointerEvents: bench.pointerEvents.map(({at, target, type}) => [
        type,
        target.outerHTML?.slice(0, 120) ?? target.nodeName,
        ago(at),
      ]),
      visibility: document.visibilityState,
    };
  };

  // A link to the page's own URL pushes an entry too, which leaves the URL as it was. Replacing an
  // entry is a navigation only when it changes the URL.
  for (const method of ["pushState", "replaceState"]) {
    const native = history[method];

    history[method] = function (...args) {
      const pathBefore = currentPath();
      const result = native.apply(this, args);

      if (method === "pushState" || currentPath() !== pathBefore) {
        bench.navigatedAt = performance.now();
        bench.pushedRender = bench.taskRender;
      }

      return result;
    };
  }

  (globalThis.Hologram ??= {}).timings = timings;
  globalThis.__pagesBenchmark = bench;

  addEventListener(
    "pointerdown",
    (event) => {
      bench.lastPointerDownAt = event.timeStamp;
    },
    {capture: true},
  );

  for (const type of ["pointerdown", "pointerup", "click"]) {
    addEventListener(
      type,
      (event) => {
        bench.pointerEvents.push({at: event.timeStamp, target: event.target, type});

        if (bench.pointerEvents.length > 3) {
          bench.pointerEvents.shift();
        }
      },
      {capture: true},
    );
  }

  for (const [prototype, names] of [
    [globalThis.StorageManager?.prototype, ["getDirectory"]],
    [globalThis.FileSystemDirectoryHandle?.prototype, ["getFileHandle"]],
    [globalThis.FileSystemFileHandle?.prototype, ["createWritable"]],
    [globalThis.FileSystemWritableFileStream?.prototype, ["write"]],
    [globalThis.WritableStream?.prototype, ["close"]],
  ]) {
    for (const name of names) {
      const native = prototype?.[name];

      if (!native) {
        continue;
      }

      prototype[name] = function (...args) {
        const operation = {};
        const end = () => bench.fileOperations.delete(operation);
        const result = native.apply(this, args);

        bench.fileOperations.set(operation, {at: performance.now(), name});
        result.then(end, end);

        return result;
      };
    }
  }

  const NativeEventSource = globalThis.EventSource;

  globalThis.EventSource = class extends NativeEventSource {
    constructor(...args) {
      super(...args);

      // An app can have streams of its own, which say nothing about the runtime's data.
      if (new URL(this.url).pathname !== "/hologram/sse") {
        return;
      }

      this.addEventListener("synced", (event) => {
        if (bench.syncedAt === null && JSON.parse(event.data).scope === "all") {
          bench.syncedAt = performance.now();
          bench.notify();
        }
      });
    }
  };

  // An app can have databases of its own, which say nothing about what the runtime saved.
  const isRuntimeDatabase = (name) => String(name).startsWith("hologram.");
  const open = IDBFactory.prototype.open;

  IDBFactory.prototype.open = function (...args) {
    const request = open.apply(this, args);

    if (isRuntimeDatabase(args[0])) {
      request.addEventListener("success", () => {
        bench.databaseOpened = true;
      });
    }

    return request;
  };

  const transaction = IDBDatabase.prototype.transaction;

  IDBDatabase.prototype.transaction = function (stores, mode, ...rest) {
    if (mode !== "readwrite" || !isRuntimeDatabase(this.name)) {
      return transaction.call(this, stores, mode, ...rest);
    }

    let tx;

    try {
      tx = transaction.call(this, stores, mode, ...rest);
    } catch (error) {
      // What it would have written is lost, as with an aborted one.
      bench.abortedWrites++;
      throw error;
    }

    bench.writes++;
    bench.lastWriteAt = performance.now();

    const end = () => {
      bench.writes--;
      bench.lastWriteAt = performance.now();
      bench.notify();
    };

    tx.addEventListener("complete", end);
    tx.addEventListener("abort", () => {
      bench.abortedWrites++;
      end();
    });

    return tx;
  };
})();`;

// Chrome didn't answer a command in time.
class CommandTimeoutError extends Error {}

class Cdp {
  #listeners = new Set();
  #nextId = 1;
  #pending = new Map();
  #ws;

  static async connect(url) {
    const ws = new WebSocket(url);

    await new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve, {once: true});

      ws.addEventListener(
        "error",
        () => reject(new Error(`can't connect to Chrome at ${url}`)),
        {once: true},
      );
    });

    return new Cdp(ws);
  }

  constructor(ws) {
    this.#ws = ws;

    ws.addEventListener("message", (event) =>
      this.#receive(JSON.parse(event.data)),
    );

    ws.addEventListener("close", () => {
      for (const {method, reject, timer} of this.#pending.values()) {
        clearTimeout(timer);
        reject(new Error(`${method}: the connection to Chrome closed`));
      }

      this.#pending.clear();
    });
  }

  close() {
    this.#ws.close();
  }

  // Calls the listener with every event, and returns a function that stops it.
  on(listener) {
    this.#listeners.add(listener);

    return () => this.#listeners.delete(listener);
  }

  // Sends the command and returns its result. Rejects when Chrome doesn't answer it in time.
  send(
    method,
    params = {},
    sessionId = undefined,
    timeoutMs = COMMAND_TIMEOUT_MS,
  ) {
    // Nothing would ever answer it.
    if (this.#ws.readyState !== WebSocket.OPEN) {
      return Promise.reject(
        new Error(`${method}: the connection to Chrome closed`),
      );
    }

    const id = this.#nextId++;

    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.#pending.delete(id);

        reject(
          new CommandTimeoutError(
            `${method}: no answer within ${timeoutMs} ms`,
          ),
        );
      }, timeoutMs);

      this.#pending.set(id, {method, resolve, reject, timer});
      this.#ws.send(JSON.stringify({id, method, params, sessionId}));
    });
  }

  #receive(message) {
    if (message.id === undefined) {
      for (const listener of this.#listeners) {
        listener(message);
      }

      return;
    }

    const call = this.#pending.get(message.id);

    if (!call) {
      return;
    }

    this.#pending.delete(message.id);
    clearTimeout(call.timer);

    if (message.error) {
      call.reject(new Error(`${call.method}: ${message.error.message}`));
    } else {
      call.resolve(message.result);
    }
  }
}

// Starts headless Chrome on a free port with a throwaway profile in the given folder, and returns
// it with its DevTools address once it prints it. It reaches nothing but the servers at
// the given URLs: what each page blocks doesn't cover its frames, workers and WebSockets.
async function launchChrome(userDataDir, serverUrls) {
  const chromePath = process.env.CHROME_PATH || DEFAULT_CHROME_PATH;

  // The first rule that matches decides.
  const hostRules = [
    ...serverUrls.map((serverUrl) => {
      const {hostname, port, protocol} = new URL(serverUrl);
      const address = `${hostname}:${port || (protocol === "https:" ? 443 : 80)}`;

      return `MAP ${address} ${address}`;
    }),
    "MAP * ~NOTFOUND",
  ];

  const args = [
    "--headless=new",
    "--remote-debugging-port=0",
    `--host-resolver-rules=${hostRules.join(", ")}`,
    `--user-data-dir=${userDataDir}`,
    "--disable-background-timer-throttling",
    "--disable-renderer-backgrounding",
    "--no-default-browser-check",
    "--no-first-run",
    "about:blank",
  ];

  const chrome = spawn(chromePath, args, {stdio: ["ignore", "ignore", "pipe"]});

  const wsUrl = await new Promise((resolve, reject) => {
    let stderr = "";

    const timer = setTimeout(
      () => fail(`Chrome didn't start within ${LAUNCH_TIMEOUT_MS} ms`),
      LAUNCH_TIMEOUT_MS,
    );

    function fail(reason) {
      clearTimeout(timer);
      chrome.kill("SIGKILL");
      removeProfile(userDataDir);
      reject(new Error(`${reason}, its output:\n\n${stderr}`));
    }

    chrome.on("error", (error) => fail(`can't start ${chromePath}: ${error}`));

    chrome.on("exit", (code) => fail(`Chrome exited with ${code}`));

    // Chrome can print more later, and taking the exit listeners off again then would take the one
    // that close waits with.
    const onOutput = (data) => {
      stderr += data;
      const match = stderr.match(/DevTools listening on (ws:\/\/\S+)/);

      if (match) {
        clearTimeout(timer);
        chrome.removeAllListeners("exit");
        chrome.stderr.off("data", onOutput);

        // Read on, so a full pipe never stops Chrome.
        chrome.stderr.resume();
        resolve(match[1]);
      }
    };

    chrome.stderr.on("data", onOutput);
  });

  let cdp;

  try {
    cdp = await Cdp.connect(wsUrl);
  } catch (error) {
    chrome.kill("SIGKILL");
    removeProfile(userDataDir);
    throw error;
  }

  const close = async () => {
    await cdp
      .send("Browser.close", {}, undefined, CLOSE_TIMEOUT_MS)
      .catch(() => {});
    cdp.close();

    if (chrome.exitCode === null && chrome.signalCode === null) {
      await new Promise((resolve) => {
        const timer = setTimeout(() => chrome.kill("SIGKILL"), 5_000);

        chrome.on("exit", () => {
          clearTimeout(timer);
          resolve();
        });
      });
    }

    // Helpers Chrome starts, like its crash handler, can outlive it with its stderr still open,
    // which would keep this process from ending.
    chrome.stderr.destroy();
    removeProfile(userDataDir);
  };

  return {cdp, close};
}

// Removes Chrome's throwaway profile. Chrome may still be writing to it while it dies, so a
// failed removal only leaves the folder for the next run to remove, never hides the run's error.
function removeProfile(userDataDir) {
  try {
    rmSync(userDataDir, {force: true, maxRetries: 3, recursive: true});
  } catch {
    // Left for the next run.
  }
}

// Loads the URL in a new browser context, waits until it has loaded and gone quiet, and returns
// the page with the requests it made. The init script, when given, runs in each of the page's
// documents before its own scripts. Throws when the load fails, the document answers with an
// error status, the page ends up at another URL, or it throws or logs a console error. The page
// keeps collecting errors until it's closed, see checkErrors.
async function loadPage(cdp, url, initScript = null) {
  const {host, origin} = new URL(url);
  const {browserContextId} = await cdp.send("Target.createBrowserContext", {
    disposeOnDetach: true,
  });

  const page = {
    browserContextId,
    documentLoaderId: null,
    documentUrl: null,
    errors: [],
    inFlight: new Set(),
    lastActivity: performance.now(),
    loaded: false,
    mainFrameId: null,
    requests: new Map(),
    sessionId: null,
    step: "its load",
    stop: () => {},
    url,
  };

  try {
    const {targetId} = await cdp.send("Target.createTarget", {
      browserContextId,
      url: "about:blank",
    });

    const {sessionId} = await cdp.send("Target.attachToTarget", {
      flatten: true,
      targetId,
    });

    page.sessionId = sessionId;

    page.stop = cdp.on((message) => {
      if (message.sessionId === sessionId) {
        receivePageEvent(page, message.method, message.params);
      }
    });

    await Promise.all([
      cdp.send("Network.enable", {}, sessionId),
      cdp.send("Page.enable", {}, sessionId),
      cdp.send("Runtime.enable", {}, sessionId),
      cdp.send("Emulation.setDeviceMetricsOverride", VIEWPORT, sessionId),
    ]);

    // The first pattern that matches decides.
    await cdp.send(
      "Network.setBlockedURLs",
      {
        urlPatterns: [
          {block: true, urlPattern: `${origin}/assets/analytics.js`},
          {block: false, urlPattern: `${origin}/*`},
          {block: false, urlPattern: `ws://${host}/*`},
          {block: true, urlPattern: "*://*:*/*"},
        ],
      },
      sessionId,
    );

    if (initScript !== null) {
      await cdp.send(
        "Page.addScriptToEvaluateOnNewDocument",
        {source: initScript},
        sessionId,
      );
    }

    await cdp.send("Page.bringToFront", {}, sessionId);

    await loadDocument(cdp, page, async () => {
      const {errorText} = await cdp.send("Page.navigate", {url}, sessionId);

      if (errorText) {
        throw new Error(`loading ${url} failed: ${errorText}`);
      }
    });

    checkDocumentUrl(page, url);

    return page;
  } catch (error) {
    throw await closeFailedPage(cdp, page, error);
  }
}

// Starts a document load with the given function, like a navigation or a reload, and waits until
// it has loaded and gone quiet. Throws as loadPage does.
async function loadDocument(cdp, page, start) {
  page.documentLoaderId = null;
  page.loaded = false;

  await start();

  const deadline = performance.now() + LOAD_TIMEOUT_MS;

  while (
    !page.loaded ||
    page.inFlight.size > 0 ||
    performance.now() - page.lastActivity < QUIET_MS
  ) {
    if (performance.now() > deadline) {
      throw new Error(
        `${page.url} didn't load and go quiet within ${LOAD_TIMEOUT_MS} ms`,
      );
    }

    await sleep(50);
  }

  // A page can replace its first document during the load, like by reloading itself, so the one it
  // ended at counts. The request that loads a document has the id of the document's loader.
  const status = page.requests.get(page.documentLoaderId)?.status ?? null;

  if (status === null || status >= 400) {
    throw new Error(`${page.url} answered with status ${status}`);
  }

  checkErrors(page);
}

// Throws when the load of the URL ended at another one, like a login page, which one side alone
// could lead to. The page's URL is kept without its fragment.
function checkDocumentUrl(page, url) {
  if (page.documentUrl !== url.split("#")[0]) {
    throw new Error(`${url} led to another page, ${page.documentUrl}`);
  }
}

// Throws when the page has thrown or logged a console error since it loaded.
function checkErrors(page) {
  if (page.errors.length > 0) {
    throw new Error(`${page.url} failed:\n\n${page.errors.join("\n")}`);
  }
}

// Adds to the error's message what the page itself threw or logged, likely why its load failed,
// and, when the page stopped answering, which page it was and at which step.
function withPageDetails(page, error) {
  if (error instanceof CommandTimeoutError) {
    error.message = `${page.url} stopped answering at ${page.step}, its main thread likely never yields: ${error.message}`;
  }

  if (page.errors.length > 0 && !error.message.includes(page.errors[0])) {
    error.message += `\n\nThe page reported:\n\n${page.errors.join("\n")}`;
  }

  return error;
}

// What tells why a navigation clicked at the given time didn't end: the requests made since, those
// still waiting included, and the page's own state, see bench.navigationState.
async function describeNavigation(cdp, page, clickedAt) {
  const now = performance.now();

  const requests = [...page.requests.values()]
    .filter(
      ({endedAt, startedAt}) =>
        startedAt >= clickedAt || endedAt === null || endedAt >= clickedAt,
    )
    .map(
      ({
        endedAt,
        failure,
        isPageData,
        method,
        startedAt,
        status,
        type,
        url,
      }) => {
        const started = `${method} ${url} (${type}), sent ${Math.round(now - startedAt)} ms ago`;
        const pageData = isPageData ? " with page data" : "";
        const answer =
          status === null ? "no answer" : `status ${status}${pageData}`;

        const end =
          endedAt === null
            ? "still waiting"
            : `${failure ?? "finished"} after ${Math.round(endedAt - startedAt)} ms`;

        return `${started}, ${answer}, ${end}`;
      },
    );

  // A page that's stuck never answers.
  const state = await Promise.race([
    evaluate(
      cdp,
      page,
      `__pagesBenchmark.navigationState(${FRAME_TIMEOUT_MS})`,
    ).then(
      (result) =>
        Object.entries(result)
          .map(([key, value]) => `${key}: ${JSON.stringify(value)}`)
          .join("\n"),
      (error) => `couldn't be read: ${error.message}`,
    ),
    sleep(STATE_TIMEOUT_MS).then(
      () => `the page didn't answer within ${STATE_TIMEOUT_MS} ms`,
    ),
  ]);

  return [
    `\n\nThe nav link on ${page.url} was clicked ${Math.round(now - clickedAt)} ms ago. The requests since, and those open before:\n`,
    requests.length > 0 ? requests.join("\n") : "none",
    "\nThe page's state, in milliseconds ago:\n",
    state,
  ].join("\n");
}

function receivePageEvent(page, method, params) {
  switch (method) {
    case "Network.requestWillBeSent": {
      const {origin, pathname} = new URL(params.request.url);

      // A redirect keeps its request's id, so a redirected write still counts as one.
      const isWrite =
        page.requests.get(params.requestId)?.isWrite ||
        (origin === new URL(page.url).origin && pathname === "/hologram/write");

      page.requests.set(params.requestId, {
        endedAt: null,
        failure: null,
        isConfirmed: false,
        isPageData: false,
        isWrite,
        loaderId: params.loaderId,
        method: params.request.method,
        startedAt: performance.now(),
        status: null,
        type: params.type,
        url: params.request.url,
      });

      // The page's event stream stays open for as long as the page does, so waiting for it to
      // finish would never end. A video downloads as it plays, which takes as long as the video.
      // A request to another origin is blocked, and one for an embedded frame is never reported as
      // finished. A request redirected away from the origin stops counting.
      if (
        params.type !== "EventSource" &&
        params.type !== "Media" &&
        origin === new URL(page.url).origin
      ) {
        page.inFlight.add(params.requestId);
        page.lastActivity = performance.now();
      } else if (page.inFlight.delete(params.requestId)) {
        page.lastActivity = performance.now();
      }
      break;
    }

    case "Network.responseReceived": {
      const request = page.requests.get(params.requestId);

      if (request) {
        request.status = params.response.status;

        request.isPageData = Object.keys(params.response.headers).some(
          (name) => name.toLowerCase() === "hologram-page-data",
        );
      }
      break;
    }

    case "Network.loadingFinished":
    case "Network.loadingFailed": {
      const request = page.requests.get(params.requestId);

      if (request) {
        request.endedAt = performance.now();
        request.failure =
          method === "Network.loadingFailed"
            ? `failed (${params.errorText})`
            : null;
      }

      if (page.inFlight.delete(params.requestId)) {
        page.lastActivity = performance.now();
      }
      break;
    }

    // Never sent for a navigation that keeps the document, like the runtime's own.
    case "Page.frameNavigated":
      if (!params.frame.parentId) {
        page.documentShownAt = performance.now();
        page.documentLoaderId = params.frame.loaderId;
        page.mainFrameId = params.frame.id;
        page.documentUrl = params.frame.url;

        // What the document before it still had in flight ended with it, and Chrome doesn't always
        // say so.
        for (const id of page.inFlight) {
          if (page.requests.get(id).loaderId !== params.frame.loaderId) {
            page.inFlight.delete(id);
          }
        }
      }
      break;

    // A page can move on without a new document, like with history.replaceState.
    case "Page.navigatedWithinDocument":
      if (params.frameId === page.mainFrameId) {
        page.documentUrl = params.url.split("#")[0];
      }
      break;

    case "Page.loadEventFired":
      page.loaded = true;
      break;

    case "Runtime.consoleAPICalled":
      if (params.type === "error") {
        page.errors.push(
          `console error: ${params.args.map(describeValue).join(" ")}`,
        );
      }
      break;

    case "Runtime.exceptionThrown": {
      const details = params.exceptionDetails;

      page.errors.push(
        `exception: ${details.exception?.description ?? details.text}`,
      );
      break;
    }
  }
}

// Closes the page's browser context, so nothing of the page runs on during the next load. Throws
// when Chrome doesn't confirm it.
async function closePage(cdp, page) {
  page.step = "its closing";
  page.stop();

  await cdp.send(
    "Target.disposeBrowserContext",
    {browserContextId: page.browserContextId},
    undefined,
    CLOSE_TIMEOUT_MS,
  );
}

// Closes the page after an error, and returns the error with the page's details. The error is the
// one worth reporting, so one from the closing is dropped.
async function closeFailedPage(cdp, page, error) {
  const detailed = withPageDetails(page, error);
  await closePage(cdp, page).catch(() => {});

  return detailed;
}

function describeValue(value) {
  return value.value ?? value.description ?? value.type;
}

// The Hologram bundles the page loaded from its own origin, in the order it asked for them. One whose
// load failed or never ended, like one the page canceled or left behind for another document, doesn't
// count, and neither does one the page only asked the headers of, unless another request loaded it.
function hologramBundleUrls(page, origin) {
  const urls = [...page.requests.values()]
    .filter(
      ({endedAt, failure, method}) =>
        endedAt !== null && failure === null && method === "GET",
    )
    .map((request) => new URL(request.url))
    .filter(
      (url) =>
        url.origin === origin &&
        url.pathname.startsWith(HOLOGRAM_STATIC_PATH) &&
        url.pathname.endsWith(".js"),
    )
    .map((url) => url.href);

  return [...new Set(urls)];
}

// Fetches the file. Throws when it doesn't arrive whole in time.
async function fetchFile(url) {
  // The signal covers reading the body too.
  const signal = AbortSignal.timeout(LOAD_TIMEOUT_MS);

  try {
    // A redirect could lead to another origin, so it fails like any answer that isn't the file.
    const response = await fetch(url, {redirect: "manual", signal});

    if (!response.ok) {
      throw new Error(`answered with ${response.status}`);
    }

    return Buffer.from(await response.arrayBuffer());
  } catch (error) {
    throw new Error(`fetching ${url} failed: ${error.message}`, {cause: error});
  }
}

async function measureFile(url) {
  const body = await fetchFile(url);

  const brotli = zlib.brotliCompressSync(body, {
    params: {
      [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
      [zlib.constants.BROTLI_PARAM_SIZE_HINT]: body.length,
    },
  });

  return {
    brotli: brotli.length,
    gzip: zlib.gzipSync(body, {level: 9}).length,
    path: new URL(url).pathname,
    raw: body.length,
  };
}

async function measureSizes(cdp, sides, paths) {
  const results = [];

  for (const pagePath of paths) {
    const sizes = {};

    for (const side of sides) {
      const url = new URL(pagePath, side.url).href;
      const page = await loadPage(cdp, url);

      try {
        const bundleUrls = hologramBundleUrls(page, new URL(side.url).origin);

        if (bundleUrls.length === 0) {
          throw new Error(`${url} loaded no Hologram bundles`);
        }

        sizes[side.name] = [];

        for (const bundleUrl of bundleUrls) {
          sizes[side.name].push(await measureFile(bundleUrl));
        }

        // What the page logged meanwhile arrives before the answer to a command sent after it.
        page.step = "the measuring of its bundles";
        await evaluate(cdp, page, "null");
        checkErrors(page);
        await closePage(cdp, page);
      } catch (error) {
        throw await closeFailedPage(cdp, page, error);
      }
    }

    results.push({path: pagePath, sizes});
    console.log(`sizes: ${pagePath}`);
  }

  return results;
}

// Evaluates the expression in the page, awaiting it when it's a promise, and returns its value.
// Throws when the page doesn't answer within the timeout.
async function evaluate(cdp, page, expression, timeoutMs = COMMAND_TIMEOUT_MS) {
  const {exceptionDetails, result} = await cdp.send(
    "Runtime.evaluate",
    {awaitPromise: true, expression, returnByValue: true},
    page.sessionId,
    timeoutMs,
  );

  if (exceptionDetails) {
    const reason =
      exceptionDetails.exception?.description ?? exceptionDetails.text;

    throw new Error(`${page.url}: ${reason}`);
  }

  return result.value;
}

// Where the first element the selector finds that's shown lies once scrolled into view: its
// middle in the window, and its link's path with its query for a link. Throws when no such element is there.
async function locate(cdp, page, selector) {
  const location = await evaluate(
    cdp,
    page,
    `(() => {
      const location = __pagesBenchmark.locate(${JSON.stringify(selector)});

      if (location === null) {
        return null;
      }

      const {element, x, y} = location;
      const url = element.href ? new URL(element.href) : null;

      return {path: url && url.pathname + url.search, x, y};
    })()`,
  );

  if (location === null) {
    throw new Error(`${page.url}: nothing shown matches ${selector}`);
  }

  return location;
}

async function dispatchMouse(cdp, page, type, x, y, pressed) {
  await cdp.send(
    "Input.dispatchMouseEvent",
    {
      button: type === "mouseMoved" && !pressed ? "none" : "left",
      buttons: pressed ? 1 : 0,
      clickCount: type === "mouseMoved" ? 0 : 1,
      type,
      x,
      y,
    },
    page.sessionId,
  );
}

// Clicks with real pointer events, since a link prefetches on pointerdown, which a click() from a
// script skips. Returns where it clicked.
async function click(cdp, page, selector) {
  const location = await locate(cdp, page, selector);
  const {x, y} = location;

  await dispatchMouse(cdp, page, "mouseMoved", x, y, false);
  await dispatchMouse(cdp, page, "mousePressed", x, y, true);
  await dispatchMouse(cdp, page, "mouseReleased", x, y, false);

  return location;
}

async function pressKey(cdp, page, key) {
  const text = [...key].length === 1 ? key : undefined;
  const keyCode = KEY_CODES[key];

  const params = {
    code: text === undefined ? key : undefined,
    key,
    nativeVirtualKeyCode: keyCode,
    windowsVirtualKeyCode: keyCode,
  };

  await cdp.send(
    "Input.dispatchKeyEvent",
    {...params, text, type: text === undefined ? "rawKeyDown" : "keyDown"},
    page.sessionId,
  );

  await cdp.send(
    "Input.dispatchKeyEvent",
    {...params, type: "keyUp"},
    page.sessionId,
  );
}

async function readTimings(cdp, page, timeoutMs = COMMAND_TIMEOUT_MS) {
  return evaluate(cdp, page, "globalThis.Hologram.timings", timeoutMs);
}

// Waits for the document's boot render, the first render it records, and returns its entry.
async function waitForBootRender(cdp, page, timeoutMs) {
  return evaluate(
    cdp,
    page,
    `__pagesBenchmark
      .until(
        () => Hologram.timings.some((entry) => entry.kind === "render"),
        ${timeoutMs},
        ${JSON.stringify(NO_RENDER)},
      )
      .then(() => Hologram.timings.find((entry) => entry.kind === "render"))`,
  );
}

// Waits for the sync stream to say the browser holds everything, then for its IndexedDB writes to
// end, and returns when the stream said it, since the navigation started.
async function waitSynced(cdp, page) {
  return evaluate(
    cdp,
    page,
    `(async () => {
      const bench = __pagesBenchmark;

      await bench.until(
        () => bench.syncedAt !== null,
        ${SYNC_TIMEOUT_MS},
        "the sync stream didn't say the browser holds everything",
      );

      // Counted from the synced event too, since the writes of its own frame start after it.
      await bench.quiet(
        () =>
          bench.writes > 0
            ? performance.now()
            : Math.max(bench.lastWriteAt, bench.syncedAt),
        ${STORAGE_QUIET_MS},
        ${SYNC_TIMEOUT_MS},
        "the IndexedDB writes didn't end",
      );

      // The runtime carries on from memory then, and a reload would fill the browser again instead
      // of reading back what it saved.
      if (!bench.databaseOpened) {
        throw new Error("the runtime opened no IndexedDB database, so it saves nothing in the browser");
      }

      if (bench.abortedWrites > 0) {
        throw new Error("IndexedDB aborted or refused " + bench.abortedWrites + " of the runtime's writes");
      }

      return bench.syncedAt;
    })()`,
  );
}

// Waits until the server has answered every request of the page, so what the steps wrote is saved
// before the document is left: a write sent late would be lost with the page, and one still being saved
// would run under the next load. Writes go one after another, so none may have started for a while.
//
// Throws when one of the page's writes wasn't confirmed, the writes of a document it has left
// included: the page only warns about it, and what the write left undone would change what the next
// loads of the side do.
async function waitRequestsEnd(
  cdp,
  page,
  deadline = performance.now() + WAIT_TIMEOUT_MS,
) {
  let checkedAt;

  // Reading the answers takes time, and a write that starts meanwhile needs the same wait and check.
  do {
    await waitRequestsQuiet(page, deadline);
    checkedAt = page.lastActivity;

    for (const [requestId, request] of [...page.requests]) {
      if (request.isWrite && !request.isConfirmed) {
        await checkWriteConfirmed(cdp, page, requestId, request, deadline);
        request.isConfirmed = true;
      }
    }
  } while (page.lastActivity !== checkedAt);
}

// Waits as waitRequestsEnd does, and returns the timing entries. A write can arrive while they're
// read, so it waits and reads again then, all within the time the requests have to end.
async function readFinalTimings(cdp, page) {
  const deadline = performance.now() + WAIT_TIMEOUT_MS;

  for (;;) {
    await waitRequestsEnd(cdp, page, deadline);
    const entries = await readTimings(
      cdp,
      page,
      Math.max(deadline - performance.now(), 0),
    );

    const isEveryWriteConfirmed = [...page.requests.values()].every(
      (request) => !request.isWrite || request.isConfirmed,
    );

    if (isEveryWriteConfirmed) {
      return entries;
    }
  }
}

// Waits until no request of the page is in progress and none has started or ended for a while.
async function waitRequestsQuiet(page, deadline) {
  while (
    page.inFlight.size > 0 ||
    performance.now() - page.lastActivity < SETTLE_MS
  ) {
    if (performance.now() > deadline) {
      const waiting = [...page.inFlight].map((id) => page.requests.get(id).url);

      throw new Error(
        `${page.url}: the page's requests didn't end within ${WAIT_TIMEOUT_MS} ms, still waiting: ${waiting.join(", ") || "none"}`,
      );
    }

    await sleep(50);
  }
}

// Throws unless the server's answer to the write request, which has ended, confirms the write and
// can be read by the deadline.
async function checkWriteConfirmed(cdp, page, requestId, request, deadline) {
  let answer = request.failure ?? `status ${request.status}`;

  if (request.failure === null && request.status === 200) {
    const {base64Encoded, body} = await cdp
      .send(
        "Network.getResponseBody",
        {requestId},
        page.sessionId,
        Math.max(deadline - performance.now(), 0),
      )
      .catch((error) => {
        if (error instanceof CommandTimeoutError) {
          throw new Error(
            `${page.url}: the answer to a write couldn't be read within the ${WAIT_TIMEOUT_MS} ms its requests have to end`,
          );
        }

        // Chrome drops a document's answers once the page leaves it.
        throw new Error(
          `${page.url}: the answer to a write couldn't be read: ${error.message}`,
          {cause: error},
        );
      });

    answer = base64Encoded ? Buffer.from(body, "base64").toString() : body;

    if (confirmsWrite(answer)) {
      return;
    }
  }

  throw new Error(`${page.url}: a write wasn't confirmed: ${answer}`);
}

// Whether the answer is the runtime's JSON confirming a write. A redirect can end at any page.
function confirmsWrite(answer) {
  try {
    return JSON.parse(answer)?.status === "confirmed";
  } catch {
    return false;
  }
}

// Adds a time to the samples under its measurement name. The kind says what was measured, like an
// action or a reload. Throws when the name already holds times of another kind, since their mean
// would say nothing.
function addSample(samples, kind, name, ms) {
  if (!samples.has(name)) {
    samples.set(name, {kind, times: []});
  }

  const sample = samples.get(name);

  if (sample.kind !== kind) {
    throw new Error(
      `the measurement name ${name} is used for both ${sample.kind} and ${kind} times`,
    );
  }

  sample.times.push(ms);
}

// Adds the kind of each of a load's samples to those of the page's loads before it. Throws when a
// name stood for another kind in one of them, like an action on one side and the render of an
// action on the other, since comparing those would say nothing.
function addKinds(kinds, samples, timedPage) {
  for (const [name, {kind}] of samples) {
    const known = kinds.get(name) ?? kind;

    if (known !== kind) {
      throw new Error(
        `the measurement name ${name} is used for both ${known} and ${kind} times in the loads of ${timedPage.path}`,
      );
    }

    kinds.set(name, kind);
  }
}

// Adds to what the steps waited for the given number of the action's entries that follow the first
// recorded ones, each as its place among the action's entries in the document, counted from 1.
function addWaitedFor(waitedFor, action, recorded, total) {
  if (!waitedFor.has(action)) {
    waitedFor.set(action, new Set());
  }

  for (let place = recorded + 1; place <= recorded + total; place++) {
    waitedFor.get(action).add(place);
  }
}

// Adds a document's action entries to the samples, and each action's render, the entry right after
// it. Only the entries the steps waited for count, see addWaitedFor, so a page that keeps acting
// while later steps run, like a game that ticks on, counts as many on every load. All entries of an
// action that no step waited for count, and all of a oneRun measurement, so one taken again is
// noticed.
function addDocumentSamples(samples, entries, waitedFor, oneRun) {
  const counts = new Map();

  entries.forEach((entry, index) => {
    if (entry.kind !== "action") {
      return;
    }

    const count = (counts.get(entry.name) ?? 0) + 1;
    counts.set(entry.name, count);

    const isWaitedFor = waitedFor.get(entry.name)?.has(count) ?? true;

    if (isWaitedFor || oneRun.includes(entry.name)) {
      addSample(samples, "action", entry.name, entry.ms);
    }

    const next = entries[index + 1];
    const renderName = `${entry.name} render`;

    if (
      next?.kind === "render" &&
      (isWaitedFor || oneRun.includes(renderName))
    ) {
      addSample(samples, "render", renderName, next.ms);
    }
  });
}

// Loads the page on the side with the timing recorder on, runs its steps, then clicks its nav
// link, and returns the load's samples, each name's kind and times in the order they first came, and
// how long its repeat steps took.
async function timedLoad(cdp, side, timedPage) {
  const url = new URL(timedPage.path, side.url).href;
  const page = await loadPage(cdp, url, RECORDER_SCRIPT);

  try {
    page.step = "its boot render";

    const samples = new Map();
    const boot = await waitForBootRender(cdp, page, WAIT_TIMEOUT_MS);

    addSample(samples, "load", "first load", boot.at);
    addSample(samples, "load", "boot render", boot.ms);

    // Per action, which of its entries in the current document the steps waited for.
    let waitedFor = new Map();
    let pressed = false;
    let mouse = {x: 0, y: 0};
    let repeatMs = 0;

    for (const step of timedPage.steps) {
      const [name, ...args] = step;
      page.step = `the step ${JSON.stringify(step)}`;

      switch (name) {
        case "click":
          await click(cdp, page, args[0]);
          break;

        case "wait": {
          const [action, total] = args;

          await evaluate(
            cdp,
            page,
            `__pagesBenchmark.until(
              () => __pagesBenchmark.count(${JSON.stringify(action)}) >= ${total},
              ${WAIT_TIMEOUT_MS},
              ${JSON.stringify(`no ${total} ${action} entries were recorded`)},
            )`,
          );

          addWaitedFor(waitedFor, action, 0, total);
          break;
        }

        case "key":
          await pressKey(cdp, page, args[0]);
          break;

        case "wait_synced": {
          const syncedAt = await waitSynced(cdp, page);

          if (args.length > 0) {
            addSample(samples, "sync", args[0], syncedAt);
          }
          break;
        }

        case "reload": {
          addDocumentSamples(
            samples,
            await readFinalTimings(cdp, page),
            waitedFor,
            timedPage.oneRun,
          );
          waitedFor = new Map();

          // The steps may have changed the URL since the load.
          const reloadedUrl = await evaluate(cdp, page, "location.href");

          await loadDocument(cdp, page, () =>
            cdp.send("Page.reload", {}, page.sessionId),
          );

          checkDocumentUrl(page, reloadedUrl);

          const reloadBoot = await waitForBootRender(
            cdp,
            page,
            WAIT_TIMEOUT_MS,
          );

          addSample(samples, "reload", args[0], reloadBoot.at);
          break;
        }

        case "pause":
          await sleep(args[0]);
          break;

        case "repeat": {
          const [times, steps] = args;

          const {ms, waits} = await evaluate(
            cdp,
            page,
            `__pagesBenchmark.repeat(
              ${times},
              ${JSON.stringify(steps)},
              ${WAIT_TIMEOUT_MS},
            )`,
          );

          // A run can record more entries than it waited for, so each run says which ones count.
          for (const [action, recorded, total] of waits) {
            addWaitedFor(waitedFor, action, recorded, total);
          }

          repeatMs += ms;
          break;
        }

        case "mouse_down": {
          const {x, y} = await locate(cdp, page, args[0]);

          // No move before the press, since a move over the element would run its move action
          // without the button down.
          await dispatchMouse(cdp, page, "mousePressed", x, y, true);
          mouse = {x, y};
          pressed = true;
          break;
        }

        case "mouse_move": {
          const [selector, dx, dy] = args;
          const {x, y} = await locate(cdp, page, selector);

          mouse = {x: x + dx, y: y + dy};
          await dispatchMouse(
            cdp,
            page,
            "mouseMoved",
            mouse.x,
            mouse.y,
            pressed,
          );
          break;
        }

        case "mouse_up":
          await dispatchMouse(
            cdp,
            page,
            "mouseReleased",
            mouse.x,
            mouse.y,
            false,
          );

          pressed = false;
          break;

        default:
          throw new Error(`unknown step ${name} on ${timedPage.path}`);
      }
    }

    page.step = "the end of its steps";
    await waitRequestsEnd(cdp, page);

    if (timedPage.navLink) {
      page.step = `the click on its nav link ${timedPage.navLink}`;

      await evaluate(
        cdp,
        page,
        `__pagesBenchmark.quiet(
          () => __pagesBenchmark.lastPushAt,
          ${SETTLE_MS},
          ${WAIT_TIMEOUT_MS},
          "the page didn't stop recording before its nav link was clicked",
        )`,
      );

      addDocumentSamples(
        samples,
        await readTimings(cdp, page),
        waitedFor,
        timedPage.oneRun,
      );

      // The steps and waits before it would put the click at about the same point of the browser's
      // frame in every load, and at a different one on each side, so one side would wait longer for
      // its frames. The navigation is timed from the pointerdown, so this wait isn't counted.
      await evaluate(
        cdp,
        page,
        `new Promise((resolve) =>
          requestAnimationFrame(() =>
            setTimeout(resolve, Math.random() * ${MAX_CLICK_DELAY_MS}),
          ),
        )`,
      );

      const clickedAt = performance.now();
      const {path} = await click(cdp, page, timedPage.navLink);

      const navigationMs = await evaluate(
        cdp,
        page,
        `(async () => {
          const bench = __pagesBenchmark;
          const clickAt = bench.lastPointerDownAt;
          const path = ${JSON.stringify(path)};

          await bench.until(
            () => bench.navigationRender(path, clickAt) !== undefined,
            ${NAVIGATION_TIMEOUT_MS},
            "the nav link didn't render " + path,
            20,
          );

          return bench.navigationRender(path, clickAt).at - clickAt;
        })()`,
      ).catch(async (error) => {
        const details = await describeNavigation(cdp, page, clickedAt);

        if (page.documentShownAt > clickedAt) {
          error.message = `${page.url}: the nav link loaded ${path} as a new document, and only a navigation that keeps the document can be timed`;
        }

        error.message += details;
        throw error;
      });

      addSample(samples, "navigation", "navigation", navigationMs);

      // The navigation or the page it shows may write too, and the page's own actions can start
      // only after its render, so the quiet time counts from here.
      page.step = "the end of its navigation";
      page.lastActivity = performance.now();
      await waitRequestsEnd(cdp, page);
    } else {
      addDocumentSamples(
        samples,
        await readFinalTimings(cdp, page),
        waitedFor,
        timedPage.oneRun,
      );
    }

    checkErrors(page);

    for (const name of timedPage.oneRun) {
      const count = samples.get(name)?.times.length ?? 0;

      if (count !== 1) {
        throw new Error(
          `${page.url}: the scenario says ${name} runs once per load, but it ran ${count} times`,
        );
      }
    }

    await closePage(cdp, page);

    return {repeatMs, samples};
  } catch (error) {
    throw await closeFailedPage(cdp, page, error);
  }
}

// Whether the side's Hologram records timings: whether its first timed page records its boot
// render within 5 s, which a loaded page does long before. Throws when the check itself fails.
async function recordsTimings(cdp, side, timedPage) {
  const url = new URL(timedPage.path, side.url).href;
  const page = await loadPage(cdp, url, RECORDER_SCRIPT);

  try {
    page.step = "its boot render";
    const records = await waitForBootRender(cdp, page, 5_000).then(
      () => true,
      (error) => {
        // A page that failed records none either.
        if (error.message.includes(NO_RENDER) && page.errors.length === 0) {
          return false;
        }

        throw error;
      },
    );

    // One can come after the boot render too.
    checkErrors(page);

    await closePage(cdp, page);
    return records;
  } catch (error) {
    throw await closeFailedPage(cdp, page, error);
  }
}

// The warm-up loads, then two passes of counted loads. In each, every page in turn loads the given
// times per side, the sides taking turns, which one goes first switching every load, on from one
// counted pass to the next, so with an odd number of loads each side still goes first as often as
// the other. Returns per
// page the measurements taken once per load and its counted loads, each with its side, pass and
// samples, or the reason no timings were taken.
async function measureTimings(cdp, spec) {
  if (spec.timed.length === 0) {
    return {pages: []};
  }

  for (const side of spec.sides) {
    if (!(await recordsTimings(cdp, side, spec.timed[0]))) {
      return {
        skipped: `side ${side.name}'s Hologram recorded no boot render on ${spec.timed[0].path} within 5 s, so it likely has no timing recorder`,
      };
    }
  }

  const pages = spec.timed.map((timedPage) => ({
    loads: [],
    oneRun: timedPage.oneRun,
    path: timedPage.path,
  }));

  const kinds = spec.timed.map(() => new Map());

  for (const pass of [0, 1, 2]) {
    const times = pass === 0 ? spec.warmup : spec.runs;

    for (const [index, timedPage] of spec.timed.entries()) {
      let repeatMs = 0;

      for (let load = 0; load < times; load++) {
        const loadsBefore = pass === 2 ? times : 0;
        const sides =
          (loadsBefore + load) % 2 === 0
            ? spec.sides
            : [...spec.sides].reverse();

        for (const side of sides) {
          const result = await timedLoad(cdp, side, timedPage);
          repeatMs += result.repeatMs;
          addKinds(kinds[index], result.samples, timedPage);

          if (pass > 0) {
            pages[index].loads.push({
              pass,
              samples: [...result.samples].map(([name, {times: taken}]) => [
                name,
                taken,
              ]),
              side: side.name,
            });
          }
        }
      }

      const repeats =
        repeatMs > 0
          ? `, ${Math.round(repeatMs / times / spec.sides.length)} ms of repeats per load`
          : "";

      console.log(
        `timings: ${pass === 0 ? "warm-up" : `pass ${pass}`}, ${timedPage.path}${repeats}`,
      );
    }
  }

  return {pages};
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function main() {
  const spec = JSON.parse(readFileSync(process.argv[2], "utf8"));
  const chrome = await launchChrome(
    spec.profile,
    spec.sides.map((side) => side.url),
  );

  try {
    const {product} = await chrome.cdp.send("Browser.getVersion");
    const sizes = await measureSizes(chrome.cdp, spec.sides, spec.pages);
    const timings = await measureTimings(chrome.cdp, spec);

    const result = {chrome: product, node: process.version, sizes, timings};

    writeFileSync(spec.output, JSON.stringify(result));
  } finally {
    await chrome.close();
  }
}

await main();
