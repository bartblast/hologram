"use strict";

import NoticeCard from "./notice_card.mjs";

// The notice a page shows when it couldn't be made ready, like when its code can't be loaded: a card
// saying that parts of the page may not work (see NoticeCard). A render that finishes takes it down,
// since the page works then.

const ID = "hologram-page-failure-notice";

const TEXT = "This page didn't finish loading, so parts of it may not work.";

export default class PageFailureNotice {
  // Put away by the person, until the next page: each failed fetch of the page's code would
  // otherwise bring the notice back.
  static #dismissed = false;

  static hide() {
    NoticeCard.hide(ID);
  }

  // Forgets the page being left: takes its notice down, and lets the next page show one even when
  // the person put this one away.
  static reset() {
    $.#dismissed = false;

    $.hide();
  }

  // Puts the notice up, unless it is up already or the person put it away. It takes the place of the
  // reload notice, which stands in the same corner and has the same button. The next render that
  // finishes puts that one back (see ReloadNotice.update).
  static show() {
    if ($.#dismissed || NoticeCard.isShown(ID)) {
      return;
    }

    NoticeCard.hide(NoticeCard.RELOAD_NOTICE_ID);

    NoticeCard.show(ID, TEXT, () => {
      $.#dismissed = true;
    });
  }
}

const $ = PageFailureNotice;
