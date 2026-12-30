"use strict";

import NoticeCard from "./notice_card.mjs";

// The notice a tab shows once the server has stopped serving it: a card saying the page needs a
// reload (see NoticeCard).

const TEXT =
  "This page was updated and needs a reload to keep your data in sync.";

export default class ReloadNotice {
  // Put away by the person, for the rest of the page's life: a notice that came back would only be
  // asking again.
  static #dismissed = false;

  // Made public to make tests easier
  static reset() {
    $.#dismissed = false;

    NoticeCard.hide(NoticeCard.RELOAD_NOTICE_ID);
  }

  // Called after every render that finished, with whether the tab is stopped. Puts the notice up
  // when it should be up and is not - the first render after the stop, or a render after something
  // took it out of the document.
  static update(stopped) {
    if (
      !stopped ||
      $.#dismissed ||
      NoticeCard.isShown(NoticeCard.RELOAD_NOTICE_ID)
    ) {
      return;
    }

    NoticeCard.show(NoticeCard.RELOAD_NOTICE_ID, TEXT, () => {
      $.#dismissed = true;
    });
  }
}

const $ = ReloadNotice;
