"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
} from "./support/helpers.mjs";

import PageEpochs from "../../assets/js/page_epochs.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("PageEpochs", () => {
  let originalComponentsEpoch,
    originalDeadEpochs,
    originalDomEpoch,
    originalRegistryEpoch;

  beforeEach(() => {
    originalComponentsEpoch = PageEpochs.componentsEpoch;
    originalDeadEpochs = PageEpochs.deadEpochs;
    originalDomEpoch = PageEpochs.domEpoch;
    originalRegistryEpoch = PageEpochs.registryEpoch;

    PageEpochs.componentsEpoch = 3;
    PageEpochs.deadEpochs = new Set();
    PageEpochs.domEpoch = 3;
    PageEpochs.registryEpoch = 3;
  });

  afterEach(() => {
    PageEpochs.componentsEpoch = originalComponentsEpoch;
    PageEpochs.deadEpochs = originalDeadEpochs;
    PageEpochs.domEpoch = originalDomEpoch;
    PageEpochs.registryEpoch = originalRegistryEpoch;
  });

  describe("beginInRegistry()", () => {
    it("moves the registry past the page on screen when that one is ahead", () => {
      PageEpochs.domEpoch = 5;

      PageEpochs.beginInRegistry();

      assert.equal(PageEpochs.registryEpoch, 6);
      assert.equal(PageEpochs.domEpoch, 5);
      assert.equal(PageEpochs.componentsEpoch, 3);
    });

    it("moves the registry past its own page when that one is ahead", () => {
      PageEpochs.registryEpoch = 5;

      PageEpochs.beginInRegistry();

      assert.equal(PageEpochs.registryEpoch, 6);
      assert.equal(PageEpochs.domEpoch, 3);
      assert.equal(PageEpochs.componentsEpoch, 3);
    });
  });

  describe("beginOnScreen()", () => {
    it("moves the screen past its own page when that one is ahead", () => {
      PageEpochs.domEpoch = 5;

      PageEpochs.beginOnScreen();

      assert.equal(PageEpochs.domEpoch, 6);
      assert.equal(PageEpochs.registryEpoch, 3);
      assert.equal(PageEpochs.componentsEpoch, 3);
    });

    it("moves the screen past the registry's page when that one is ahead", () => {
      PageEpochs.registryEpoch = 5;

      PageEpochs.beginOnScreen();

      assert.equal(PageEpochs.domEpoch, 6);
      assert.equal(PageEpochs.registryEpoch, 5);
      assert.equal(PageEpochs.componentsEpoch, 3);
    });
  });

  describe("isLeft()", () => {
    it("is false for the page on screen", () => {
      assert.isFalse(PageEpochs.isLeft(3));
    });

    it("is true for a page left for another one", () => {
      PageEpochs.registryEpoch = 4;

      assert.isTrue(PageEpochs.isLeft(3));
    });

    it("is true for a page whose navigation failed", () => {
      PageEpochs.deadEpochs.add(3);

      assert.isTrue(PageEpochs.isLeft(3));
    });
  });

  describe("isPageOnScreenLeft()", () => {
    it("is false when the registry answers for the page on screen", () => {
      assert.isFalse(PageEpochs.isPageOnScreenLeft());
    });

    it("is false when the screen is ahead", () => {
      PageEpochs.domEpoch = 4;

      assert.isFalse(PageEpochs.isPageOnScreenLeft());
    });

    it("is true when the registry is ahead", () => {
      PageEpochs.registryEpoch = 4;

      assert.isTrue(PageEpochs.isPageOnScreenLeft());
    });
  });

  describe("isSettled()", () => {
    it("is true when the registry answers for the page on screen", () => {
      assert.isTrue(PageEpochs.isSettled());
    });

    it("is false when the screen is ahead", () => {
      PageEpochs.domEpoch = 4;

      assert.isFalse(PageEpochs.isSettled());
    });

    it("is false when the registry is ahead", () => {
      PageEpochs.registryEpoch = 4;

      assert.isFalse(PageEpochs.isSettled());
    });
  });

  describe("latest()", () => {
    it("is the epoch of the page on screen when that one is ahead", () => {
      PageEpochs.domEpoch = 5;

      assert.equal(PageEpochs.latest(), 5);
    });

    it("is the epoch of the registry's page when that one is ahead", () => {
      PageEpochs.registryEpoch = 5;

      assert.equal(PageEpochs.latest(), 5);
    });
  });

  describe("markDead()", () => {
    it("records the epoch as dead", () => {
      PageEpochs.markDead(4);

      assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [4]);
    });
  });

  describe("mount()", () => {
    it("brings the registry to the page on screen when that one is ahead", () => {
      PageEpochs.domEpoch = 5;

      assert.equal(PageEpochs.mount(), 5);

      assert.equal(PageEpochs.registryEpoch, 5);
      assert.equal(PageEpochs.componentsEpoch, 5);
      assert.equal(PageEpochs.domEpoch, 5);
    });

    it("keeps the registry's page, and what is on screen, when the registry is ahead", () => {
      PageEpochs.registryEpoch = 5;

      assert.equal(PageEpochs.mount(), 5);

      assert.equal(PageEpochs.registryEpoch, 5);
      assert.equal(PageEpochs.componentsEpoch, 5);
      assert.equal(PageEpochs.domEpoch, 3);
    });
  });

  describe("show()", () => {
    it("brings the screen to the epoch", () => {
      PageEpochs.show(4);

      assert.equal(PageEpochs.domEpoch, 4);
    });

    it("keeps an epoch that is further on", () => {
      PageEpochs.domEpoch = 5;

      PageEpochs.show(4);

      assert.equal(PageEpochs.domEpoch, 5);
    });
  });

  describe("takeComponents()", () => {
    it("brings the components to the registry's page", () => {
      PageEpochs.registryEpoch = 4;

      PageEpochs.takeComponents();

      assert.equal(PageEpochs.componentsEpoch, 4);
    });
  });
});
