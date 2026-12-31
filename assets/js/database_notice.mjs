/* eslint-disable hologram/no-term-field-access -- DOM events and elements, not terms */
"use strict";

// The dev database notice: a full-screen screen saying the dev database doesn't match the data
// model, with a button that runs mix holo.db.migrate on the dev server and one line telling
// how the run ended. It shows over an open page when a live reload finds the dev database behind
// (see Sse), and is the whole page of the notice document the dev server answers page requests
// with meanwhile (see Hologram.Migrator.DevNotice), which inlines this file.
//
// IMPORTANT!
// Plain JavaScript with no imports: the notice document inlines this file in its only script, under
// a policy that runs nothing else, and the page it covers may be one whose runtime can't go on.
//
// Built from elements, text and style properties alone - no markup string and no style element -
// so a page under a strict content security policy or Trusted Types shows it with nothing to allow.
// The notice starts from `all: initial` and what is inside from `all: revert`, so the page's
// styles don't reach it, short of a rule marked important.

const BUTTON_LABEL = "Run it here";

const BUTTON_LABEL_AGAIN = "Run it again";

const COMMAND = "mix holo.db.migrate";

const COLOR_ACCENT = "#a78bfa";

const COLOR_BUTTON = "#7c3aed";

const COLOR_BUTTON_ACTIVE = "#8b5cf6";

const COLOR_TEXT = "#c2bbd3";

// The overlay live reload shows a compilation error in (see DevTools.showErrorOverlay()), which
// stays above the notice, since the dev database can't be brought in step before the code compiles.
const COMPILATION_ERROR_OVERLAY_ID = "hologram-live-reload-error-overlay";

const DONE_TEXT = "Done. The draft is updated and applied to the dev database.";

const ID = "hologram-database-notice-overlay";

// The longest failure reason the result line shows. A longer one would wrap or run off the screen,
// so the line points to the terminal for the full error instead.
const MAX_REASON_LENGTH = 80;

const MONOSPACE_FONT =
  "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace";

const PATH = "/hologram/dev/database";

const POLL_INTERVAL_MS = 1_000;

const RESET_COMMAND = "mix holo.db.reset";

// The website's spinner (hologram_website's Button component).
const SPINNER_PATH =
  "m4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z";

const SVG_NS = "http://www.w3.org/2000/svg";

