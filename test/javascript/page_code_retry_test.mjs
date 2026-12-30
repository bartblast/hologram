"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import MountGate from "../../assets/js/mount_gate.mjs";
import PageCodeRetry from "../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("PageCodeRetry", () => {
  const digest = "AAAAAAAA";
  const path = "/hologram/page-MyPage-AAAAAAAA.js";

  let clock, originalDomEpoch, originalRegistryEpoch, requestStub;

  const schedule = () => PageCodeRetry.schedule(digest, path);

  beforeEach(() => {
    originalDomEpoch = PageEpochs.domEpoch;
    originalRegistryEpoch = PageEpochs.registryEpoch;

    PageEpochs.domEpoch = 5;
    PageEpochs.registryEpoch = 4;
    MountGate.require([digest]);

    clock = sinon.useFakeTimers();
    requestStub = sinon.stub(ScriptRegistry, "request");
  });

  afterEach(() => {
    PageCodeRetry.reset();
    requestStub.restore();
    clock.restore();

    MountGate.require([]);
    PageEpochs.deadEpochs.clear();
    PageEpochs.domEpoch = originalDomEpoch;
    PageEpochs.registryEpoch = originalRegistryEpoch;
  });

  describe("schedule()", () => {
    it("fetches the script again after the delay", () => {
      schedule();

      clock.tick(999);
      sinon.assert.notCalled(requestStub);

      clock.tick(1);
      sinon.assert.calledOnceWithExactly(requestStub, [{digest, path}]);
    });

    it("doubles the delay with each failed fetch up to the cap", () => {
      const delays = [];

      for (let i = 0; i < 8; i++) {
        const scheduledAt = Date.now();

        schedule();
        clock.next();
        delays.push(Date.now() - scheduledAt);
      }

      assert.deepStrictEqual(
        delays,
        [1_000, 2_000, 4_000, 8_000, 16_000, 32_000, 32_000, 32_000],
      );

      sinon.assert.callCount(requestStub, 8);
    });

    it("returns the number of failed fetches", () => {
      assert.equal(schedule(), 1);
      assert.equal(schedule(), 2);
      assert.equal(schedule(), 3);
    });

    it("counts the fetches of each script on its own", () => {
      schedule();
      schedule();

      assert.equal(
        PageCodeRetry.schedule("BBBBBBBB", "/hologram/chunk-BBBBBBBB.js"),
        1,
      );
    });

    it("keeps one timer when the script fails again before the next fetch", () => {
      schedule();
      schedule();

      assert.equal(clock.countTimers(), 1);

      clock.tick(2_000);
      sinon.assert.calledOnce(requestStub);
    });

    // The same page opened again within the delay.
    it("starts over for a script that fails under another epoch", () => {
      schedule();
      schedule();
      PageEpochs.beginOnScreen();

      assert.equal(schedule(), 1);
      assert.equal(clock.countTimers(), 1);

      clock.tick(1_000);
      sinon.assert.calledOnce(requestStub);
    });

    for (const [description, change] of [
      ["the page was left", () => PageEpochs.beginOnScreen()],
      ["a history restore was decided on", () => PageEpochs.beginInRegistry()],
      ["the page can never mount", () => PageEpochs.markDead(5)],
      ["no mount waits for the script", () => MountGate.require(["BBBBBBBB"])],
    ]) {
      it(`fetches nothing and forgets the script when ${description}`, () => {
        schedule();
        change();
        clock.tick(1_000);

        sinon.assert.notCalled(requestStub);
        assert.equal(PageCodeRetry.entries.size, 0);
        assert.equal(clock.countTimers(), 0);
      });
    }
  });

  it("reset()", () => {
    schedule();
    PageCodeRetry.reset();

    assert.equal(PageCodeRetry.entries.size, 0);
    assert.equal(clock.countTimers(), 0);
    assert.equal(schedule(), 1);
  });
});
