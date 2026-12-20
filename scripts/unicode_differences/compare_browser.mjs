"use strict";

// Runs the comparer in a real browser and prints the differences as JSON, like compare.mjs does.
// The browser's name and version, the driver's logs and any error go to stderr.
//
// Usage, with the input compare.mjs takes:
//
//   node scripts/unicode_differences/compare_browser.mjs <chrome|firefox|safari> <input>
//
// The browser is driven over WebDriver, so its driver must be installed: chromedriver (in the
// folder CHROMEWEBDRIVER names, or on PATH), geckodriver (the same with GECKOWEBDRIVER) or
// safaridriver, which has to be enabled once with "safaridriver --enable". The script itself needs
// Node 22 or later.

import {spawn} from "node:child_process";
import {once} from "node:events";
import {readFile} from "node:fs/promises";
import {createServer} from "node:http";
import {join} from "node:path";
import {text} from "node:stream/consumers";
import {setTimeout as sleep} from "node:timers/promises";
import {fileURLToPath} from "node:url";

const BROWSERS = {
  chrome: {
    driver: "chromedriver",
    driverDir: process.env.CHROMEWEBDRIVER,
    driverArgs: (port) => [`--port=${port}`],
    capabilities: {
      browserName: "chrome",
      "goog:chromeOptions": {args: ["--headless=new"]},
    },
  },
  firefox: {
    driver: "geckodriver",
    driverDir: process.env.GECKOWEBDRIVER,
    driverArgs: (port) => ["--port", `${port}`],
    capabilities: {
      browserName: "firefox",
      "moz:firefoxOptions": {args: ["-headless"]},
    },
  },
  safari: {
    driver: "safaridriver",
    driverArgs: (port) => ["--port", `${port}`],
    capabilities: {browserName: "safari"},
  },
};

const ROOT_DIR = fileURLToPath(new URL("../..", import.meta.url));

// The only repo files the page can get.
const MODULE_URL_REGEX =
  /^\/(assets\/js\/erts\/unicode|scripts\/unicode_differences)\/\w+\.mjs$/;

const PAGE = `<!doctype html>
<meta charset="utf-8">
<title>Unicode differences</title>
<script type="module">
  // Once the page is loaded, so that the driver doesn't wait for the comparison.
  addEventListener("load", async () => {
    let result;

    try {
      const {compare} = await import("/scripts/unicode_differences/compare_core.mjs");
      const {default: input} = await import("/input.mjs");

      result = {differences: compare(input)};
    } catch (error) {
      result = {error: error + "\\n" + error.stack};
    }

    await fetch("/result", {method: "POST", body: JSON.stringify(result)});
  });
</script>
`;

const DRIVER_STOP_TIMEOUT_MS = 10_000;
const SESSION_DELETE_TIMEOUT_MS = 30_000;
const TIMEOUT_MS = 10 * 60 * 1_000;

// Opens the page in the browser and returns the result the page sends.
async function compareInBrowser(browser, inputPath, signal) {
  const result = Promise.withResolvers();
  const server = createServer(requestHandler(inputPath, result.resolve));

  try {
    const pagePort = await listen(server);

    return await withDriver(browser, signal, (driverUrl, driverSignal) =>
      withSession(driverUrl, browser, driverSignal, (sessionUrl) =>
        Promise.race([
          result.promise,
          rejectOnAbort(driverSignal),
          // The page may send the result before it counts as loaded, so this only matters when it
          // fails.
          webDriverRequest("POST", `${sessionUrl}/url`, driverSignal, {
            url: `http://127.0.0.1:${pagePort}/`,
          }).then(() => result.promise),
        ]),
      ),
    );
  } finally {
    server.close();
    server.closeAllConnections();
  }
}

async function freePort() {
  const server = createServer();
  const port = await listen(server);

  server.close();
  await once(server, "close");

  return port;
}

async function listen(server) {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");

  return server.address().port;
}

function rejectOnAbort(signal) {
  return new Promise((_resolve, reject) => {
    if (signal.aborted) {
      reject(signal.reason);
    }

    signal.addEventListener("abort", () => reject(signal.reason), {once: true});
  });
}

function requestHandler(inputPath, onResult) {
  return async (request, response) => {
    try {
      const {method, url} = request;

      if (method === "POST" && url === "/result") {
        onResult(JSON.parse(await text(request)));
        response.writeHead(204).end();
      } else if (url === "/") {
        response.writeHead(200, {"content-type": "text/html"}).end(PAGE);
      } else if (url === "/input.mjs" || MODULE_URL_REGEX.test(url)) {
        const path = url === "/input.mjs" ? inputPath : join(ROOT_DIR, url);
        const source = await readFile(path);

        response
          .writeHead(200, {"content-type": "text/javascript"})
          .end(source);
      } else {
        response.writeHead(404).end();
      }
    } catch (error) {
      console.error(error);
      response.writeHead(500).end();
    }
  };
}

