"use strict";

import {
  assert,
  hideFormProperties,
  JSDOM,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import DatabaseNotice from "../../assets/js/database_notice.mjs";

registerWebApis();

describe("DatabaseNotice", () => {
  let clock;
  let doc;
  let fetchStub;
  let originalWindow;
  let reloadSpy;

  const notice = () => doc.getElementById("hologram-database-notice-overlay");

  const button = () => notice().querySelector("button");

  const label = () => button().querySelector("span");

  const spinner = () => button().querySelector("svg");

  const resultLine = () => notice().querySelector("[role=status]");

  const jsonResponse = (body, {ok = true, status = 200} = {}) => ({
    ok,
    status,
    json: async () => body,
  });

  // Answers the status polls with the given in-step flag and the run with the given reply.
  const stubServer = ({inStep = false, runReply = {result: "done"}} = {}) => {
    fetchStub.callsFake(async (_path, opts = {}) =>
      opts.method === "POST"
        ? jsonResponse(runReply)
        : jsonResponse({in_step: inStep}),
    );
  };

  const runCalls = () =>
    fetchStub.getCalls().filter((call) => call.args[1]?.method === "POST");

  const statusCalls = () =>
    fetchStub.getCalls().filter((call) => call.args[1]?.method !== "POST");

  const clickAndSettle = async () => {
    button().click();
    await clock.tickAsync(0);
  };

  beforeEach(() => {
    clock = sinon.useFakeTimers();

    doc = new JSDOM("<!DOCTYPE html><html><body></body></html>").window
      .document;

    fetchStub = sinon.stub(globalThis, "fetch");

    reloadSpy = sinon.spy();
    originalWindow = globalThis.window;
    globalThis.window = {location: {reload: reloadSpy}};

    stubServer();
  });

  afterEach(() => {
    sinon.restore();
    globalThis.window = originalWindow;
  });

  describe("mount()", () => {
    it("covers the page with the notice", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(notice().parentNode, doc.body);
      assert.equal(notice().style.position, "fixed");
      assert.equal(notice().style.zIndex, "2147483647");
      assert.equal(notice().style.background, "rgb(15, 16, 20)");
    });

    it("says the dev database doesn't match and how to bring it in step", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(
        notice().querySelector("h1").textContent,
        "Your dev database doesn't match your data model.",
      );

      const instruction = notice().querySelector("p");

      assert.equal(
        instruction.textContent,
        "Run mix holo.db.migrate in your terminal, or right here:",
      );

      assert.equal(
        instruction.querySelector("span").style.color,
        "rgb(167, 139, 250)",
      );
    });

    it("has the run button", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(label().textContent, "Run it here");
      assert.isFalse(button().disabled);
      assert.equal(button().style.background, "rgb(124, 58, 237)");
      assert.equal(button().style.minWidth, "168px");
      assert.equal(spinner().style.display, "none");
    });

    it("has the footer", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.include(
        notice().textContent,
        "Page paused until the dev database matches",
      );
    });

    it("makes the page under it inert and takes the focus from it", () => {
      doc.body.innerHTML = "<input id='field'><div id='content'></div>";
      doc.getElementById("field").focus();

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.isTrue(doc.getElementById("field").hasAttribute("inert"));
      assert.isTrue(doc.getElementById("content").hasAttribute("inert"));
      assert.isFalse(notice().hasAttribute("inert"));
      assert.equal(doc.activeElement, notice());
      assert.equal(notice().tabIndex, -1);
    });

    it("makes a form whose fields hide its properties inert", () => {
      doc.body.innerHTML =
        "<form><input name='id'><input name='nodeType'><input name='setAttribute'></form>";

      const form = doc.body.firstChild;
      hideFormProperties(form);

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.isTrue(form.hasAttribute("inert"));
    });

    it("makes elements added to the body while it shows inert", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      const added = doc.createElement("button");
      doc.body.appendChild(added);
      doc.body.appendChild(doc.createTextNode("text"));
      await Promise.resolve();

      assert.isTrue(added.hasAttribute("inert"));
      assert.isFalse(notice().hasAttribute("inert"));
    });

    it("stays above elements added to the body while it shows, keeping the focus", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});
      button().focus();

      const overlay = doc.createElement("div");
      doc.body.appendChild(overlay);
      doc.body.appendChild(doc.createTextNode("text"));
      await Promise.resolve();

      assert.equal(doc.body.lastElementChild.id, notice().id);
      assert.isTrue(overlay.hasAttribute("inert"));
      assert.equal(doc.activeElement, button());
    });

    it("leaves a compilation error overlay added while it shows above it and not inert", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});
      button().focus();

      const overlay = doc.createElement("div");
      overlay.id = "hologram-live-reload-error-overlay";
      doc.body.appendChild(overlay);
      await Promise.resolve();

      const other = doc.createElement("div");
      doc.body.appendChild(other);
      await Promise.resolve();

      const children = [...doc.body.children];

      assert.deepStrictEqual(children.slice(-2), [notice(), overlay]);
      assert.isFalse(overlay.hasAttribute("inert"));
      assert.isTrue(other.hasAttribute("inert"));
      assert.equal(doc.activeElement, button());
    });

    it("places a compilation error overlay shown before it above it, not inert", async () => {
      doc.body.innerHTML =
        "<div id='content'></div><div id='hologram-live-reload-error-overlay'></div>";

      const overlay = doc.getElementById("hologram-live-reload-error-overlay");

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});
      await Promise.resolve();

      const children = [...doc.body.children];

      assert.deepStrictEqual(children.slice(-2), [notice(), overlay]);
      assert.isFalse(overlay.hasAttribute("inert"));
      assert.isTrue(doc.getElementById("content").hasAttribute("inert"));
      assert.equal(doc.activeElement, notice());
    });

    it("keeps keys typed in it from the page's listeners", () => {
      const pageListener = sinon.spy();

      doc.addEventListener("keydown", pageListener);
      doc.defaultView.addEventListener("keyup", pageListener);

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      for (const type of ["keydown", "keyup"]) {
        notice().dispatchEvent(
          new doc.defaultView.KeyboardEvent(type, {bubbles: true, key: "a"}),
        );
      }

      sinon.assert.notCalled(pageListener);
    });

    // The page's click_outside listeners listen in the document's capture phase.
    it("keeps clicks in it from the page's listeners", async () => {
      const pageListener = sinon.spy();

      doc.addEventListener("click", pageListener, true);
      doc.addEventListener("click", pageListener);

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      notice().querySelector("h1").click();
      await clickAndSettle();

      sinon.assert.notCalled(pageListener);
      assert.equal(runCalls().length, 1);
    });

    it("keeps clicks and keys in a compilation error overlay above it from the page's listeners", () => {
      const pageListener = sinon.spy();

      doc.addEventListener("click", pageListener, true);
      doc.addEventListener("keydown", pageListener);

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      const overlay = doc.createElement("div");
      overlay.id = "hologram-live-reload-error-overlay";
      doc.body.appendChild(overlay);

      overlay.click();

      overlay.dispatchEvent(
        new doc.defaultView.KeyboardEvent("keydown", {bubbles: true, key: "a"}),
      );

      sinon.assert.notCalled(pageListener);
      assert.equal(runCalls().length, 0);
    });

    it("lets keys and clicks outside it through", () => {
      doc.body.innerHTML = "<div id='content'></div>";

      const pageListener = sinon.spy();

      doc.addEventListener("click", pageListener, true);
      doc.addEventListener("keydown", pageListener);

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      const content = doc.getElementById("content");

      content.click();

      content.dispatchEvent(
        new doc.defaultView.KeyboardEvent("keydown", {bubbles: true}),
      );

      sinon.assert.calledTwice(pageListener);
    });

    it("shows no result before a run", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(resultLine().textContent, "");
    });

    // The result line sits out of the flow, so nothing moves when it appears.
    it("places the result line out of the flow", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(resultLine().style.position, "absolute");
    });

    // A window too narrow for the line wraps it, so its end, which can be a command, stays
    // readable.
    it("wraps the result line at the window's width", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(resultLine().style.width, "max-content");
      assert.equal(resultLine().style.maxWidth, "calc(100vw - 32px)");
      assert.equal(resultLine().style.whiteSpace, "");
      assert.equal(resultLine().style.overflow, "");
    });

    // A mismatch the server tells again, as to a stream that reconnected, keeps the one notice.
    it("shows one notice when mounted again", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      assert.equal(
        doc.querySelectorAll("#hologram-database-notice-overlay").length,
        1,
      );
    });
  });

  describe("hover", () => {
    it("lightens the button while the pointer is over it", () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      button().dispatchEvent(new doc.defaultView.Event("mouseenter"));

      assert.equal(button().style.background, "rgb(139, 92, 246)");

      button().dispatchEvent(new doc.defaultView.Event("mouseleave"));

      assert.equal(button().style.background, "rgb(124, 58, 237)");
    });
  });

  describe("run", () => {
    it("asks the dev server for a run with the CSRF token", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(runCalls().length, 1);

      const [path, opts] = runCalls()[0].args;

      assert.equal(path, "/hologram/dev/database");
      assert.deepEqual(opts.headers, {"X-Csrf-Token": "token"});
    });

    it("shows the spinner in the disabled button while the run is out", async () => {
      let answer;

      fetchStub.callsFake(
        (_path, opts = {}) =>
          new Promise((resolve) => {
            if (opts.method === "POST") answer = resolve;
          }),
      );

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      button().click();
      await clock.tickAsync(0);

      assert.isTrue(button().disabled);
      assert.equal(label().style.visibility, "hidden");
      assert.equal(spinner().style.display, "block");
      assert.equal(button().style.background, "rgb(139, 92, 246)");

      answer(jsonResponse({result: "question", path: "a.ex", line: 1}));
      await clock.tickAsync(0);

      assert.isFalse(button().disabled);
      assert.equal(label().style.visibility, "revert");
      assert.equal(spinner().style.display, "none");
      assert.equal(button().style.background, "rgb(124, 58, 237)");
    });

    it("ignores a click while a run is out", async () => {
      fetchStub.callsFake(() => new Promise(() => {}));

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      button().click();
      await clock.tickAsync(0);

      button().click();
      await clock.tickAsync(0);

      assert.equal(runCalls().length, 1);
    });

    it("says it's done, hides the button and reloads", async () => {
      stubServer({runReply: {result: "done"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "Done. The draft is updated and applied to the dev database.",
      );

      assert.equal(button().style.visibility, "hidden");
      assert.equal(label().style.visibility, "revert");
      sinon.assert.calledOnce(reloadSpy);
    });

    it("says the code changed while it ran, with the button to run again, without reloading", async () => {
      stubServer({runReply: {result: "changed"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "The code changed while it ran. Run it again.",
      );

      assert.notEqual(button().style.visibility, "hidden");
      assert.equal(label().textContent, "Run it again");
      sinon.assert.notCalled(reloadSpy);
    });

    it("points to the question, with the button to run again", async () => {
      stubServer({
        runReply: {
          result: "question",
          path: "app/migrations/draft.ex",
          line: 10,
        },
      });

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "The draft has a question at app/migrations/draft.ex:10",
      );

      assert.equal(
        resultLine().querySelector("span").textContent,
        "app/migrations/draft.ex:10",
      );

      assert.equal(label().textContent, "Run it again");
      assert.notEqual(button().style.visibility, "hidden");
      sinon.assert.notCalled(reloadSpy);
    });

    it("tells a short failure reason, with the button to run again", async () => {
      stubServer({
        runReply: {
          result: "failed",
          reason: "12 tasks would get the same code, and code is unique.",
        },
      });

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed: 12 tasks would get the same code, and code is unique.",
      );

      assert.equal(label().textContent, "Run it again");
      assert.notEqual(button().style.visibility, "hidden");
    });

    it("tells a failure reason of 80 characters", async () => {
      const reason = "x".repeat(80);

      stubServer({runReply: {result: "failed", reason}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(resultLine().textContent, `It failed: ${reason}`);
    });

    it("points to the terminal for a longer failure reason", async () => {
      stubServer({runReply: {result: "failed", reason: "x".repeat(81)}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed. Run mix holo.db.migrate in your terminal for the full error.",
      );

      assert.equal(
        resultLine().querySelector("span").textContent,
        "mix holo.db.migrate",
      );

      assert.equal(label().textContent, "Run it again");
    });

    it("points to a reset, keeping the button, when the dev database ran a different draft or migrations", async () => {
      stubServer({runReply: {result: "out_of_step"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "Your dev database ran a different draft or migrations. Run mix holo.db.reset",
      );

      assert.equal(
        resultLine().querySelector("span").textContent,
        "mix holo.db.reset",
      );

      assert.notEqual(button().style.visibility, "hidden");
      assert.equal(label().textContent, "Run it again");
      sinon.assert.notCalled(reloadSpy);
    });

    it("points to a reset, keeping the button, when the dev database was built from the data model", async () => {
      stubServer({runReply: {result: "rebuild_needed"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "Your dev database was built from the data model. Run mix holo.db.reset",
      );

      assert.notEqual(button().style.visibility, "hidden");
      assert.equal(label().textContent, "Run it again");
    });

    it("tells the dev server's status when it refuses the run", async () => {
      fetchStub.callsFake(async () =>
        jsonResponse({}, {ok: false, status: 403}),
      );

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed: the dev server answered 403.",
      );

      assert.equal(label().textContent, "Run it again");
    });

    it("says the dev server didn't answer when the request fails", async () => {
      fetchStub.callsFake(async () => {
        throw new TypeError("Failed to fetch");
      });

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed: the dev server didn't answer.",
      );
    });

    it("replaces an earlier result", async () => {
      stubServer({runReply: {result: "failed", reason: "first"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();

      stubServer({runReply: {result: "failed", reason: "second"}});

      await clickAndSettle();

      assert.equal(resultLine().textContent, "It failed: second");
    });

    it("sends the token the session holds when the run is sent", async () => {
      let token = "token-1";

      DatabaseNotice.mount(doc, {csrfToken: () => token});

      token = "token-2";

      await clickAndSettle();

      assert.deepEqual(runCalls()[0].args[1].headers, {
        "X-Csrf-Token": "token-2",
      });
    });

    it("sends the seal of the user the page acts for", async () => {
      DatabaseNotice.mount(doc, {
        csrfToken: () => "token",
        userSeal: () => "seal-1",
      });

      await clickAndSettle();

      assert.deepEqual(runCalls()[0].args[1].headers, {
        "X-Csrf-Token": "token",
        "X-Hologram-User-Seal": "seal-1",
      });
    });

    it("sends no seal when the page has none", async () => {
      DatabaseNotice.mount(doc, {
        csrfToken: () => "token",
        userSeal: () => null,
      });

      await clickAndSettle();

      assert.deepEqual(runCalls()[0].args[1].headers, {
        "X-Csrf-Token": "token",
      });
    });

    describe("refused by the CSRF check", () => {
      let refusal;
      let replies;
      let takeRefusal;
      let token;

      const mountOverPage = () =>
        DatabaseNotice.mount(doc, {
          csrfToken: () => token,
          userSeal: () => "seal-1",
          takeRefusal,
        });

      beforeEach(() => {
        token = "token-1";
        refusal = jsonResponse({}, {ok: false, status: 403});

        // The run requests' replies, in order, and then the last one again.
        replies = [refusal, jsonResponse({result: "done"})];

        fetchStub.callsFake(async (_path, opts = {}) =>
          opts.method === "POST"
            ? replies.length > 1
              ? replies.shift()
              : replies[0]
            : jsonResponse({in_step: false}),
        );

        takeRefusal = sinon.fake(async () => {
          token = "token-2";
          return "resend";
        });
      });

      it("takes the refusal in and sends the run once more with the token it recovered", async () => {
        mountOverPage();

        await clickAndSettle();

        sinon.assert.calledOnceWithExactly(
          takeRefusal,
          refusal,
          "token-1",
          true,
          "seal-1",
        );
        assert.equal(runCalls().length, 2);

        assert.deepEqual(runCalls()[1].args[1].headers, {
          "X-Csrf-Token": "token-2",
          "X-Hologram-User-Seal": "seal-1",
        });

        assert.equal(
          resultLine().textContent,
          "Done. The draft is updated and applied to the dev database.",
        );
        sinon.assert.calledOnce(reloadSpy);
      });

      it("sends the run once more only after the refusal is taken in", async () => {
        let recovered;

        takeRefusal = sinon.fake(
          () => new Promise((resolve) => (recovered = resolve)),
        );

        mountOverPage();

        await clickAndSettle();

        assert.equal(runCalls().length, 1);

        recovered("resend");
        await clock.tickAsync(0);

        assert.equal(runCalls().length, 2);
      });

      it("fails when the run sent once more is refused too, without recovering again", async () => {
        replies = [refusal];

        takeRefusal = sinon.fake(async (_response, _sentToken, mayRecover) => {
          token = "token-2";
          return mayRecover ? "resend" : "failed";
        });

        mountOverPage();

        await clickAndSettle();

        assert.equal(runCalls().length, 2);
        sinon.assert.calledTwice(takeRefusal);
        sinon.assert.calledWithExactly(
          takeRefusal.secondCall,
          refusal,
          "token-2",
          false,
          "seal-1",
        );

        assert.equal(
          resultLine().textContent,
          "It failed: the dev server answered 403.",
        );

        assert.equal(label().textContent, "Run it again");
      });

      it("fails when the refusal can't be recovered from", async () => {
        takeRefusal = sinon.fake.resolves("failed");

        mountOverPage();

        await clickAndSettle();

        assert.equal(runCalls().length, 1);

        assert.equal(
          resultLine().textContent,
          "It failed: the dev server answered 403.",
        );
      });

      it("waits for the page to reload under the spinner when the browser moved to another user", async () => {
        takeRefusal = sinon.fake.resolves("reloading");

        mountOverPage();

        await clickAndSettle();

        assert.equal(runCalls().length, 1);
        assert.equal(resultLine().textContent, "");
        assert.isTrue(button().disabled);
        assert.equal(spinner().style.display, "block");

        await clock.tickAsync(5_000);

        assert.equal(statusCalls().length, 0);
        sinon.assert.notCalled(reloadSpy);
      });

      it("takes no refusal of another status in", async () => {
        replies = [jsonResponse({}, {ok: false, status: 500})];

        mountOverPage();

        await clickAndSettle();

        sinon.assert.notCalled(takeRefusal);

        assert.equal(
          resultLine().textContent,
          "It failed: the dev server answered 500.",
        );
      });
    });
  });

  describe("documentSession()", () => {
    let slot;

    const refused = (headers = {}) =>
      new Response(null, {headers, status: 403});

    const mountDocument = () =>
      DatabaseNotice.mount(doc, DatabaseNotice.documentSession(slot));

    beforeEach(() => {
      slot = doc.createElement("div");
      slot.dataset.csrfToken = "token-1";
      slot.dataset.userSeal = "seal-1";
      doc.body.appendChild(slot);
    });

    it("gives the slot's token and seal", () => {
      const session = DatabaseNotice.documentSession(slot);

      assert.equal(session.csrfToken(), "token-1");
      assert.equal(session.userSeal(), "seal-1");
    });

    it("gives no seal when the slot carries none", () => {
      delete slot.dataset.userSeal;

      assert.isNull(DatabaseNotice.documentSession(slot).userSeal());
    });

    it("takes the session's token from a refusal and answers resend", async () => {
      const session = DatabaseNotice.documentSession(slot);

      const outcome = await session.takeRefusal(
        refused({"hologram-csrf-token": "token-2"}),
        "token-1",
        true,
      );

      assert.equal(outcome, "resend");
      assert.equal(session.csrfToken(), "token-2");
      sinon.assert.notCalled(reloadSpy);
    });

    it("reloads and answers reloading when the browser moved to another user", async () => {
      const session = DatabaseNotice.documentSession(slot);

      const outcome = await session.takeRefusal(
        refused({"hologram-user-changed": "true"}),
        "token-1",
        true,
      );

      assert.equal(outcome, "reloading");
      sinon.assert.calledOnce(reloadSpy);
      assert.equal(session.csrfToken(), "token-1");
    });

    it("answers failed for a refusal with no token", async () => {
      const session = DatabaseNotice.documentSession(slot);

      assert.equal(
        await session.takeRefusal(refused(), "token-1", true),
        "failed",
      );

      assert.equal(session.csrfToken(), "token-1");
    });

    it("answers failed without taking the token for the refusal of a run sent again", async () => {
      const session = DatabaseNotice.documentSession(slot);

      const outcome = await session.takeRefusal(
        refused({"hologram-csrf-token": "token-3"}),
        "token-2",
        false,
      );

      assert.equal(outcome, "failed");
      assert.equal(session.csrfToken(), "token-1");
    });

    it("sends a refused run once more with the session's token and the slot's seal", async () => {
      const replies = [
        refused({"hologram-csrf-token": "token-2"}),
        jsonResponse({result: "done"}),
      ];

      fetchStub.callsFake(async (_path, opts = {}) =>
        opts.method === "POST"
          ? replies.shift()
          : jsonResponse({in_step: false}),
      );

      mountDocument();

      await clickAndSettle();

      assert.equal(runCalls().length, 2);

      assert.deepEqual(runCalls()[0].args[1].headers, {
        "X-Csrf-Token": "token-1",
        "X-Hologram-User-Seal": "seal-1",
      });

      assert.deepEqual(runCalls()[1].args[1].headers, {
        "X-Csrf-Token": "token-2",
        "X-Hologram-User-Seal": "seal-1",
      });

      assert.equal(
        resultLine().textContent,
        "Done. The draft is updated and applied to the dev database.",
      );
    });

    it("fails when the run sent once more is refused too", async () => {
      fetchStub.callsFake(async (_path, opts = {}) =>
        opts.method === "POST"
          ? refused({"hologram-csrf-token": "token-2"})
          : jsonResponse({in_step: false}),
      );

      mountDocument();

      await clickAndSettle();

      assert.equal(runCalls().length, 2);

      assert.equal(
        resultLine().textContent,
        "It failed: the dev server answered 403.",
      );
    });

    it("reloads once, under the spinner, when a run finds the browser moved to another user", async () => {
      fetchStub.callsFake(async (_path, opts = {}) =>
        opts.method === "POST"
          ? refused({"hologram-user-changed": "true"})
          : jsonResponse({in_step: false}),
      );

      mountDocument();

      await clickAndSettle();

      assert.equal(runCalls().length, 1);
      sinon.assert.calledOnce(reloadSpy);
      assert.equal(spinner().style.display, "block");

      await clock.tickAsync(5_000);

      assert.equal(statusCalls().length, 0);
      sinon.assert.calledOnce(reloadSpy);
    });
  });

  describe("polling", () => {
    it("asks for the status every second", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clock.tickAsync(999);

      assert.equal(statusCalls().length, 0);

      await clock.tickAsync(1);

      assert.equal(statusCalls().length, 1);
      assert.equal(statusCalls()[0].args[0], "/hologram/dev/database");

      await clock.tickAsync(1_000);

      assert.equal(statusCalls().length, 2);
      sinon.assert.notCalled(reloadSpy);
    });

    // A run in the terminal brings the dev database in step too.
    it("reloads once the dev database is in step, and stops", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clock.tickAsync(1_000);

      stubServer({inStep: true});

      await clock.tickAsync(1_000);

      sinon.assert.calledOnce(reloadSpy);

      await clock.tickAsync(5_000);

      assert.equal(statusCalls().length, 2);
    });

    it("goes on when a poll gets no answer", async () => {
      fetchStub.callsFake(async () => {
        throw new TypeError("Failed to fetch");
      });

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clock.tickAsync(1_000);

      stubServer({inStep: true});

      await clock.tickAsync(1_000);

      sinon.assert.calledOnce(reloadSpy);
    });

    it("goes on when a poll is refused", async () => {
      fetchStub.callsFake(async () =>
        jsonResponse({}, {ok: false, status: 404}),
      );

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clock.tickAsync(1_000);

      sinon.assert.notCalled(reloadSpy);

      stubServer({inStep: true});

      await clock.tickAsync(1_000);

      sinon.assert.calledOnce(reloadSpy);
    });

    // The run tells its own result, which a reload would cut short.
    it("doesn't reload while a run is out", async () => {
      fetchStub.callsFake(async (_path, opts = {}) =>
        opts.method === "POST"
          ? new Promise(() => {})
          : jsonResponse({in_step: true}),
      );

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      button().click();

      await clock.tickAsync(3_000);

      sinon.assert.notCalled(reloadSpy);
      assert.equal(statusCalls().length, 0);
    });

    it("doesn't reload when a run starts while a poll is out", async () => {
      let answerStatus;
      let answerRun;

      fetchStub.callsFake(
        (_path, opts = {}) =>
          new Promise((resolve) => {
            if (opts.method === "POST") {
              answerRun = resolve;
            } else {
              answerStatus = resolve;
            }
          }),
      );

      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clock.tickAsync(1_000);

      button().click();
      await clock.tickAsync(0);

      answerStatus(jsonResponse({in_step: true}));
      await clock.tickAsync(0);

      sinon.assert.notCalled(reloadSpy);

      answerRun(
        jsonResponse({
          result: "failed",
          reason: "repairing the indexes failed",
        }),
      );

      await clock.tickAsync(0);

      sinon.assert.notCalled(reloadSpy);
      assert.include(resultLine().textContent, "repairing the indexes failed");
    });

    it("stops once the notice is out of the document", async () => {
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      notice().remove();

      await clock.tickAsync(3_000);

      assert.equal(statusCalls().length, 0);
    });

    it("reloads once when the run is done and a poll finds the dev database in step", async () => {
      stubServer({inStep: true, runReply: {result: "done"}});
      DatabaseNotice.mount(doc, {csrfToken: () => "token"});

      await clickAndSettle();
      await clock.tickAsync(3_000);

      sinon.assert.calledOnce(reloadSpy);
    });
  });
});
