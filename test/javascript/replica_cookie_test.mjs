"use strict";

import {
  assert,
  defineRuntimeGlobals,
  JSDOM,
  sinon,
} from "./support/helpers.mjs";

import ReplicaCookie from "../../assets/js/replica_cookie.mjs";

defineRuntimeGlobals();

describe("ReplicaCookie", () => {
  let originalDocument, originalWindow, write;

  const load = (url) => {
    const {window} = new JSDOM("", {url: url});

    globalThis.document = window.document;
    globalThis.window = window;

    write = sinon.spy(window.document, "cookie", ["set"]).set;
  };

  beforeEach(() => {
    originalDocument = globalThis.document;
    originalWindow = globalThis.window;

    load("http://localhost/posts/1");
  });

  afterEach(() => {
    globalThis.document = originalDocument;
    globalThis.window = originalWindow;
  });

  describe("set()", () => {
    it("names the replica for every path, past the browser being closed", () => {
      ReplicaCookie.set("replica-1");

      assert.equal(document.cookie, "hologram_replica=replica-1");

      sinon.assert.calledOnceWithExactly(
        write,
        "hologram_replica=replica-1; Path=/; SameSite=Lax; Max-Age=34560000",
      );
    });

    it("takes the place of the replica named before", () => {
      ReplicaCookie.set("replica-1");
      ReplicaCookie.set("replica-2");

      assert.equal(document.cookie, "hologram_replica=replica-2");
    });

    it("is secure on https", () => {
      load("https://localhost/posts/1");

      ReplicaCookie.set("replica-1");

      assert.equal(document.cookie, "hologram_replica=replica-1");

      sinon.assert.calledOnceWithExactly(
        write,
        "hologram_replica=replica-1; Path=/; SameSite=Lax; Max-Age=34560000; Secure",
      );
    });
  });

  describe("clear()", () => {
    it("takes the cookie away and leaves the others", () => {
      document.cookie = "theme=dark";
      ReplicaCookie.set("replica-1");

      ReplicaCookie.clear();

      assert.equal(document.cookie, "theme=dark");
    });

    it("takes a secure cookie away", () => {
      load("https://localhost/posts/1");
      ReplicaCookie.set("replica-1");

      ReplicaCookie.clear();

      assert.equal(document.cookie, "");
    });
  });
});
