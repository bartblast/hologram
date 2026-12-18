/* eslint-disable hologram/no-term-field-access -- DevTools protocol messages and WebSocket events, not terms */

"use strict";

// The browser part of the pages benchmark, which the driver in benchmarks/pages runs as
// `node browser.mjs <spec path>`. It drives headless Chrome over the DevTools protocol and writes
// what it measured as JSON to the path the spec names.
//
// The spec: {sides: [{name, url}], pages: [path], output: path}. For each page it loads the page
// once per side, each load in a browser context of its own so the sides share no cookies or
// storage, lists the Hologram bundles the page loaded and fetches them to measure their raw, gzip
// and Brotli sizes.
//
// Only the side's own origin is reached: every other origin and the site's own analytics script
// are blocked, so third-party scripts neither count nor run. A load fails the run when the page
// throws or logs a console error, or its document answers with an error status, since a broken
// bundle would make every number meaningless.

import {spawn} from "node:child_process";
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import path from "node:path";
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
      for (const {method, reject} of this.#pending.values()) {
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

  send(method, params = {}, sessionId = undefined) {
    const id = this.#nextId++;

    return new Promise((resolve, reject) => {
      this.#pending.set(id, {method, resolve, reject});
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

    if (message.error) {
      call.reject(new Error(`${call.method}: ${message.error.message}`));
    } else {
      call.resolve(message.result);
    }
  }
}

// Starts headless Chrome on a free port with a throwaway profile, and returns it with its
// DevTools address once it prints it.
async function launchChrome() {
  const chromePath = process.env.CHROME_PATH || DEFAULT_CHROME_PATH;
  const userDataDir = mkdtempSync(path.join(tmpdir(), "hologram-pages-"));

  const args = [
    "--headless=new",
    "--remote-debugging-port=0",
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

    chrome.stderr.on("data", (data) => {
      stderr += data;
      const match = stderr.match(/DevTools listening on (ws:\/\/\S+)/);

      if (match) {
        clearTimeout(timer);
        chrome.removeAllListeners("exit");
        resolve(match[1]);
      }
    });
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
    await cdp.send("Browser.close").catch(() => {});
    cdp.close();

    if (chrome.exitCode === null) {
      await new Promise((resolve) => {
        const timer = setTimeout(() => chrome.kill("SIGKILL"), 5_000);

        chrome.on("exit", () => {
          clearTimeout(timer);
          resolve();
        });
      });
    }

    removeProfile(userDataDir);
  };

  return {cdp, close};
}

// Removes Chrome's throwaway profile. Chrome may still be writing to it while it dies, so a
// failed removal only leaves a folder in the system's temp folder, never hides the run's error.
function removeProfile(userDataDir) {
  try {
    rmSync(userDataDir, {force: true, maxRetries: 3, recursive: true});
  } catch {
    // Left for the system to clean up.
  }
}

// Loads the URL in a new browser context, waits until it has loaded and gone quiet, and returns
// the page with the requests it made. Throws when the load fails, the document answers with an
// error status, or the page throws or logs a console error.
async function loadPage(cdp, url) {
  const {host, origin} = new URL(url);
  const {browserContextId} = await cdp.send("Target.createBrowserContext", {
    disposeOnDetach: true,
  });

  const page = {
    browserContextId,
    errors: [],
    requests: new Map(),
    sessionId: null,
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

    const inFlight = new Set();
    let lastActivity = performance.now();
    let loaded = false;
    let documentStatus = null;

    const stop = cdp.on((message) => {
      if (message.sessionId !== sessionId) {
        return;
      }

      const params = message.params;

      switch (message.method) {
        case "Network.requestWillBeSent":
          page.requests.set(params.requestId, {
            type: params.type,
            url: params.request.url,
          });

          // The page's event stream stays open for as long as the page does, so waiting for
          // it to finish would never end.
          if (params.type !== "EventSource") {
            inFlight.add(params.requestId);
          }

          lastActivity = performance.now();
          break;

        case "Network.responseReceived":
          if (params.type === "Document" && documentStatus === null) {
            documentStatus = params.response.status;
          }
          break;

        case "Network.loadingFinished":
        case "Network.loadingFailed":
          inFlight.delete(params.requestId);
          lastActivity = performance.now();
          break;

        case "Page.loadEventFired":
          loaded = true;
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
    });

    try {
      await Promise.all([
        cdp.send("Network.enable", {}, sessionId),
        cdp.send("Page.enable", {}, sessionId),
        cdp.send("Runtime.enable", {}, sessionId),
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

      const {errorText} = await cdp.send("Page.navigate", {url}, sessionId);

      if (errorText) {
        throw new Error(`loading ${url} failed: ${errorText}`);
      }

      const deadline = performance.now() + LOAD_TIMEOUT_MS;

      while (
        !loaded ||
        inFlight.size > 0 ||
        performance.now() - lastActivity < QUIET_MS
      ) {
        if (performance.now() > deadline) {
          throw new Error(
            `${url} didn't load and go quiet within ${LOAD_TIMEOUT_MS} ms`,
          );
        }

        await sleep(50);
      }
    } finally {
      stop();
    }

    if (documentStatus === null || documentStatus >= 400) {
      throw new Error(`${url} answered with status ${documentStatus}`);
    }

    if (page.errors.length > 0) {
      throw new Error(`${url} failed:\n\n${page.errors.join("\n")}`);
    }

    return page;
  } catch (error) {
    // The load's own error is the one worth reporting.
    await closePage(cdp, page).catch(() => {});
    throw error;
  }
}

async function closePage(cdp, page) {
  await cdp.send("Target.disposeBrowserContext", {
    browserContextId: page.browserContextId,
  });
}

function describeValue(value) {
  return value.value ?? value.description ?? value.type;
}

// The Hologram bundles the page loaded from its own origin, in the order it asked for them.
function hologramBundleUrls(page, origin) {
  const urls = [...page.requests.values()]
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

async function measureFile(url) {
  const response = await fetch(url);

  if (!response.ok) {
    throw new Error(`fetching ${url} answered with ${response.status}`);
  }

  const body = Buffer.from(await response.arrayBuffer());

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
      } finally {
        // The measuring's own error is the one worth reporting.
        await closePage(cdp, page).catch(() => {});
      }
    }

    results.push({path: pagePath, sizes});
    console.log(`sizes: ${pagePath}`);
  }

  return results;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function main() {
  const spec = JSON.parse(readFileSync(process.argv[2], "utf8"));
  const chrome = await launchChrome();

  try {
    const {product} = await chrome.cdp.send("Browser.getVersion");
    const sizes = await measureSizes(chrome.cdp, spec.sides, spec.pages);

    const result = {chrome: product, node: process.version, sizes};

    writeFileSync(spec.output, JSON.stringify(result, null, 2));
  } finally {
    await chrome.close();
  }
}

await main();
