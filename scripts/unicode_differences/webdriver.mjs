"use strict";

// The WebDriver requests of compare_browser.mjs, in a module of their own so that tests can import
// them.

import {setTimeout as sleep} from "node:timers/promises";

const RETRY_DELAY_MS = 5_000;

// Asks the driver for a session and returns the value of its answer. When the driver answers that it
// couldn't create one, asks the same driver again, up to sessionAttempts times in total.
export async function createSession(
  driverUrl,
  browser,
  {capabilities, sessionAttempts = 1},
  signal,
  retryDelayMs = RETRY_DELAY_MS,
) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await webDriverRequest("POST", `${driverUrl}/session`, signal, {
        capabilities: {alwaysMatch: capabilities},
      });
    } catch (error) {
      if (error.code !== "session not created" || attempt >= sessionAttempts) {
        throw error;
      }

      console.error(
        `${browser} didn't start, attempt ${attempt} of ${sessionAttempts}: ${error.message}`,
      );
    }

    // When the driver answers at once, the browser from this attempt may still be coming up. An
    // aborted pause rejects with an error of its own, so the signal's reason is thrown instead.
    await sleep(retryDelayMs, undefined, {signal}).catch(() =>
      signal.throwIfAborted(),
    );
  }
}

// Returns the value of the driver's answer. The error it throws when the driver answers with one has
// the WebDriver error code as its code.
export async function webDriverRequest(method, url, signal, body) {
  const response = await fetch(url, {
    method,
    signal,
    headers: {"content-type": "application/json"},
    body: body && JSON.stringify(body),
  });

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const {value} = await response.json();

  if (!response.ok) {
    const error = new Error(
      `${method} ${url}: ${value.error}: ${value.message}`,
    );

    error.code = value.error;

    throw error;
  }

  return value;
}
