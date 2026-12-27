"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import BootState from "../../assets/js/boot_state.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("BootState", () => {
  let originalState, originalWaiters;

  beforeEach(() => {
    originalState = BootState.state;
    originalWaiters = BootState.waiters;

    BootState.state = "pending";
    BootState.waiters = [];
  });

  afterEach(() => {
    BootState.state = originalState;
    BootState.waiters = originalWaiters;
  });

  describe("fail()", () => {
    it("settles a pending start as failed", () => {
      const waiter = sinon.spy();
      BootState.waiters = [waiter];

      BootState.fail();

      assert.equal(BootState.state, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
    });

    it("leaves a start that has settled already", () => {
      const waiter = sinon.spy();
      BootState.state = "rendered";
      BootState.waiters = [waiter];

      BootState.fail();

      assert.equal(BootState.state, "rendered");
      sinon.assert.notCalled(waiter);
    });
  });

  describe("settle()", () => {
    it("sets the state, calls the waiters with it in order and drops them", () => {
      const waiter1 = sinon.spy();
      const waiter2 = sinon.spy();
      BootState.waiters = [waiter1, waiter2];

      BootState.settle("rendered");

      assert.equal(BootState.state, "rendered");
      sinon.assert.calledOnceWithExactly(waiter1, "rendered");
      sinon.assert.calledOnceWithExactly(waiter2, "rendered");
      sinon.assert.callOrder(waiter1, waiter2);
      assert.deepStrictEqual(BootState.waiters, []);
    });

    it("moves a failed start to rendered", () => {
      BootState.state = "failed";

      BootState.settle("rendered");

      assert.equal(BootState.state, "rendered");
    });
  });

  describe("whenSettled()", () => {
    it("resolves with the state the start settles in", async () => {
      const settled = BootState.whenSettled();

      assert.equal(BootState.waiters.length, 1);

      BootState.settle("failed");

      assert.equal(await settled, "failed");
    });
  });
});