// Returns false when nothing in the process group is running. The signal 0 only checks that.
function signalGroup(pid, signal) {
  try {
    return process.kill(-pid, signal);
  } catch {
    return false;
  }
}

// Stops the driver's whole process group, which should have any Chrome or Firefox that is still
// running. macOS may start Safari outside the group: then only deleting the session closes it.
async function stopDriver({pid}) {
  // Without a pid it never started.
  if (pid === undefined) {
    return;
  }

  const deadline = Date.now() + DRIVER_STOP_TIMEOUT_MS;
  let isRunning = signalGroup(pid, "SIGTERM");

  while (isRunning && Date.now() < deadline) {
    await sleep(100);
    isRunning = signalGroup(pid, 0);
  }

  if (isRunning) {
    signalGroup(pid, "SIGKILL");
  }
}

async function waitUntilReady(driverUrl, signal) {
  let problem;

  while (!signal.aborted) {
    try {
      const response = await fetch(`${driverUrl}/status`, {signal});

      if (response.ok) {
        return;
      }

      problem = `its status request answers ${response.status}`;
    } catch (error) {
      // The driver doesn't listen yet, or the signal is aborted.
      if (!signal.aborted) {
        problem = error.cause?.message || error.message;
      }
    }

    await sleep(100);
  }

  throw new Error(`the driver isn't ready: ${problem ?? "no answer yet"}`, {
    cause: signal.reason,
  });
}

// Returns the value of the driver's answer.
async function webDriverRequest(method, url, signal, body) {
  const response = await fetch(url, {
    method,
    signal,
    headers: {"content-type": "application/json"},
    body: body && JSON.stringify(body),
  });

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const {value} = await response.json();

  if (!response.ok) {
    throw new Error(`${method} ${url}: ${value.error}: ${value.message}`);
  }

  return value;
}

// Calls the function with the URL of a running driver, and with a signal that also aborts when the
// driver stops by itself.
async function withDriver(browser, signal, fun) {
  const {driver: name, driverDir, driverArgs} = BROWSERS[browser];
  const port = await freePort();
  const stopped = new AbortController();

  // The driver's stdout goes to stderr, because stdout is only for the result. It's detached, which
  // gives it a process group, so that Ctrl-C doesn't stop it before its session is deleted.
  const driver = spawn(
    driverDir ? join(driverDir, name) : name,
    driverArgs(port),
    {detached: true, stdio: ["ignore", 2, 2]},
  );

  driver.on("error", (error) => stopped.abort(error));

  driver.on("exit", (code, exitSignal) =>
    stopped.abort(new Error(`${name} exited with ${code ?? exitSignal}`)),
  );

  const driverSignal = AbortSignal.any([signal, stopped.signal]);

  try {
    // Not every driver listens on both 127.0.0.1 and ::1, and localhost tries both.
    const driverUrl = `http://localhost:${port}`;

    await waitUntilReady(driverUrl, driverSignal);

    return await fun(driverUrl, driverSignal);
  } finally {
    await stopDriver(driver);
  }
}

async function withSession(driverUrl, browser, signal, fun) {
  const {sessionId, capabilities} = await webDriverRequest(
    "POST",
    `${driverUrl}/session`,
    signal,
    {capabilities: {alwaysMatch: BROWSERS[browser].capabilities}},
  );

  console.error(`${capabilities.browserName} ${capabilities.browserVersion}`);

  const sessionUrl = `${driverUrl}/session/${sessionId}`;

  try {
    return await fun(sessionUrl);
  } finally {
    // The signal may be aborted already, and the session still has to go.
    await webDriverRequest(
      "DELETE",
      sessionUrl,
      AbortSignal.timeout(SESSION_DELETE_TIMEOUT_MS),
    ).catch((error) => console.error(error));
  }
}

const [browser, inputPath] = process.argv.slice(2);

if (!Object.hasOwn(BROWSERS, browser) || !inputPath) {
  throw new Error("usage: compare_browser.mjs <chrome|firefox|safari> <input>");
}

const controller = new AbortController();

const timer = setTimeout(
  () => controller.abort(new Error(`no result from ${browser} in 10 minutes`)),
  TIMEOUT_MS,
);

for (const name of ["SIGHUP", "SIGINT", "SIGTERM"]) {
  process.on(name, () => controller.abort(new Error(`stopped by ${name}`)));
}

try {
  const {differences, error} = await compareInBrowser(
    browser,
    inputPath,
    controller.signal,
  );

  if (error) {
    throw new Error(`the page failed: ${error}`);
  }

  console.log(JSON.stringify(differences));
} catch (error) {
  console.error(error);
  process.exitCode = 1;
} finally {
  clearTimeout(timer);
}
