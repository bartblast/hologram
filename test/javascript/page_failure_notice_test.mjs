"use strict";

import {
  assert,
  defineRuntimeGlobals,
  JSDOM,
  sinon,
} from "./support/helpers.mjs";

import BrowserLocation from "../../assets/js/browser_location.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import ReloadNotice from "../../assets/js/reload_notice.mjs";

defineRuntimeGlobals();

describe("PageFailureNotice", () => {
  const text = "This page didn't finish loading, so parts of it may not work.";

  let clock, originalDocument;

  const notice = () => document.getElementById("hologram-page-failure-notice");

  const buttons = () => notice().querySelectorAll("button");

  const reloadNotice = () => document.getElementById("hologram-reload-notice");

  beforeEach(() => {
    clock = sinon.useFakeTimers();

    originalDocument = globalThis.document;

    const {window} = new JSDOM("<!DOCTYPE html><html><body></body></html>");
    globalThis.document = window.document;
  });

  afterEach(() => {
    PageFailureNotice.reset();
    ReloadNotice.reset();
    sinon.restore();
    globalThis.document = originalDocument;
  });

  describe("hide()", () => {
    it("takes the notice down", () => {
      PageFailureNotice.show();
      PageFailureNotice.hide();

      assert.isNull(notice());
    });

    it("does nothing when no notice is up", () => {
      PageFailureNotice.hide();

      assert.isNull(notice());
    });

    it("leaves a notice that was put away put away", () => {
      PageFailureNotice.show();
      buttons()[1].click();

      PageFailureNotice.hide();
      PageFailureNotice.show();

      assert.isNull(notice());
    });
  });

  describe("reset()", () => {
    it("takes the notice down", () => {
      PageFailureNotice.show();
      PageFailureNotice.reset();

      assert.isNull(notice());
    });

    it("lets the next page show a notice after one was put away", () => {
      PageFailureNotice.show();
      buttons()[1].click();

      PageFailureNotice.reset();
      PageFailureNotice.show();

      assert.isNotNull(notice());
    });
  });

  describe("show()", () => {
    it("puts the notice up as a status in the body", () => {
      PageFailureNotice.show();

      assert.equal(notice().parentNode, document.body);
      assert.equal(notice().getAttribute("role"), "status");
    });

    // A screen reader passes over a status whose text arrives with it.
    it("writes the text a moment after the notice is up", () => {
      PageFailureNotice.show();

      clock.tick(99);
      assert.notInclude(notice().textContent, text);

      clock.tick(1);
      assert.include(notice().textContent, text);
    });

    it("leaves a notice that is up already as it is", () => {
      PageFailureNotice.show();
      const shown = notice();

      PageFailureNotice.show();

      assert.equal(notice(), shown);

      assert.lengthOf(
        document.querySelectorAll("#hologram-page-failure-notice"),
        1,
      );
    });

    it("shows nothing once the person put the notice away", () => {
      PageFailureNotice.show();
      buttons()[1].click();

      assert.isNull(notice());

      PageFailureNotice.show();

      assert.isNull(notice());
    });

    it("takes the place of the reload notice, which the next update puts back", () => {
      ReloadNotice.update(true);
      assert.isNotNull(reloadNotice());

      PageFailureNotice.show();

      assert.isNull(reloadNotice());
      assert.isNotNull(notice());

      PageFailureNotice.hide();
      ReloadNotice.update(true);

      assert.isNotNull(reloadNotice());
    });

    it("leaves the reload notice up once the person put this one away", () => {
      PageFailureNotice.show();
      buttons()[1].click();
      ReloadNotice.update(true);

      PageFailureNotice.show();

      assert.isNotNull(reloadNotice());
    });

    it("has a button that reloads the page once what the person wrote is saved", async () => {
      const reloadStub = sinon.stub(BrowserLocation, "reload");
      let endSave;

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            endSave = resolve;
          }),
      };

      try {
        PageFailureNotice.show();
        buttons()[0].click();

        await clock.tickAsync(0);
        sinon.assert.notCalled(reloadStub);

        endSave();

        await clock.tickAsync(0);
        sinon.assert.calledOnce(reloadStub);
      } finally {
        Hologram.dataLayer = null;
      }
    });
  });
});
