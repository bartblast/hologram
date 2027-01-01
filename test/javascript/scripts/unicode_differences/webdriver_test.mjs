"use strict";

import {assert, sinon} from "../../support/helpers.mjs";

import {createSession} from "../../../../scripts/unicode_differences/webdriver.mjs";

const capabilities = {browserName: "safari"};
const driverUrl = "http://localhost:1234";

const session = {
  sessionId: "my_session",
  capabilities: {browserName: "Safari", browserVersion: "26.0"},
};

function errorAnswer(code, message) {
  return new Response(JSON.stringify({value: {error: code, message}}), {
    status: 500,
  });
}

function sessionAnswer() {
  return new Response(JSON.stringify({value: session}));
}

describe("createSession()", () => {
  let consoleErrorStub, fetchStub, signal;

  // Returns the error the call throws.
  async function createSessionError(opts, sessionSignal, retryDelayMs = 0) {
    try {
      await createSession(
        driverUrl,
        "safari",
        {capabilities, ...opts},
        sessionSignal,
        retryDelayMs,
      );
    } catch (error) {
      return error;
    }

    throw new Error("expected createSession() to throw");
  }

  beforeEach(() => {
    consoleErrorStub = sinon.stub(console, "error");
    fetchStub = sinon.stub(globalThis, "fetch");
    signal = new AbortController().signal;
  });

  afterEach(() => {
    consoleErrorStub.restore();
    fetchStub.restore();
  });

  it("returns the session of the first attempt", async () => {
    fetchStub.resolves(sessionAnswer());

    const result = await createSession(
      driverUrl,
      "safari",
      {capabilities, sessionAttempts: 5},
      signal,
      0,
    );

    assert.deepStrictEqual(result, session);

    sinon.assert.calledOnceWithExactly(fetchStub, `${driverUrl}/session`, {
      method: "POST",
      signal,
      headers: {"content-type": "application/json"},
      body: JSON.stringify({capabilities: {alwaysMatch: capabilities}}),
    });

    sinon.assert.notCalled(consoleErrorStub);
  });

  it("asks again when the session wasn't created", async () => {
    fetchStub
      .onCall(0)
      .resolves(errorAnswer("session not created", "my message"));

    fetchStub.onCall(1).resolves(sessionAnswer());

    const result = await createSession(
      driverUrl,
      "safari",
      {capabilities, sessionAttempts: 5},
      signal,
      0,
    );

    assert.deepStrictEqual(result, session);

    sinon.assert.calledTwice(fetchStub);
    assert.deepStrictEqual(fetchStub.secondCall.args, fetchStub.firstCall.args);

    sinon.assert.calledOnceWithExactly(
      consoleErrorStub,
      `safari didn't start, attempt 1 of 5: POST ${driverUrl}/session: session not created: my message`,
    );
  });

  it("throws the last answer's error when no attempt creates the session", async () => {
    for (let i = 0; i < 3; i++) {
      fetchStub
        .onCall(i)
        .resolves(errorAnswer("session not created", `message ${i + 1}`));
    }

    const error = await createSessionError({sessionAttempts: 3}, signal);

    assert.equal(
      error.message,
      `POST ${driverUrl}/session: session not created: message 3`,
    );

    sinon.assert.calledThrice(fetchStub);
    sinon.assert.calledTwice(consoleErrorStub);
  });

  it("makes one attempt by default", async () => {
    fetchStub.resolves(errorAnswer("session not created", "my message"));

    const error = await createSessionError({}, signal);

    assert.equal(error.code, "session not created");

    sinon.assert.calledOnce(fetchStub);
    sinon.assert.notCalled(consoleErrorStub);
  });

  it("doesn't ask again after another WebDriver error", async () => {
    fetchStub.resolves(errorAnswer("invalid argument", "my message"));

    const error = await createSessionError({sessionAttempts: 5}, signal);

    assert.equal(error.code, "invalid argument");

    sinon.assert.calledOnce(fetchStub);
    sinon.assert.notCalled(consoleErrorStub);
  });

  it("doesn't ask again when the request itself fails", async () => {
    const requestError = new TypeError("fetch failed");
    fetchStub.rejects(requestError);

    const error = await createSessionError({sessionAttempts: 5}, signal);

    assert.strictEqual(error, requestError);

    sinon.assert.calledOnce(fetchStub);
    sinon.assert.notCalled(consoleErrorStub);
  });

  it("throws the signal's reason when it aborts during the pause", async () => {
    const controller = new AbortController();
    const reason = new Error("my reason");

    fetchStub.resolves(errorAnswer("session not created", "my message"));

    // The failed attempt is logged right before the pause, so this runs once the pause has started.
    consoleErrorStub.callsFake(() =>
      setImmediate(() => controller.abort(reason)),
    );

    const error = await createSessionError(
      {sessionAttempts: 5},
      controller.signal,
      60_000,
    );

    assert.strictEqual(error, reason);

    sinon.assert.calledOnce(fetchStub);
  });
});
