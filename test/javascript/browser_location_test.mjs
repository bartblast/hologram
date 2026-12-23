"use strict";

import {
  defineRuntimeGlobals,
  ownUrl,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import BrowserLocation from "../../assets/js/browser_location.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("BrowserLocation", () => {
  describe("handOver()", () => {
    let assignStub, pushStateStub, reloadStub, replaceStateStub, replaceStub;

    beforeEach(() => {
      assignStub = sinon.stub(BrowserLocation, "assign");
      pushStateStub = sinon.stub(history, "pushState");
      reloadStub = sinon.stub(BrowserLocation, "reload");
      replaceStateStub = sinon.stub(history, "replaceState");
      replaceStub = sinon.stub(BrowserLocation, "replace");
    });

    afterEach(() => {
      replaceStub.restore();
      replaceStateStub.restore();
      reloadStub.restore();
      pushStateStub.restore();
      assignStub.restore();
    });

    it("reloads the entry with the URL put on it when the entry's page is at the address bar's URL", () => {
      const url = `${ownUrl()}#section`;

      BrowserLocation.handOver(url, true);

      sinon.assert.calledOnceWithExactly(
        replaceStateStub,
        history.state,
        null,
        url,
      );

      sinon.assert.calledOnce(reloadStub);
      sinon.assert.callOrder(replaceStateStub, reloadStub);

      sinon.assert.notCalled(assignStub);
      sinon.assert.notCalled(pushStateStub);
      sinon.assert.notCalled(replaceStub);
    });

    it("reloads a new entry when the URL is only a fragment apart from the address bar's", () => {
      const url = `${ownUrl()}#section`;

      BrowserLocation.handOver(url, false);

      sinon.assert.calledOnceWithExactly(pushStateStub, null, null, url);
      sinon.assert.calledOnce(reloadStub);
      sinon.assert.callOrder(pushStateStub, reloadStub);

      sinon.assert.notCalled(assignStub);
      sinon.assert.notCalled(replaceStateStub);
      sinon.assert.notCalled(replaceStub);
    });

    it("replaces the entry when its page is at another URL", () => {
      BrowserLocation.handOver("/other", true);

      sinon.assert.calledOnceWithExactly(replaceStub, "/other");

      sinon.assert.notCalled(assignStub);
      sinon.assert.notCalled(pushStateStub);
      sinon.assert.notCalled(reloadStub);
      sinon.assert.notCalled(replaceStateStub);
    });

    it("assigns the URL when it is another one and no entry waits for the page", () => {
      BrowserLocation.handOver("/other", false);

      sinon.assert.calledOnceWithExactly(assignStub, "/other");

      sinon.assert.notCalled(pushStateStub);
      sinon.assert.notCalled(reloadStub);
      sinon.assert.notCalled(replaceStateStub);
      sinon.assert.notCalled(replaceStub);
    });
  });
});
