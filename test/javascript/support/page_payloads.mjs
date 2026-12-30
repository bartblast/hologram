"use strict";

import {sinon} from "./helpers.mjs";

import ActionQueue from "../../../assets/js/action_queue.mjs";
import BootState from "../../../assets/js/boot_state.mjs";
import BrowserLocation from "../../../assets/js/browser_location.mjs";
import Client from "../../../assets/js/client.mjs";
import MountGate from "../../../assets/js/mount_gate.mjs";
import PageCodeRetry from "../../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../../assets/js/page_epochs.mjs";
import PageMount from "../../../assets/js/page_mount.mjs";
import PageRender from "../../../assets/js/page_render.mjs";
import Renderer from "../../../assets/js/renderer.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import Type from "../../../assets/js/type.mjs";
import Vdom from "../../../assets/js/vdom.mjs";

// Payloads of fetched pages, for the tests that load one. CI's mocha loads this file as a test file
// too, so nothing registers a hook or a test when it loads.

let assignStub;

// The URLs handed to the browser and the stub of the page fetch, new for each test (see
// registerPageLoadHooks).
export let assignedUrls, fetchPageStub;

// A payload field holds a term the way the server sends it: serialized, and already parsed
// along with the rest of the response.
export const serialized = (term) =>
  JSON.parse(Serializer.serialize(term, "server"));

const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");
export const serializedModule7 = serialized(module7);
export const serializedNoParams = serialized(Type.map());

// Built once: some tests stub the serializer to watch what the page snapshot saves.
export const serializedEmptyList = serialized(Type.list());

export const redirectTo = (to, serializedPageModule = serializedModule7) => ({
  pageModule: serializedPageModule,
  pageParams: serializedNoParams,
  to: to,
  type: "redirect",
});

// The wire form: an element is [tagName, attributes, children], attributes are a flat
// name/value run, and text is a bare string.
export const wireElement = (tagName, attributes = [], children = []) => [
  tagName,
  attributes,
  children,
];

export const bundlePath = (pageDigest) =>
  `/hologram/page-Hologram.Test.Fixtures.Module7-${pageDigest}.js`;

export const wireBundleScript = (pageDigest) =>
  wireElement("script", ["src", bundlePath(pageDigest)]);

// What the server sends: the whole document, the page's own bundle script included.
export const treeFor = (pageDigest, bodyText) => [
  wireElement(
    "html",
    [],
    [
      wireElement("head", [], [wireBundleScript(pageDigest)]),
      wireElement("body", [], [bodyText]),
    ],
  ),
];

// The mount data the server used to write into an inline script, carried as payload fields.
export const serializedComponentRegistry = serialized(
  Type.map([
    [
      Type.bitstring("page"),
      Type.map([
        [Type.atom("module"), module7],
        [
          Type.atom("struct"),
          Type.componentStruct({
            state: Type.map([[Type.atom("count"), Type.integer(7)]]),
          }),
        ],
      ]),
    ],
  ]),
);

export const payloadFor = (pageDigest, bodyText = "page content") => ({
  componentRegistry: serializedComponentRegistry,
  pageDigest: pageDigest,
  pageModule: serializedModule7,
  pageParams: serializedNoParams,
  selfEchoes: serializedEmptyList,
  subReceiptAdds: serializedEmptyList,
  subReceiptDrops: serializedEmptyList,
  tree: treeFor(pageDigest, bodyText),
  type: "page",
});

export const bundleScript = (pageDigest) =>
  document.head.querySelector(`script[src="${bundlePath(pageDigest)}"]`);

export const chunkScript = (chunkDigest) =>
  document.head.querySelector(
    `script[src="/hologram/chunk-${chunkDigest}.js"]`,
  );

// The page a navigation patches against, which on a document load is the render mirrored
// onto what the server sent.
export const seedCurrentPage = () => {
  PageRender.virtualDocument = Vdom.mirror(
    Renderer.renderTree(
      Renderer.decodeTree(treeFor("current", "current page content")),
    ),
    document.documentElement,
  );
};

// Takes the fetched bundles out of the document and forgets them, with what waited for them.
export const removeBundleScripts = () => {
  document.head
    .querySelectorAll("script[src^='/hologram/']")
    .forEach((script) => script.remove());

  PageCodeRetry.reset();
  ScriptRegistry.statuses.clear();
  MountGate.require([]);
  MountGate.cancel();
};

// Registers the hooks of a describe whose tests load pages. Called inside the describe.
export const registerPageLoadHooks = () => {
  // The page has had its first render: a popstate before it waits for it (see
  // BackForward.handlePopstateEvent()).
  beforeEach(() => {
    assignedUrls = [];

    assignStub = sinon
      .stub(BrowserLocation, "assign")
      .callsFake((url) => assignedUrls.push(url));

    fetchPageStub = sinon.stub(Client, "fetchPage");
    BootState.state = "rendered";
  });

  afterEach(() => {
    Client.fetchPage.restore();
    assignStub.restore();
    BootState.state = "pending";

    // A navigation opens a transition window and only a mount closes it, which these tests
    // never reach - so it is closed here rather than left open for whatever runs next. The
    // same goes for the queue a held action waits in and the gate a reached mount sets.
    PageEpochs.domEpoch = 0;
    PageEpochs.registryEpoch = 0;
    PageMount.hasFailed = false;
    PageMount.isMounting = false;
    ActionQueue.entries = [];
  });
};
