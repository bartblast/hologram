"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  setDataLayer,
  sinon,
} from "./support/helpers.mjs";

import {wireElement} from "./support/page_payloads.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import BootState from "../../assets/js/boot_state.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageTransition from "../../assets/js/page_transition.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Type from "../../assets/js/type.mjs";
import Vdom from "../../assets/js/vdom.mjs";

defineRuntimeGlobals();
registerWebApis();

const cid1 = Type.bitstring("my_component_1");

describe("PageRender", () => {
  describe("patch()", () => {
    const heldVirtualDocument = {sel: "html", data: {}, children: []};
    const newVirtualDocument = {sel: "html", data: {}, children: []};
    const patchedVirtualDocument = {sel: "html", data: {}, children: []};

    beforeEach(() => {
      PageRender.virtualDocument = heldVirtualDocument;
    });

    afterEach(() => {
      PageRender.isRendering = false;
      PageRender.virtualDocument = null;
      sinon.restore();
    });

    it("patches from the virtual document it holds and keeps the result", () => {
      const patchStub = sinon
        .stub(Vdom, "patchVirtualDocument")
        .returns(patchedVirtualDocument);

      PageRender.patch(newVirtualDocument);

      sinon.assert.calledOnce(patchStub);
      assert.strictEqual(patchStub.firstCall.args[0], heldVirtualDocument);
      assert.strictEqual(patchStub.firstCall.args[1], newVirtualDocument);
      assert.strictEqual(PageRender.virtualDocument, patchedVirtualDocument);
    });

    it("doesn't mark a render as running", () => {
      let isRenderingDuringPatch = null;

      sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
        isRenderingDuringPatch = PageRender.isRendering;
        return patchedVirtualDocument;
      });

      PageRender.patch(newVirtualDocument);

      assert.isFalse(isRenderingDuringPatch);
      assert.isFalse(PageRender.isRendering);
    });
  });

  describe("render()", () => {
    let clock = null;

    const deferredAction1 = Type.actionStruct({
      name: Type.atom("deferred_action_1"),
      params: Type.map(),
      target: cid1,
    });

    const deferredAction2 = Type.actionStruct({
      name: Type.atom("deferred_action_2"),
      params: Type.map(),
      target: cid1,
    });

    afterEach(() => {
      clock?.restore();
      clock = null;
      ActionQueue.entries = [];
      PageMount.isMounting = false;
      PageTransition.isPageShown = false;
      PageRender.isRendering = false;
      PageRender.virtualDocument = null;
      BootState.state = "pending";
      BootState.waiters = [];
      ElementRefRegistry.clear();
      Renderer.isPageArrival = false;
      Renderer.isServedStateRender = false;
      Renderer.listenerBindings = [];
      Renderer.resetFocusCandidates();
      Hologram.dataLayer = null;
      SyncStream.rowsChangedSinceRender = false;
      sinon.restore();
    });

    // The seam for a dispatch that arrives from inside the patch: a scheduled action whose timer
    // is fired by hand while the patch stub is on the stack, which is where a focusout flush
    // reaches the queue in a real page.
    const stubRender = (patchFake) => {
      clock = sinon.useFakeTimers();

      sinon.stub(Renderer, "renderPage").returns({
        sel: "html",
        data: {},
        children: [],
      });

      sinon.stub(EventListenerRegistry, "reconcile");
      sinon.stub(EventListeners, "recheckScrollEdges");
      sinon.stub(Vdom, "patchVirtualDocument").callsFake(patchFake);

      PageRender.virtualDocument = {sel: "html", data: {}, children: []};
    };

    it("marks the rows as the ones it computes the derived fields from", () => {
      stubRender(() => null);
      setDataLayer();
      SyncStream.rowsChangedSinceRender = true;

      PageRender.render();

      assert.isFalse(SyncStream.rowsChangedSinceRender);
    });

    // What a tab the server stopped shows the person is put up after the patch.
    it("tells the data layer it finished, after the patch", () => {
      const patching = sinon.stub();

      stubRender(patching);
      setDataLayer();

      const rendered = sinon.stub(Hologram.dataLayer, "rendered");

      PageRender.render();

      sinon.assert.calledOnce(rendered);
      sinon.assert.callOrder(patching, rendered);
    });

    it("tells the data layer nothing when the render raised", () => {
      stubRender(() => {
        throw new Error("template raised");
      });

      setDataLayer();

      const rendered = sinon.stub(Hologram.dataLayer, "rendered");

      assert.throws(() => PageRender.render(), "template raised");

      sinon.assert.notCalled(rendered);
    });

    describe("the page failure notice", () => {
      const isNoticeShown = () =>
        document.getElementById("hologram-page-failure-notice") !== null;

      afterEach(() => PageFailureNotice.reset());

      // The data layer can put its own notice up in the same corner.
      it("is taken down once a render finishes, before the data layer is told", () => {
        stubRender(() => null);
        setDataLayer();
        PageFailureNotice.show();

        const rendered = sinon
          .stub(Hologram.dataLayer, "rendered")
          .callsFake(() => assert.isFalse(isNoticeShown()));

        PageRender.render();

        sinon.assert.calledOnce(rendered);
        assert.isFalse(isNoticeShown());
      });

      it("is taken down by a later render too", () => {
        stubRender(() => null);
        BootState.state = "rendered";
        PageFailureNotice.show();

        PageRender.render();

        assert.isFalse(isNoticeShown());
      });

      it("stays up when the render raises", () => {
        stubRender(() => {
          throw new Error("template raised");
        });

        PageFailureNotice.show();

        assert.throws(() => PageRender.render(), "template raised");

        assert.isTrue(isNoticeShown());
      });

      // The card is a div of the body too.
      it("isn't taken for an element of the page that the served body lacks", () => {
        clock = sinon.useFakeTimers();

        const tree = [
          wireElement(
            "html",
            [],
            [
              wireElement("head"),
              wireElement("body", [], [wireElement("div", ["id", "my_div"])]),
            ],
          ),
        ];

        sinon
          .stub(Renderer, "renderPage")
          .callsFake(() => Renderer.renderTree(Renderer.decodeTree(tree)));

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        document.body.replaceChildren();
        PageFailureNotice.show();

        const card = document.getElementById("hologram-page-failure-notice");

        try {
          PageRender.render();

          const element = document.getElementById("my_div");

          assert.isNotNull(element);
          assert.isFalse(element === card);
          assert.isFalse(isNoticeShown());
        } finally {
          document.body.replaceChildren();
        }
      });
    });

    describe("the mark of a page that raised in its mount or first render", () => {
      beforeEach(() => {
        PageMount.hasFailed = true;
      });

      afterEach(() => {
        PageMount.hasFailed = false;
      });

      it("is cleared once a render finishes, before the waiting actions run", () => {
        stubRender(() => null);

        const run = sinon
          .stub(ActionRunner, "run")
          .callsFake(() => assert.isFalse(PageMount.hasFailed));

        PageRender.render();

        sinon.assert.calledOnce(run);
      });

      it("stays when the render raises", () => {
        stubRender(() => {
          throw new Error("template raised");
        });

        assert.throws(() => PageRender.render(), "template raised");

        assert.isTrue(PageMount.hasFailed);
      });
    });

    // A popstate before the first render waits for the start to settle (see
    // BackForward.handlePopstateEvent()).
    describe("the start's state", () => {
      const stubRenderAndPatch = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(LiveReload, "removePhoenixReloader");
        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});

        return sinon.stub(Vdom, "patchVirtualDocument");
      };

      it("is rendered once the first render's patch is done, which calls the callbacks waiting for it with it and drops them", () => {
        const patchStub = stubRenderAndPatch();
        const waiter1 = sinon.spy();
        const waiter2 = sinon.spy();

        BootState.waiters = [waiter1, waiter2];

        PageRender.render();

        assert.equal(BootState.state, "rendered");
        sinon.assert.calledOnceWithExactly(waiter1, "rendered");
        sinon.assert.calledOnceWithExactly(waiter2, "rendered");
        sinon.assert.callOrder(patchStub, waiter1, waiter2);
        assert.deepStrictEqual(BootState.waiters, []);
      });

      it("is failed when the first render raises, which calls the callbacks waiting for it with it and drops them", () => {
        stubRenderAndPatch().throws(new Error("my patch error"));
        const waiter = sinon.spy();

        BootState.waiters = [waiter];

        assert.throws(() => PageRender.render(), "my patch error");

        assert.equal(BootState.state, "failed");
        sinon.assert.calledOnceWithExactly(waiter, "failed");
        assert.deepStrictEqual(BootState.waiters, []);
      });

      it("stays rendered when a later render raises", () => {
        stubRenderAndPatch().throws(new Error("my patch error"));

        BootState.state = "rendered";
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        assert.throws(() => PageRender.render(), "my patch error");

        assert.equal(BootState.state, "rendered");
      });

      it("moves from failed to rendered when a later render finishes", () => {
        stubRenderAndPatch();

        BootState.state = "failed";
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        PageRender.render();

        assert.equal(BootState.state, "rendered");
      });
    });

    describe("Phoenix's live reload iframe", () => {
      const stubFirstRender = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(Vdom, "patchVirtualDocument");

        return {
          mirrorStub: sinon
            .stub(Vdom, "mirror")
            .returns({sel: "html", data: {}, children: []}),
          removeStub: sinon.stub(LiveReload, "removePhoenixReloader"),
        };
      };

      it("is removed before the first render mirrors the page", () => {
        const {mirrorStub, removeStub} = stubFirstRender();

        PageRender.render();

        sinon.assert.calledOnce(removeStub);
        sinon.assert.callOrder(removeStub, mirrorStub);
      });

      it("is not looked for again by a later render", () => {
        const {removeStub} = stubFirstRender();
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        PageRender.render();

        sinon.assert.notCalled(removeStub);
      });
    });

    describe("the runtime's first-load nodes", () => {
      const fieldNames = [
        "assetManifest",
        "initialChunkDigests",
        "initialPageDigest",
      ];

      let originalFields;

      const appendBlock = (instanceId, nonce) => {
        const block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";
        block.nonce = nonce;

        block.textContent = JSON.stringify({
          assetManifest: {"hologram/runtime.js": "/hologram/runtime-AAAA.js"},
          chunks: ["CCCCCCCC"],
          instanceId: instanceId,
          instanceToken: `${instanceId}-token`,
          pageDigest: "my_page_digest",
        });

        document.body.appendChild(block);

        return block;
      };

      const appendScript = (parent, src) => {
        const script = document.createElement("script");
        script.setAttribute("src", src);
        parent.appendChild(script);

        return script;
      };

      const nameInitialScripts = () => {
        globalThis.Hologram.assetManifest = {
          "hologram/runtime.js": "/hologram/runtime-AAAA.js",
        };

        globalThis.Hologram.initialChunkDigests = ["CCCCCCCC", "DDDDDDDD"];
        globalThis.Hologram.initialPageDigest = "my_page_digest";
      };

      const stubFirstRender = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(Vdom, "patchVirtualDocument");

        return sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
      };

      beforeEach(() => {
        originalFields = Object.fromEntries(
          fieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );
      });

      afterEach(() => {
        document
          .querySelectorAll("#hologram-boot-data, script[src]")
          .forEach((element) => element.remove());

        // With no block left, a read holds no boot data, so none leaks into a later test.
        BootData.read();

        for (const name of fieldNames) {
          globalThis.Hologram[name] = originalFields[name];
        }

        App.cspNonce = null;
        PageMount.isServedStateMounted = false;
      });

      it("removes the runtime, chunk and page bundle scripts by their exact paths, in head and body, before the mirror", () => {
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(document.body, "/hologram/chunk-DDDDDDDD.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        const mirrorStub = stubFirstRender();

        mirrorStub.callsFake(() => {
          assert.isTrue(scripts.every((script) => !script.isConnected));
          return {sel: "html", data: {}, children: []};
        });

        PageRender.render();

        sinon.assert.calledOnce(mirrorStub);
      });

      it("leaves other scripts alone", () => {
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/assets/app.js"),
          appendScript(document.head, "/hologram/runtime-BBBB.js"),
          appendScript(document.head, "/hologram/chunk-EEEEEEEE.js"),
          appendScript(document.body, "/hologram/page-MyPage-other_digest.js"),
          appendScript(document.body, "/cdn/page-MyPage-my_page_digest.js"),
          appendScript(
            document.body,
            "https://example.com/hologram/runtime-AAAA.js",
          ),
        ];

        stubFirstRender();

        PageRender.render();

        assert.isTrue(scripts.every((script) => script.isConnected));
      });

      it("removes the boot data block that was read and leaves a block without the document's nonce", () => {
        App.cspNonce = "my_nonce";
        const forgedBlock = appendBlock("forged_instance_id", "other_nonce");
        const block = appendBlock("my_instance_id", "my_nonce");

        BootData.read();
        // The block carries no mount data, so the page mounted with the state it was served with.
        PageMount.isServedStateMounted = true;
        stubFirstRender();

        PageRender.render();

        assert.isFalse(block.isConnected);
        assert.isTrue(forgedBlock.isConnected);
      });

      it("removes nothing when the document names none", () => {
        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        stubFirstRender();

        PageRender.render();

        assert.isTrue(scripts.every((script) => script.isConnected));
      });

      it("are not looked for again by a later render", () => {
        App.cspNonce = "my_nonce";
        const block = appendBlock("my_instance_id", "my_nonce");

        BootData.read();
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        stubFirstRender();
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        PageRender.render();

        assert.isTrue(block.isConnected);
        assert.isTrue(scripts.every((script) => script.isConnected));
      });
    });

    describe("the state the document was served with", () => {
      const fieldNames = [
        "assetManifest",
        "csrfToken",
        "identityTag",
        "initialChunkDigests",
        "initialPageDigest",
        "instanceId",
        "instanceToken",
      ];

      const serialized = (term) =>
        JSON.parse(Serializer.serialize(term, "server"));

      const servedPageModule = Type.atom("Elixir.MyServedPage");
      const servedPageParams = Type.map([[Type.atom("id"), Type.integer(1)]]);

      const servedRegistry = Type.map([
        [
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), servedPageModule],
            [
              Type.atom("struct"),
              Type.componentStruct({
                state: Type.map([[Type.atom("theme"), Type.atom("light")]]),
              }),
            ],
          ]),
        ],
      ]);

      const mountedRegistry = Type.map([
        [
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), servedPageModule],
            [
              Type.atom("struct"),
              Type.componentStruct({
                state: Type.map([[Type.atom("theme"), Type.atom("dark")]]),
              }),
            ],
          ]),
        ],
      ]);

      const servedVirtualDocument = {
        sel: "html",
        data: {attrs: {class: "light"}},
        children: [],
      };

      const mountedVirtualDocument = {
        sel: "html",
        data: {attrs: {class: "dark"}},
        children: [],
      };

      const mirroredVirtualDocument = {sel: "html", data: {}, children: []};

      let block, originalFields, registriesRendered;

      const isServedPageModule = (pageModule) =>
        pageModule?.value === servedPageModule.value;

      const stubFirstRender = () => {
        const renderPageStub = sinon
          .stub(Renderer, "renderPage")
          .callsFake((pageModule) => {
            registriesRendered.push(ComponentRegistry.entries);

            return isServedPageModule(pageModule)
              ? servedVirtualDocument
              : mountedVirtualDocument;
          });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        return {
          mirrorStub: sinon
            .stub(Vdom, "mirror")
            .returns(mirroredVirtualDocument),
          patchStub: sinon.stub(Vdom, "patchVirtualDocument"),
          renderPageStub,
        };
      };

      beforeEach(() => {
        originalFields = Object.fromEntries(
          fieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );

        block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";

        block.textContent = JSON.stringify({
          assetManifest: {},
          chunks: [],
          componentRegistry: serialized(servedRegistry),
          csrfToken: "my_csrf_token",
          identityTag: "my_identity_tag",
          instanceId: "my_instance_id",
          instanceToken: "my_instance_id-token",
          pageDigest: "my_page_digest",
          pageModule: serialized(servedPageModule),
          pageParams: serialized(servedPageParams),
          selfEchoes: serialized(Type.list()),
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        });

        document.body.appendChild(block);

        BootData.read();

        ComponentRegistry.entries = mountedRegistry;
        PageMount.isServedStateMounted = false;
        registriesRendered = [];
      });

      afterEach(() => {
        block.remove();

        // With no block left, a read holds no boot data, so none leaks into a later test.
        BootData.read();

        for (const name of fieldNames) {
          globalThis.Hologram[name] = originalFields[name];
        }

        ComponentRegistry.clear();
        PageMount.isServedStateMounted = false;
      });

      it("is rendered for the mirror when the page mounted with other state, and the patch goes from there to the mounted state's render", () => {
        const {mirrorStub, patchStub, renderPageStub} = stubFirstRender();

        PageRender.render();

        sinon.assert.calledTwice(renderPageStub);

        const [pageModule, pageParams] = renderPageStub.firstCall.args;
        assert.isTrue(isServedPageModule(pageModule));
        assert.deepStrictEqual(pageParams, servedPageParams);
        assert.deepStrictEqual(registriesRendered[0], servedRegistry);
        assert.strictEqual(registriesRendered[1], mountedRegistry);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          servedVirtualDocument,
          document.documentElement,
        );

        sinon.assert.calledOnceWithExactly(
          patchStub,
          mirroredVirtualDocument,
          mountedVirtualDocument,
        );

        assert.strictEqual(ComponentRegistry.entries, mountedRegistry);
      });

      it("is rendered with the flag that keeps what init/2 puts off the queue, the mounted state without it", () => {
        const {renderPageStub} = stubFirstRender();
        const flags = [];

        renderPageStub.callsFake((pageModule) => {
          flags.push([
            isServedPageModule(pageModule),
            Renderer.isServedStateRender,
          ]);

          return mountedVirtualDocument;
        });

        PageRender.render();

        assert.deepStrictEqual(flags, [
          [true, true],
          [false, false],
        ]);

        assert.isFalse(Renderer.isServedStateRender);
      });

      it("clears the flag when its render raises", () => {
        const {renderPageStub} = stubFirstRender();
        const error = new Error("my error");
        let flagDuringRender = null;

        renderPageStub.callsFake(() => {
          flagDuringRender = Renderer.isServedStateRender;
          throw error;
        });

        assert.throws(() => PageRender.render(), error);
        assert.isTrue(flagDuringRender);
        assert.isFalse(Renderer.isServedStateRender);
      });

      it("puts the mounted registry back when its render raises", () => {
        const {renderPageStub} = stubFirstRender();
        const error = new Error("my error");

        renderPageStub.callsFake(() => {
          throw error;
        });

        assert.throws(() => PageRender.render(), error);
        assert.strictEqual(ComponentRegistry.entries, mountedRegistry);
      });

      describe("components marked for the previous user", () => {
        const pageCid = Type.bitstring("page");
        const offPageCid = Type.bitstring("off_page");

        const markedCids = () =>
          [pageCid, offPageCid].filter((cid) =>
            ComponentRegistry.isForPreviousUser(cid),
          );

        beforeEach(() => {
          ComponentRegistry.entries = Type.map([
            ...Object.values(mountedRegistry.data),
            [
              offPageCid,
              Type.map([
                [Type.atom("module"), Type.alias("MyOffPageComponent")],
                [Type.atom("struct"), Type.componentStruct()],
              ]),
            ],
          ]);

          ComponentRegistry.markForPreviousUser();
        });

        it("stay marked until the mounted state's render finishes with them", () => {
          const {renderPageStub} = stubFirstRender();
          let markedAtMountedRender;

          renderPageStub.callsFake((pageModule) => {
            if (isServedPageModule(pageModule)) {
              ComponentRegistry.unmarkForPreviousUser(pageCid);
              ComponentRegistry.unmarkForPreviousUser(offPageCid);

              return servedVirtualDocument;
            }

            markedAtMountedRender = markedCids();
            ComponentRegistry.unmarkForPreviousUser(pageCid);

            return mountedVirtualDocument;
          });

          PageRender.render();

          assert.deepStrictEqual(markedAtMountedRender, [pageCid, offPageCid]);
          assert.deepStrictEqual(markedCids(), [offPageCid]);
        });

        it("stay marked when the served state's render raises", () => {
          const {renderPageStub} = stubFirstRender();
          const error = new Error("my error");

          renderPageStub.callsFake(() => {
            ComponentRegistry.unmarkForPreviousUser(pageCid);
            ComponentRegistry.unmarkForPreviousUser(offPageCid);

            throw error;
          });

          assert.throws(() => PageRender.render(), error);
          assert.deepStrictEqual(markedCids(), [pageCid, offPageCid]);
        });
      });

      it("is not rendered when the page mounted with it", () => {
        const {mirrorStub, renderPageStub} = stubFirstRender();
        PageMount.isServedStateMounted = true;

        PageRender.render();

        sinon.assert.calledOnce(renderPageStub);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          mountedVirtualDocument,
          document.documentElement,
        );
      });

      it("is not rendered when the document has no boot data", () => {
        block.remove();
        BootData.read();

        const {mirrorStub, renderPageStub} = stubFirstRender();

        PageRender.render();

        sinon.assert.calledOnce(renderPageStub);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          mountedVirtualDocument,
          document.documentElement,
        );
      });

      it("is not rendered by a later render", () => {
        const {mirrorStub, renderPageStub} = stubFirstRender();
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        PageRender.render();

        sinon.assert.calledOnce(renderPageStub);
        sinon.assert.notCalled(mirrorStub);
      });
    });

    it("reconciles the global, drag and resolved observer bindings collected during the render", () => {
      const listenerBindings = [
        {target: window, eventName: "keydown", handler: () => {}},
      ];

      const dragBinding = {
        target: {},
        key: "capture:dragover",
        attach: () => {},
        handler: () => {},
      };

      const reachBinding = {
        target: {},
        key: "scroll-edge:bottom",
        attach: () => {},
        handler: () => {},
      };

      // renderPage() collects the page's <window>/<document> bindings into Renderer.listenerBindings.
      sinon.stub(Renderer, "renderPage").callsFake(() => {
        Renderer.listenerBindings = listenerBindings;
        return {sel: "html", data: {}, children: []};
      });

      // Drag and observer bindings are resolved from their patched elements right before
      // reconciliation.
      sinon.stub(Renderer, "resolveDragBindings").returns([dragBinding]);
      sinon.stub(Renderer, "resolveReachBindings").returns([reachBinding]);

      sinon.stub(Vdom, "patchVirtualDocument");
      const reconcileStub = sinon.stub(EventListenerRegistry, "reconcile");
      const recheckStub = sinon.stub(EventListeners, "recheckScrollEdges");

      PageRender.render();

      sinon.assert.calledOnceWithExactly(reconcileStub, [
        dragBinding,
        ...listenerBindings,
        reachBinding,
      ]);

      // Reach listeners persist, so each is rechecked after reconcile to re-sync and auto-fill.
      sinon.assert.calledOnce(recheckStub);
      sinon.assert.callOrder(reconcileStub, recheckStub);
    });

    describe("element refs", () => {
      it("hold the elements the render put under them once the DOM is patched", () => {
        const elementsByRef = new Map([
          [
            Type.encodeMapKey(Type.atom("search")),
            document.createElement("div"),
          ],
        ]);

        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        const patchStub = sinon.stub(Vdom, "patchVirtualDocument");
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        const resolveStub = sinon
          .stub(Renderer, "resolveRefBindings")
          .returns(elementsByRef);

        const pageModule = Type.alias("MyPage");
        sinon.stub(MountedPage, "module").returns(pageModule);

        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        PageRender.render();

        sinon.assert.callOrder(patchStub, resolveStub);
        assert.strictEqual(ElementRefRegistry.elements, elementsByRef);
        assert.strictEqual(ElementRefRegistry.pageModule, pageModule);
      });

      it("keep the last finished render's elements when a render raises", () => {
        const elementsByRef = new Map([
          [
            Type.encodeMapKey(Type.atom("search")),
            document.createElement("div"),
          ],
        ]);

        const pageModule = Type.alias("MyPage");

        ElementRefRegistry.replace(elementsByRef, pageModule);

        sinon.stub(Renderer, "renderPage").throws(new Error("render failed"));

        assert.throws(() => PageRender.render(), "render failed");

        assert.strictEqual(ElementRefRegistry.elements, elementsByRef);
        assert.strictEqual(ElementRefRegistry.pageModule, pageModule);
      });
    });

    // A full document load has no previous render to diff against, only the page the server sent,
    // so the old side is this render mirrored onto it. Reading the page into a vdom of its own
    // instead would describe it in terms the render never uses, and every node would be rebuilt.
    it("seeds the first render by mirroring it onto the page the server sent", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};
      const mirroredVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      const mirrorStub = sinon
        .stub(Vdom, "mirror")
        .returns(mirroredVirtualDocument);
      const patchStub = sinon.stub(Vdom, "patchVirtualDocument");

      PageRender.virtualDocument = null;

      PageRender.render();

      sinon.assert.calledOnceWithExactly(
        mirrorStub,
        renderedVirtualDocument,
        document.documentElement,
      );

      sinon.assert.calledOnceWithExactly(
        patchStub,
        mirroredVirtualDocument,
        renderedVirtualDocument,
      );
    });

    it("leaves a render that has a previous one to diff against alone", () => {
      const previousVirtualDocument = {sel: "html", data: {}, children: []};
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      const mirrorStub = sinon.stub(Vdom, "mirror");
      const patchStub = sinon.stub(Vdom, "patchVirtualDocument");

      PageRender.virtualDocument = previousVirtualDocument;

      PageRender.render();

      sinon.assert.notCalled(mirrorStub);

      sinon.assert.calledOnceWithExactly(
        patchStub,
        previousVirtualDocument,
        renderedVirtualDocument,
      );
    });

    describe("focus", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      let patchStub, resetStub, settleStub;

      beforeEach(() => {
        sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        patchStub = sinon.stub(Vdom, "patchVirtualDocument");
        resetStub = sinon.stub(Renderer, "resetFocusCandidates");
        settleStub = sinon.stub(Renderer, "settleFocus");

        PageRender.virtualDocument = {sel: "html", data: {}, children: []};
      });

      it("resets the candidates before the patch and settles them after it", () => {
        PageRender.render();

        sinon.assert.callOrder(resetStub, patchStub, settleStub);
        sinon.assert.calledOnceWithExactly(settleStub, false);
      });

      it("settles nothing on the boot render", () => {
        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
        PageRender.virtualDocument = null;

        PageRender.render();

        sinon.assert.calledOnceWithExactly(settleStub, true);
      });

      // The focus and blur events a settled focus fires dispatch into the queue, which has to
      // hold them until the render is done, the way it holds a focusout the patch causes.
      it("settles focus while the render flag is still set", () => {
        let isRenderingDuringSettle = null;

        settleStub.callsFake(() => {
          isRenderingDuringSettle = PageRender.isRendering;
        });

        PageRender.render();

        assert.isTrue(isRenderingDuringSettle);
      });

      // A history restore has no interim patch: the left page stays up until this render, so
      // this render is where the page appears.
      it("patches a mount with no page shown before it as a page arrival", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return PageRender.virtualDocument;
        });

        PageMount.isMounting = true;

        PageRender.render();

        assert.isTrue(isPageArrivalDuringPatch);
      });

      // The interim patch of the navigation put the page on screen and settled its focus.
      it("patches a mount after a shown page as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return PageRender.virtualDocument;
        });

        PageMount.isMounting = true;
        PageTransition.isPageShown = true;

        PageRender.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });

      it("patches the boot render as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
        PageRender.virtualDocument = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return {sel: "html", data: {}, children: []};
        });

        PageMount.isMounting = true;

        PageRender.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });

      it("patches a render that is no mount as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return PageRender.virtualDocument;
        });

        PageRender.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });
    });

    // A dispatch arriving while the flag is set has to wait for the render to finish, so the flag
    // has to be set for the whole of the render and cleared by the time it returns.
    it("marks itself as running while it patches", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      sinon.stub(EventListenerRegistry, "reconcile");
      sinon.stub(EventListeners, "recheckScrollEdges");

      let isRenderingDuringPatch = null;

      sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
        isRenderingDuringPatch = PageRender.isRendering;
      });

      PageRender.virtualDocument = {sel: "html", data: {}, children: []};

      PageRender.render();

      assert.isTrue(isRenderingDuringPatch);
      assert.isFalse(PageRender.isRendering);
    });

    // A page's template expressions are app code and can raise. A render that died with the flag
    // still set would leave every dispatch after it waiting for a render that had already ended.
    it("stops marking itself as running when the render raises", () => {
      sinon.stub(Renderer, "renderPage").throws(new Error("render failed"));

      assert.throws(() => PageRender.render(), Error, "render failed");

      assert.isFalse(PageRender.isRendering);
    });

    // An undelayed dispatch settles synchronously, so one arriving from inside the patch would
    // otherwise run there and render into the tree the patch is walking.
    it("holds a dispatch that arrives while it is running, and runs it once it is done", () => {
      const calls = [];

      sinon
        .stub(ActionRunner, "execute")
        .callsFake(() => calls.push("execute action"));

      stubRender(() => {
        ActionScheduler.schedule(deferredAction1);
        clock.tick(0);
        calls.push("finish patch");
      });

      PageRender.render();

      assert.deepStrictEqual(calls, ["finish patch", "execute action"]);
    });

    it("runs waiting dispatches in the order they arrived", () => {
      const executeActionStub = sinon.stub(ActionRunner, "execute");

      stubRender(() => {
        ActionScheduler.schedule(deferredAction1);
        ActionScheduler.schedule(deferredAction2);
        clock.tick(0);
      });

      PageRender.render();

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.getCall(0).args, [
        deferredAction1,
        0,
        0,
      ]);

      assert.deepStrictEqual(executeActionStub.getCall(1).args, [
        deferredAction2,
        0,
        0,
      ]);
    });

    // A single focusout flushes every pending slot on the element at once, so a queue of several
    // is the ordinary case and they have nothing to do with one another - the same bargain the
    // debouncer makes with the callbacks it flushes.
    it("delivers every waiting dispatch when one of them raises, and raises the first error", () => {
      const executed = [];

      sinon.stub(ActionRunner, "execute").callsFake((action) => {
        executed.push(action);

        if (action === deferredAction1) {
          throw new Error("action failed");
        }
      });

      stubRender(() => {
        ActionScheduler.schedule(deferredAction1);
        ActionScheduler.schedule(deferredAction2);
        clock.tick(0);
      });

      assert.throws(() => PageRender.render(), Error, "action failed");

      assert.deepStrictEqual(executed, [deferredAction1, deferredAction2]);
    });

    // A render that raised left the DOM and the virtual document describing different pages, so
    // running the queue against that repairs nothing. It waits for a render that finishes.
    it("keeps a waiting dispatch when the render raises, and runs it on the next render", () => {
      const executeActionStub = sinon.stub(ActionRunner, "execute");

      let patchCount = 0;

      stubRender(() => {
        patchCount += 1;

        if (patchCount === 1) {
          ActionScheduler.schedule(deferredAction1);
          clock.tick(0);
        }
      });

      let reconcileCount = 0;

      // The reconcile runs after the patch, so the dispatch is already held when this raises.
      EventListenerRegistry.reconcile.callsFake(() => {
        reconcileCount += 1;

        if (reconcileCount === 1) {
          throw new Error("reconcile failed");
        }
      });

      assert.throws(() => PageRender.render(), Error, "reconcile failed");

      sinon.assert.notCalled(executeActionStub);

      PageRender.render();

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        deferredAction1,
        0,
        0,
      );
    });
  });

  describe("renderForNewUser()", () => {
    afterEach(() => sinon.restore());

    it("renders the page", () => {
      const renderStub = sinon.stub(PageRender, "render");

      PageRender.renderForNewUser();

      sinon.assert.calledOnceWithExactly(renderStub);
    });

    it("doesn't raise when the render raises", () => {
      const renderStub = sinon
        .stub(PageRender, "render")
        .throws(new Error("render failed"));

      assert.doesNotThrow(() => PageRender.renderForNewUser());

      sinon.assert.calledOnce(renderStub);
    });
  });
});
