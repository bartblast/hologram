"use strict";

import BrowserLocation from "./browser_location.mjs";
import Hologram from "./hologram.mjs";

// The card the runtime tells the person something in: a small one in the corner of the page, with a
// button that reloads the page and one that puts the card away. The framework never reloads on its
// own for what a card says - that would throw away whatever the person was in the middle of - so it
// asks, and the person chooses when.
//
// The runtime's own element rather than the app's, appended to the body: a patch leaves alone the
// nodes it did not render, so it stays put across renders. Built from elements, text and style
// properties alone - no markup string and no style element - so a page under a strict content
// security policy or Trusted Types shows it with nothing to allow. The card starts from
// `all: initial`, so nothing the page's body passes down - a text transform, a letter spacing -
// reaches it, and what is inside starts from `all: revert`: the browser's own styles, the buttons'
// focus ring included, with no app rule for buttons or spans in between.

// How long after the card is up its text is written. A screen reader announces what changes in a
// status region, and a region whose text arrives in the same task as the region itself is one it
// passes over.
const ANNOUNCE_DELAY_MS = 100;

export default class NoticeCard {
  // The element id of the reload notice's card (see ReloadNotice). Here because only the data layer
  // brings that notice in, while the page failure notice, which every app has, takes its place.
  static RELOAD_NOTICE_ID = "hologram-reload-notice";

  static hide(id) {
    document.getElementById(id)?.remove();
  }

  static isShown(id) {
    return document.getElementById(id) !== null;
  }

  // Puts up a card with the given element id and text. Calls onDismiss when the person puts it
  // away.
  static show(id, text, onDismiss) {
    const textElement = document.createElement("span");

    Object.assign(textElement.style, {
      all: "revert",
      color: "inherit",
      font: "inherit",
    });

    document.body.appendChild($.#buildCard(id, textElement, onDismiss));

    setTimeout(() => {
      textElement.textContent = text;
    }, ANNOUNCE_DELAY_MS);
  }

  static #buildButton(label, style) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = label;

    Object.assign(button.style, {
      all: "revert",
      border: "none",
      borderRadius: "6px",
      cursor: "pointer",
      flexShrink: "0",
      font: "inherit",
      ...style,
    });

    return button;
  }

  static #buildCard(id, textElement, onDismiss) {
    const card = document.createElement("div");
    card.id = id;
    card.setAttribute("role", "status");

    Object.assign(card.style, {
      all: "initial",
      alignItems: "center",
      background: "#1f2023",
      borderRadius: "8px",
      bottom: "16px",
      boxShadow: "0 4px 16px rgba(0, 0, 0, 0.25)",
      boxSizing: "border-box",
      color: "#f4f4f5",
      display: "flex",
      fontFamily:
        'system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif',
      fontSize: "14px",
      gap: "12px",
      lineHeight: "1.4",
      maxWidth: "min(420px, calc(100vw - 32px))",
      padding: "12px 12px 12px 16px",
      position: "fixed",
      right: "16px",
      textSizeAdjust: "100%",
      webkitTextSizeAdjust: "100%",
      zIndex: "2147483646",
    });

    const reload = $.#buildButton("Reload", {
      background: "#f4f4f5",
      color: "#1f2023",
      fontWeight: "600",
      padding: "6px 12px",
    });

    // Once what the person wrote is in the store, which a reload would otherwise cut short. Disabled
    // across the wait, which can be long enough to click again, and only across it: a reload the
    // page's own beforeunload prompt talked the person out of leaves the button to click again.
    reload.addEventListener("click", async () => {
      reload.disabled = true;

      try {
        await Hologram.dataLayer?.saved();
      } finally {
        reload.disabled = false;
      }

      BrowserLocation.reload();
    });

    const dismiss = $.#buildButton("×", {
      background: "transparent",
      color: "inherit",
      fontSize: "18px",
      lineHeight: "1",
      padding: "4px 6px",
    });

    dismiss.setAttribute("aria-label", "Dismiss");

    dismiss.addEventListener("click", () => {
      card.remove();

      onDismiss();
    });

    card.append(textElement, reload, dismiss);

    return card;
  }
}

const $ = NoticeCard;
