"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import ErrorOverlay from "../../assets/js/error_overlay.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";

defineRuntimeGlobals();
registerWebApis();

const OVERLAY_ID = "hologram-server-error-overlay";

describe("ServerErrorOverlay", () => {
  const linesFor = (message) => [
    [{text: `** (RuntimeError) ${message}`, tone: "banner"}],
    [
      {text: "    (my_app 1.2.3) ", tone: "chrome"},
      {text: "lib/my_page.ex:11: ", tone: "meta"},
      {text: "MyPage.init/3", tone: "body"},
    ],
  ];

  const contentText = () =>
    document.getElementById(OVERLAY_ID).lastChild.textContent;

  afterEach(() => ServerErrorOverlay.hide());

  describe("hide()", () => {
    it("takes the overlay down", () => {
      ServerErrorOverlay.show(linesFor("my message"));
      ServerErrorOverlay.hide();

      assert.isNull(document.getElementById(OVERLAY_ID));
    });

    it("does nothing when the overlay isn't up", () => {
      ServerErrorOverlay.hide();

      assert.isNull(document.getElementById(OVERLAY_ID));
    });
  });

  describe("show()", () => {
    it("puts up a dismissable overlay under its own id", () => {
      const showStub = sinon.stub(ErrorOverlay, "show");
      const lines = linesFor("my message");

      try {
        ServerErrorOverlay.show(lines);

        sinon.assert.calledOnceWithExactly(showStub, {
          content: lines,
          dismissable: true,
          heading: "Server Error",
          id: OVERLAY_ID,
        });
      } finally {
        showStub.restore();
      }
    });

    it("replaces the exception shown before", () => {
      ServerErrorOverlay.show(linesFor("my message 1"));
      ServerErrorOverlay.show(linesFor("my message 2"));

      assert.equal(document.querySelectorAll(`#${OVERLAY_ID}`).length, 1);

      assert.equal(
        contentText(),
        "** (RuntimeError) my message 2    (my_app 1.2.3) lib/my_page.ex:11: MyPage.init/3",
      );
    });

    it("goes away when dismissed", () => {
      ServerErrorOverlay.show(linesFor("my message"));

      document.getElementById(OVERLAY_ID).querySelector("button").click();

      assert.isNull(document.getElementById(OVERLAY_ID));
    });
  });
});