export default class DatabaseNotice {
  // Shows the notice in the given document, unless it is up already, and polls the dev server until
  // the dev database is in step, which a run in the terminal also brings.
  //
  // The session is what the run request goes with: csrfToken() gives the CSRF token, read when the
  // request is sent, since a page's runtime can take another one while the notice shows. Over a
  // page, userSeal() gives the seal of the user the page acts for, and takeRefusal(response,
  // sentToken, mayRecover, sentSeal) takes in a refusal the way the runtime takes in a refused command's (see
  // Client.takeRefusal): the run is sent once more when it answers "resend", and the notice waits
  // for the page to reload when it answers "reloading". The notice document has its own (see
  // documentSession).
  static mount(doc, session) {
    if (doc.getElementById(ID) !== null) return;

    // runCount counts the runs started, so a poll can tell one started while it waited.
    const state = {isReloading: false, isRunning: false, runCount: 0};

    const reload = () => {
      if (state.isReloading) return;

      state.isReloading = true;
      window.location.reload();
    };

    const notice = $.#element(doc, "div", {
      all: "initial",
      alignItems: "center",
      background: "#0f1014",
      boxSizing: "border-box",
      color: COLOR_TEXT,
      display: "flex",
      flexDirection: "column",
      fontFamily: MONOSPACE_FONT,
      gap: "28px",
      inset: "0",
      justifyContent: "center",
      // It takes the focus only so the page loses it, and shows no ring for that.
      outline: "none",
      overflow: "auto",
      // Room for the footer at the bottom, and as much at the top, so the column stays centred.
      padding: "110px 48px",
      position: "fixed",
      textAlign: "center",
      textSizeAdjust: "100%",
      webkitTextSizeAdjust: "100%",
      zIndex: "2147483647",
    });

    notice.id = ID;
    notice.tabIndex = -1;

    const heading = $.#element(doc, "h1", {
      color: "#ffffff",
      fontFamily: "inherit",
      fontSize: "36px",
      fontWeight: "500",
      lineHeight: "1.3",
      margin: "0",
    });

    heading.textContent = "Your dev database doesn't match your data model.";

    const instruction = $.#element(doc, "p", {
      color: COLOR_TEXT,
      fontFamily: "inherit",
      fontSize: "24px",
      lineHeight: "1.5",
      margin: "0",
    });

    instruction.append(
      "Run ",
      $.#accent(doc, COMMAND),
      " in your terminal, or right here:",
    );

    // Holds the button and the result line under it, which is placed out of the flow so nothing
    // moves when it appears.
    // A flex box, so no line box adds space under the button.
    const action = $.#element(doc, "div", {
      display: "flex",
      position: "relative",
    });

    const {button, label, paint, spinner} = $.#button(doc);

    const result = $.#element(doc, "div", {
      color: COLOR_TEXT,
      fontFamily: "inherit",
      fontSize: "18px",
      left: "50%",
      lineHeight: "28px",
      // As wide as its text, up to the window's width, which a window too narrow for the line
      // wraps it at, so its end, which can be the command to run, stays readable.
      maxWidth: "calc(100vw - 32px)",
      position: "absolute",
      top: "calc(100% + 24px)",
      transform: "translateX(-50%)",
      width: "max-content",
    });

    result.setAttribute("role", "status");

    action.append(button, result);

    // Pinned to the window, so it stays put while the notice scrolls on a short one, over the
    // notice's background, so what scrolls under it doesn't show through.
    const footer = $.#element(doc, "div", {
      background: "#0f1014",
      bottom: "48px",
      color: "#8b8599",
      fontFamily: "inherit",
      fontSize: "14px",
      left: "0",
      position: "fixed",
      right: "0",
    });

    footer.textContent = "Page paused until the dev database matches";

    notice.append(heading, instruction, action, footer);

    const setRunning = (isRunning) => {
      state.isRunning = isRunning;
      button.disabled = isRunning;
      // Back to the button's own visibility, which a result can set to hidden.
      label.style.visibility = isRunning ? "hidden" : "revert";
      spinner.style.display = isRunning ? "block" : "none";
      paint();
    };

    // A result after which a run can't help hides the button, which keeps its space.
    const show = (parts, buttonState) => {
      result.replaceChildren(...parts);

      if (buttonState === "hidden") {
        button.style.visibility = "hidden";
      } else {
        label.textContent = BUTTON_LABEL_AGAIN;
      }
    };

    const runOnClick = async () => {
      if (state.isRunning || state.isReloading) return;

      state.runCount += 1;
      setRunning(true);

      const reply = await $.#run(session);

      // The browser moved to another user, so the page reloads, under the spinner.
      if (reply === null) {
        state.isReloading = true;
        return;
      }

      setRunning(false);

      const {parts, buttonState} = $.resultLine(doc, reply);

      show(parts, buttonState);

      if (reply.result === "done") reload();
    };

    doc.body.appendChild(notice);

    // Clicks and keys in the notice, or in the compilation error overlay above it, go no further
    // than the window's capture phase, so they don't reach the page's listeners - its click_outside
    // ones listen in the document's capture phase, ahead of the notice. The window runs the
    // button's click itself, also the one a key pressed on the button makes. Stopping them leaves
    // their default actions, like Tab moving the focus.
    const stopAtNotice = (event) => {
      const target = event.target;

      if (
        !(target instanceof doc.defaultView.Node) ||
        !(
          notice.contains(target) ||
          doc.getElementById(COMPILATION_ERROR_OVERLAY_ID)?.contains(target)
        )
      )
        return;

      event.stopPropagation();

      if (event.type === "click" && button.contains(target)) {
        runOnClick();
      }
    };

    for (const type of ["click", "keydown", "keypress", "keyup"]) {
      doc.defaultView.addEventListener(type, stopAtNotice, true);
    }

    // The page under the notice takes no focus and no input, so typing goes nowhere and Tab
    // reaches only the button. The focus moves to the notice itself, not the button, so a key
    // pressed while typing in the page doesn't start a run. Elements the page adds to the body
    // while the notice shows, like ones a delayed action renders, are made inert too. The live
    // reload compilation error overlay isn't: the dev reads the error in it to fix the code.
    //
    // A form's fields can hide its nodeType and setAttribute, so both are taken from the prototypes.
    // Dom.wrap() would need an import.
    const {Element, Node} = doc.defaultView;

    const {get: getNodeType} = Object.getOwnPropertyDescriptor(
      Node.prototype,
      "nodeType",
    );

    const makeInert = (nodes) => {
      for (const node of nodes) {
        if (
          node !== notice &&
          getNodeType.call(node) === 1 &&
          node.id !== COMPILATION_ERROR_OVERLAY_ID
        ) {
          Element.prototype.setAttribute.call(node, "inert", "");
        }
      }
    };

    makeInert(doc.body.children);

    // An element added after the notice, like an error overlay a delayed action shows, has the
    // notice's z-index at most, so the notice moves back to the end of the body to stay above it.
    // The live reload compilation error overlay goes after the notice, so it shows above it.
    // Moving takes the focus away, so it goes back to where it was. A notice taken out stays out.
    const keepNoticeOnTop = () => {
      if (notice.parentNode !== doc.body) return;

      const overlay = doc.getElementById(COMPILATION_ERROR_OVERLAY_ID);

      const top =
        overlay?.parentNode === doc.body ? [notice, overlay] : [notice];

      const isInPlace = top.every(
        (element, index) =>
          element ===
          doc.body.children[doc.body.children.length - top.length + index],
      );

      if (isInPlace) return;

      const focused = top.some((element) => element.contains(doc.activeElement))
        ? doc.activeElement
        : null;

      for (const element of top) doc.body.appendChild(element);
      focused?.focus();
    };

    keepNoticeOnTop();

    new doc.defaultView.MutationObserver((records) => {
      for (const record of records) makeInert(record.addedNodes);
      keepNoticeOnTop();
    }).observe(doc.body, {childList: true});

    notice.focus();

    const poll = async () => {
      if (!notice.isConnected || state.isReloading) return;

      // A run tells its own result, so it isn't cut short by a reload - also one started while the
      // status request was out, since the server can find the dev database in step before the run
      // ends, as while it repairs the indexes.
      if (!state.isRunning) {
        const runCount = state.runCount;

        if ((await $.#isInStep()) && state.runCount === runCount) {
          reload();
          return;
        }
      }

      setTimeout(poll, POLL_INTERVAL_MS);
    };

    setTimeout(poll, POLL_INTERVAL_MS);
  }

  // Returns the session a run request from the notice document goes with (see mount), from what the
  // given slot carries: the CSRF token and the seal of the user the document was answered for.
  // Another tab loading at the same time can leave the browser on another session, which the run's
  // token doesn't check out against: for the same user, the refusal carries that session's token,
  // which the run is sent once more with; for another user, the document reloads. The document has
  // no stream to move onto the session, unlike a page under the notice.
  static documentSession(slot) {
    let csrfToken = slot.dataset.csrfToken;

    return {
      csrfToken: () => csrfToken,
      userSeal: () => slot.dataset.userSeal || null,
      takeRefusal: async (response, _sentToken, mayRecover) => {
        if (response.headers.get("hologram-user-changed") === "true") {
          window.location.reload();
          return "reloading";
        }

        const token = response.headers.get("hologram-csrf-token");

        if (token === null || !mayRecover) return "failed";

        csrfToken = token;

        return "resend";
      },
    };
  }

  // Returns the result line's parts for the given reply to a run request, and whether the button
  // stays, to run again, or is hidden.
  static resultLine(doc, reply) {
    switch (reply.result) {
      case "done":
        return {parts: [DONE_TEXT], buttonState: "hidden"};

      // The run was done, but the code changed while it ran, so the dev database isn't in step with
      // the newer code yet.
      case "changed":
        return {
          parts: ["The code changed while it ran. Run it again."],
          buttonState: "shown",
        };

      case "question":
        return {
          parts: [
            "The draft has a question at ",
            $.#accent(doc, `${reply.path}:${reply.line}`),
          ],
          buttonState: "shown",
        };

      case "out_of_step":
        return {
          parts: [
            "Your dev database ran a different draft or migrations. Run ",
            $.#accent(doc, RESET_COMMAND),
          ],
          // The status a reset in the terminal leaves is the dev server's to find, which a run does.
          buttonState: "shown",
        };

      case "rebuild_needed":
        return {
          parts: [
            "Your dev database was built from the data model. Run ",
            $.#accent(doc, RESET_COMMAND),
          ],
          // The status a reset in the terminal leaves is the dev server's to find, which a run does.
          buttonState: "shown",
        };

      default: {
        const reason = reply.reason ?? "";

        if (reason.length > MAX_REASON_LENGTH) {
          return {
            parts: [
              "It failed. Run ",
              $.#accent(doc, COMMAND),
              " in your terminal for the full error.",
            ],
            buttonState: "shown",
          };
        }

        return {parts: [`It failed: ${reason}`], buttonState: "shown"};
      }
    }
  }

  static #accent(doc, text) {
    const span = $.#element(doc, "span", {
      color: COLOR_ACCENT,
      fontFamily: "inherit",
    });

    span.textContent = text;

    return span;
  }

  // The website's primary Button component at size lg. The label and the spinner share the
  // button's space, so a label change or the spinner never resizes it.
  static #button(doc) {
    const button = $.#element(doc, "button", {
      alignItems: "center",
      border: "none",
      borderRadius: "6px",
      boxShadow:
        "rgba(255, 255, 255, 0.1) 0 0 0 1px inset, rgba(0, 0, 0, 0.1) 0 1px 3px 0, rgba(0, 0, 0, 0.1) 0 1px 2px -1px",
      boxSizing: "border-box",
      color: "#ffffff",
      cursor: "pointer",
      display: "inline-flex",
      fontFamily:
        'ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif',
      fontSize: "16px",
      fontWeight: "600",
      justifyContent: "center",
      lineHeight: "24px",
      minHeight: "44px",
      minWidth: "168px",
      padding: "10px 16px",
      position: "relative",
    });

    button.type = "button";

    const label = $.#element(doc, "span", {font: "inherit"});
    label.textContent = BUTTON_LABEL;

    const spinner = doc.createElementNS(SVG_NS, "svg");
    spinner.setAttribute("fill", "none");
    spinner.setAttribute("viewBox", "0 0 24 24");
    spinner.setAttribute("aria-hidden", "true");

    Object.assign(spinner.style, {
      all: "revert",
      color: "#ffffff",
      display: "none",
      height: "28px",
      left: "calc(50% - 14px)",
      position: "absolute",
      top: "calc(50% - 14px)",
      width: "28px",
    });

    const circle = doc.createElementNS(SVG_NS, "circle");
    circle.setAttribute("cx", "12");
    circle.setAttribute("cy", "12");
    circle.setAttribute("r", "10");
    circle.setAttribute("stroke", "currentColor");
    circle.setAttribute("stroke-width", "4");
    circle.setAttribute("opacity", "0.25");

    const path = doc.createElementNS(SVG_NS, "path");
    path.setAttribute("fill", "currentColor");
    path.setAttribute("d", SPINNER_PATH);
    path.setAttribute("opacity", "0.75");

    spinner.append(circle, path);

    // An animation rather than a keyframes rule, which would need a style element.
    spinner.animate?.(
      [{transform: "rotate(0deg)"}, {transform: "rotate(360deg)"}],
      {duration: 1_000, iterations: Infinity},
    );

    button.append(label, spinner);

    let isHovered = false;

    // Violet-500 on hover and while a run is out, violet-600 otherwise.
    const paint = () => {
      button.style.background =
        isHovered || button.disabled ? COLOR_BUTTON_ACTIVE : COLOR_BUTTON;
    };

    button.addEventListener("mouseenter", () => {
      isHovered = true;
      paint();
    });

    button.addEventListener("mouseleave", () => {
      isHovered = false;
      paint();
    });

    paint();

    return {button, label, paint, spinner};
  }

  static #element(doc, tag, style) {
    const element = doc.createElement(tag);

    Object.assign(element.style, {all: "revert", ...style});

    return element;
  }

  // Whether the dev server says the dev database is in step. An answer that doesn't come counts as
  // no, and the next poll asks again.
  static async #isInStep() {
    try {
      const response = await fetch(PATH, {
        cache: "no-store",
        credentials: "same-origin",
      });

      if (!response.ok) return false;

      const {in_step: isInStep} = await response.json();

      return isInStep === true;
    } catch {
      return false;
    }
  }

  // Asks the dev server for a generator run and returns its reply, a failure saying why there is
  // none, or null when the page reloads. A run the CSRF check refused because the browser moved
  // to another session of the same user is sent once more, once the page has moved onto it (see
  // mount).
  static async #run(session) {
    try {
      let response = null;

      for (const mayRecover of [true, false]) {
        const sentToken = session.csrfToken();
        const headers = {"X-Csrf-Token": sentToken};
        const userSeal = session.userSeal?.();

        if (userSeal) {
          headers["X-Hologram-User-Seal"] = userSeal;
        }

        response = await fetch(PATH, {
          method: "POST",
          cache: "no-store",
          credentials: "same-origin",
          headers,
        });

        if (response.status !== 403 || session.takeRefusal === undefined) {
          break;
        }

        const outcome = await session.takeRefusal(
          response,
          sentToken,
          mayRecover,
          userSeal,
        );

        if (outcome === "reloading") return null;

        if (outcome !== "resend") break;
      }

      if (!response.ok) {
        return {
          result: "failed",
          reason: `the dev server answered ${response.status}.`,
        };
      }

      return await response.json();
    } catch {
      return {result: "failed", reason: "the dev server didn't answer."};
    }
  }
}

const $ = DatabaseNotice;
