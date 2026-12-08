"use strict";

import {assert, JSDOM, sinon} from "./support/helpers.mjs";

import DatabaseNotice from "../../assets/js/database_notice.mjs";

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
      DatabaseNotice.mount(doc, "token");

      assert.equal(notice().parentNode, doc.body);
      assert.equal(notice().style.position, "fixed");
      assert.equal(notice().style.zIndex, "2147483647");
      assert.equal(notice().style.background, "rgb(15, 16, 20)");
    });

    it("says the dev database doesn't match and how to bring it in step", () => {
      DatabaseNotice.mount(doc, "token");

      assert.equal(
        notice().querySelector("h1").textContent,
        "Your dev database doesn't match your data model.",
      );

      const instruction = notice().querySelector("p");

      assert.equal(
        instruction.textContent,
        "Run mix holo.gen.migration in your terminal, or right here:",
      );

      assert.equal(
        instruction.querySelector("span").style.color,
        "rgb(167, 139, 250)",
      );
    });

    it("has the run button", () => {
      DatabaseNotice.mount(doc, "token");

      assert.equal(label().textContent, "Run it here");
      assert.isFalse(button().disabled);
      assert.equal(button().style.background, "rgb(124, 58, 237)");
      assert.equal(button().style.minWidth, "168px");
      assert.equal(spinner().style.display, "none");
    });

    it("has the footer", () => {
      DatabaseNotice.mount(doc, "token");

      assert.include(
        notice().textContent,
        "Page paused until the dev database matches",
      );
    });

    it("makes the page under it inert and takes the focus from it", () => {
      doc.body.innerHTML = "<input id='field'><div id='content'></div>";
      doc.getElementById("field").focus();

      DatabaseNotice.mount(doc, "token");

      assert.isTrue(doc.getElementById("field").hasAttribute("inert"));
      assert.isTrue(doc.getElementById("content").hasAttribute("inert"));
      assert.isFalse(notice().hasAttribute("inert"));
      assert.equal(doc.activeElement, notice());
      assert.equal(notice().tabIndex, -1);
    });

    it("makes elements added to the body while it shows inert", async () => {
      DatabaseNotice.mount(doc, "token");

      const added = doc.createElement("button");
      doc.body.appendChild(added);
      doc.body.appendChild(doc.createTextNode("text"));
      await Promise.resolve();

      assert.isTrue(added.hasAttribute("inert"));
      assert.isFalse(notice().hasAttribute("inert"));
    });

    it("stays above elements added to the body while it shows, keeping the focus", async () => {
      DatabaseNotice.mount(doc, "token");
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
      DatabaseNotice.mount(doc, "token");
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

      DatabaseNotice.mount(doc, "token");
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

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

      notice().querySelector("h1").click();
      await clickAndSettle();

      sinon.assert.notCalled(pageListener);
      assert.equal(runCalls().length, 1);
    });

    it("keeps clicks and keys in a compilation error overlay above it from the page's listeners", () => {
      const pageListener = sinon.spy();

      doc.addEventListener("click", pageListener, true);
      doc.addEventListener("keydown", pageListener);

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

      const content = doc.getElementById("content");

      content.click();

      content.dispatchEvent(
        new doc.defaultView.KeyboardEvent("keydown", {bubbles: true}),
      );

      sinon.assert.calledTwice(pageListener);
    });

    it("shows no result before a run", () => {
      DatabaseNotice.mount(doc, "token");

      assert.equal(resultLine().textContent, "");
    });

    // The result line sits out of the flow, so nothing moves when it appears.
    it("places the result line out of the flow", () => {
      DatabaseNotice.mount(doc, "token");

      assert.equal(resultLine().style.position, "absolute");
    });

    // A window too narrow for the line wraps it, so its end, which can be a command, stays
    // readable.
    it("wraps the result line at the window's width", () => {
      DatabaseNotice.mount(doc, "token");

      assert.equal(resultLine().style.width, "max-content");
      assert.equal(resultLine().style.maxWidth, "calc(100vw - 32px)");
      assert.equal(resultLine().style.whiteSpace, "");
      assert.equal(resultLine().style.overflow, "");
    });

    // A mismatch the server tells again, as to a stream that reconnected, keeps the one notice.
    it("shows one notice when mounted again", () => {
      DatabaseNotice.mount(doc, "token");
      DatabaseNotice.mount(doc, "token");

      assert.equal(
        doc.querySelectorAll("#hologram-database-notice-overlay").length,
        1,
      );
    });
  });

  describe("hover", () => {
    it("lightens the button while the pointer is over it", () => {
      DatabaseNotice.mount(doc, "token");

      button().dispatchEvent(new doc.defaultView.Event("mouseenter"));

      assert.equal(button().style.background, "rgb(139, 92, 246)");

      button().dispatchEvent(new doc.defaultView.Event("mouseleave"));

      assert.equal(button().style.background, "rgb(124, 58, 237)");
    });
  });

  describe("run", () => {
    it("asks the dev server for a run with the CSRF token", async () => {
      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

      button().click();
      await clock.tickAsync(0);

      button().click();
      await clock.tickAsync(0);

      assert.equal(runCalls().length, 1);
    });

    it("says it's done, hides the button and reloads", async () => {
      stubServer({runReply: {result: "done"}});
      DatabaseNotice.mount(doc, "token");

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
      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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
      DatabaseNotice.mount(doc, "token");

      await clickAndSettle();

      assert.equal(resultLine().textContent, `It failed: ${reason}`);
    });

    it("points to the terminal for a longer failure reason", async () => {
      stubServer({runReply: {result: "failed", reason: "x".repeat(81)}});
      DatabaseNotice.mount(doc, "token");

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed. Run mix holo.gen.migration in your terminal for the full error.",
      );

      assert.equal(
        resultLine().querySelector("span").textContent,
        "mix holo.gen.migration",
      );

      assert.equal(label().textContent, "Run it again");
    });

    it("points to a reset, keeping the button, when the dev database ran a different draft or migrations", async () => {
      stubServer({runReply: {result: "out_of_step"}});
      DatabaseNotice.mount(doc, "token");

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
      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

      await clickAndSettle();

      assert.equal(
        resultLine().textContent,
        "It failed: the dev server didn't answer.",
      );
    });

    it("replaces an earlier result", async () => {
      stubServer({runReply: {result: "failed", reason: "first"}});
      DatabaseNotice.mount(doc, "token");

      await clickAndSettle();

      stubServer({runReply: {result: "failed", reason: "second"}});

      await clickAndSettle();

      assert.equal(resultLine().textContent, "It failed: second");
    });
  });

  describe("polling", () => {
    it("asks for the status every second", async () => {
      DatabaseNotice.mount(doc, "token");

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
      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

      await clock.tickAsync(1_000);

      stubServer({inStep: true});

      await clock.tickAsync(1_000);

      sinon.assert.calledOnce(reloadSpy);
    });

    it("goes on when a poll is refused", async () => {
      fetchStub.callsFake(async () =>
        jsonResponse({}, {ok: false, status: 404}),
      );

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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

      DatabaseNotice.mount(doc, "token");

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
      DatabaseNotice.mount(doc, "token");

      notice().remove();

      await clock.tickAsync(3_000);

      assert.equal(statusCalls().length, 0);
    });

    it("reloads once when the run is done and a poll finds the dev database in step", async () => {
      stubServer({inStep: true, runReply: {result: "done"}});
      DatabaseNotice.mount(doc, "token");

      await clickAndSettle();
      await clock.tickAsync(3_000);

      sinon.assert.calledOnce(reloadSpy);
    });
  });
});
