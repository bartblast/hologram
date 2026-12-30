"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import ERTS from "../../assets/js/erts.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("LiveReload", () => {
  afterEach(() => {
    globalThis.Hologram.config.liveReload = false;
    LiveReload.pageBundleDigests = new Map();
    LiveReload.requestedPageDigests = new Map();
    LiveReload.releasedPages = new Set();
    ERTS.workerPool = null;
    sinon.restore();
  });

  describe("heldPageDigest()", () => {
    it("no page", () => {
      assert.isNull(LiveReload.heldPageDigest(null));
    });

    it("a page this tab never loaded", () => {
      assert.isNull(LiveReload.heldPageDigest(Type.atom("Elixir.MyApp.Page1")));
    });

    it("a page this tab loaded", () => {
      const pageModule = Type.atom("Elixir.MyApp.Page1");
      LiveReload.recordPageBundle(pageModule, "digest-1");

      assert.equal(LiveReload.heldPageDigest(pageModule), "digest-1");
    });
  });

  describe("holdsOldPageBundle()", () => {
    const pageModule = Type.atom("Elixir.MyApp.Page1");

    beforeEach(() => {
      globalThis.Hologram.config.liveReload = true;
    });

    it("a page this tab never loaded", () => {
      assert.isFalse(LiveReload.holdsOldPageBundle(pageModule, "digest-1"));
    });

    it("a page loaded under the digest the server serves", () => {
      LiveReload.recordPageBundle(pageModule, "digest-1");

      assert.isFalse(LiveReload.holdsOldPageBundle(pageModule, "digest-1"));
    });

    it("a page loaded under another digest", () => {
      LiveReload.recordPageBundle(pageModule, "digest-1");

      assert.isTrue(LiveReload.holdsOldPageBundle(pageModule, "digest-2"));
    });

    it("a page rebuilt under the digest the tab loaded it under", () => {
      sinon.stub(Interpreter, "releaseScriptCopies");
      LiveReload.recordPageBundle(pageModule, "digest-1");

      LiveReload.releasePages(["Elixir.MyApp.Page1"]);

      assert.isTrue(LiveReload.holdsOldPageBundle(pageModule, "digest-1"));
    });

    it("a page whose bundle was asked for under another digest by a navigation superseded before its mount", () => {
      LiveReload.recordPageBundleRequest(pageModule, "digest-1");

      assert.isTrue(LiveReload.holdsOldPageBundle(pageModule, "digest-2"));
    });

    it("a page whose bundle was asked for under the digest the server serves", () => {
      LiveReload.recordPageBundleRequest(pageModule, "digest-1");

      assert.isFalse(LiveReload.holdsOldPageBundle(pageModule, "digest-1"));
    });

    it("a page loaded under another digest, where live reload does not run", () => {
      globalThis.Hologram.config.liveReload = false;
      LiveReload.recordPageBundle(pageModule, "digest-1");

      assert.isFalse(LiveReload.holdsOldPageBundle(pageModule, "digest-2"));
    });
  });

  it("recordPageBundle()", () => {
    LiveReload.recordPageBundle(Type.atom("Elixir.MyApp.Page1"), "digest-1");
    LiveReload.recordPageBundle(Type.atom("Elixir.MyApp.Page1"), "digest-2");

    assert.deepStrictEqual(
      LiveReload.pageBundleDigests,
      new Map([["Elixir.MyApp.Page1", "digest-2"]]),
    );
  });

  it("recordPageBundleRequest()", () => {
    LiveReload.recordPageBundleRequest(
      Type.atom("Elixir.MyApp.Page1"),
      "digest-1",
    );
    LiveReload.recordPageBundleRequest(
      Type.atom("Elixir.MyApp.Page1"),
      "digest-2",
    );

    assert.deepStrictEqual(
      LiveReload.requestedPageDigests,
      new Map([["Elixir.MyApp.Page1", new Set(["digest-1", "digest-2"])]]),
    );
  });

  describe("releasePages()", () => {
    it("lets go of the waiting copies of the rebuilt pages it holds", () => {
      const releaseStub = sinon.stub(Interpreter, "releaseScriptCopies");

      LiveReload.pageBundleDigests.set("Elixir.MyApp.Page2", "page2_digest");
      LiveReload.pageBundleDigests.set("Elixir.MyApp.Page4", "page4_digest");

      LiveReload.releasePages(["Elixir.MyApp.Page2", "Elixir.MyApp.Page3"]);

      sinon.assert.calledOnceWithExactly(releaseStub, "page2_digest");
      assert.deepStrictEqual(
        LiveReload.releasedPages,
        new Set(["Elixir.MyApp.Page2"]),
      );
    });

    it("lets go of the waiting copies of every script it asked for a rebuilt page, mounted or not", () => {
      const releaseStub = sinon.stub(Interpreter, "releaseScriptCopies");
      const page2 = Type.atom("Elixir.MyApp.Page2");

      LiveReload.recordPageBundleRequest(page2, "page2_digest_a");
      LiveReload.recordPageBundleRequest(page2, "page2_digest_b");
      LiveReload.recordPageBundle(page2, "page2_digest_b");

      LiveReload.releasePages(["Elixir.MyApp.Page2"]);

      assert.deepStrictEqual(
        releaseStub.args.map(([digest]) => digest).sort(),
        ["page2_digest_a", "page2_digest_b"],
      );
    });

    it("has the workers let go of the same scripts", () => {
      const releaseScripts = sinon.spy();
      ERTS.workerPool = {releaseScripts: releaseScripts};
      sinon.stub(Interpreter, "releaseScriptCopies");

      const page2 = Type.atom("Elixir.MyApp.Page2");
      LiveReload.recordPageBundleRequest(page2, "page2_digest_a");
      LiveReload.recordPageBundle(page2, "page2_digest_b");
      LiveReload.pageBundleDigests.set("Elixir.MyApp.Page4", "page4_digest");

      LiveReload.releasePages(["Elixir.MyApp.Page2", "Elixir.MyApp.Page3"]);

      sinon.assert.calledOnceWithExactly(
        releaseScripts,
        new Set(["page2_digest_a", "page2_digest_b"]),
      );
    });
  });

  describe("snapshotMatches()", () => {
    const snapshot = {
      chunksDigest: "chunks-1",
      dataModelBundleDigest: "model-1",
      pageDigest: "page-1",
      runtimeDigest: "runtime-1",
    };

    const digests = ["page-1", "runtime-1", "model-1", "chunks-1"];

    beforeEach(() => {
      globalThis.Hologram.config.liveReload = true;
    });

    it("the code it was taken with", () => {
      assert.isTrue(LiveReload.snapshotMatches(snapshot, ...digests));
    });

    it("the code it was taken with, where live reload does not run", () => {
      globalThis.Hologram.config.liveReload = false;

      assert.isTrue(LiveReload.snapshotMatches(snapshot, ...digests));
    });

    for (const [name, otherDigests] of [
      ["page bundle", ["page-2", "runtime-1", "model-1", "chunks-1"]],
      ["runtime", ["page-1", "runtime-2", "model-1", "chunks-1"]],
      ["data model", ["page-1", "runtime-1", "model-2", "chunks-1"]],
      ["chunks digest", ["page-1", "runtime-1", "model-1", "chunks-2"]],
    ]) {
      it(`another ${name}`, () => {
        assert.isFalse(LiveReload.snapshotMatches(snapshot, ...otherDigests));
      });

      it(`another ${name}, where live reload does not run`, () => {
        globalThis.Hologram.config.liveReload = false;

        assert.isFalse(LiveReload.snapshotMatches(snapshot, ...otherDigests));
      });
    }

    for (const stamp of [
      "pageDigest",
      "runtimeDigest",
      "dataModelBundleDigest",
      "chunksDigest",
    ]) {
      it(`a snapshot without the ${stamp} stamp`, () => {
        const {[stamp]: _removed, ...unstamped} = snapshot;

        assert.isFalse(LiveReload.snapshotMatches(unstamped, ...digests));
      });

      it(`a snapshot stamped with no ${stamp}`, () => {
        assert.isFalse(
          LiveReload.snapshotMatches({...snapshot, [stamp]: null}, ...digests),
        );
      });
    }

    it("a snapshot with no stamp, against code with no digests", () => {
      assert.isTrue(LiveReload.snapshotMatches({}, null, null, null, null));
    });
  });
});
