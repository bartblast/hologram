"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Client from "../../assets/js/client.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";

defineRuntimeGlobals();

class FakeBroadcastChannel {
  static instances = [];

  constructor(name) {
    this.name = name;
    this.onmessage = null;
    this.posts = [];

    FakeBroadcastChannel.instances.push(this);
  }

  postMessage(message) {
    this.posts.push(message);
  }
}

describe("IdentityBroadcast", () => {
  let catchingUp, delays, originalBroadcastChannel, settling;

  beforeEach(() => {
    originalBroadcastChannel = globalThis.BroadcastChannel;
    globalThis.BroadcastChannel = FakeBroadcastChannel;
    FakeBroadcastChannel.instances = [];

    delays = Client.IDENTITY_ASK_DELAYS_MS;
    Client.IDENTITY_ASK_DELAYS_MS = [0, 1, 1];

    catchingUp = sinon.stub(Client, "catchUpIdentity");
    settling = sinon.stub(Client, "settleIdentity").resolves();

    IdentityTracker.init("5.ann");
  });

  afterEach(() => {
    globalThis.BroadcastChannel = originalBroadcastChannel;
    Client.IDENTITY_ASK_DELAYS_MS = delays;
    sinon.restore();

    IdentityBroadcast.channel = null;
    IdentityBroadcast.reset();

    IdentityTracker.documentPeriod = null;
    IdentityTracker.onChange = null;
    IdentityTracker.period = null;
    IdentityTracker.periods = new Set();
    IdentityTracker.tag = null;
  });

  // Has the server answer the given tags, one per ask, and the last one from then on.
  function answer(...tags) {
    let ask = 0;

    settling.callsFake(async () => {
      IdentityTracker.observe(tags[Math.min(ask, tags.length - 1)]);
      ask += 1;
    });
  }

  describe("start()", () => {
    it("opens the channel and posts the document's tag", () => {
      IdentityBroadcast.start();

      assert.equal(FakeBroadcastChannel.instances.length, 1);

      const channel = FakeBroadcastChannel.instances[0];

      assert.equal(channel.name, "hologram:identity");
      assert.equal(IdentityBroadcast.channel, channel);
      assert.deepStrictEqual(channel.posts, ["5.ann"]);
    });

    it("posts nothing when the tracker holds no tag", () => {
      IdentityTracker.init(null);

      IdentityBroadcast.start();

      assert.deepStrictEqual(FakeBroadcastChannel.instances[0].posts, []);
    });

    it("does nothing without BroadcastChannel", () => {
      delete globalThis.BroadcastChannel;

      IdentityBroadcast.start();

      assert.isNull(IdentityBroadcast.channel);
      assert.isNull(IdentityTracker.onChange);
    });

    it("opens no second channel", () => {
      IdentityBroadcast.start();
      IdentityBroadcast.start();

      assert.equal(FakeBroadcastChannel.instances.length, 1);
    });

    it("posts each tag the tracker moves to", () => {
      IdentityBroadcast.start();

      IdentityTracker.observe("6.bob");

      assert.deepStrictEqual(FakeBroadcastChannel.instances[0].posts, [
        "5.ann",
        "6.bob",
      ]);
    });

    it("posts nothing when the tracker stays on its tag", () => {
      IdentityBroadcast.start();

      IdentityTracker.observe("5.ann");

      assert.deepStrictEqual(FakeBroadcastChannel.instances[0].posts, [
        "5.ann",
      ]);
    });

    it("hands a message on the channel to receive()", () => {
      const receiving = sinon.stub(IdentityBroadcast, "receive");

      IdentityBroadcast.start();
      FakeBroadcastChannel.instances[0].onmessage({data: "6.bob"});

      sinon.assert.calledOnceWithExactly(receiving, "6.bob");
    });
  });

  describe("post()", () => {
    it("drops an error the channel throws", () => {
      IdentityBroadcast.start();

      sinon
        .stub(FakeBroadcastChannel.instances[0], "postMessage")
        .throws(new Error("closed"));

      assert.doesNotThrow(() => IdentityBroadcast.post("6.bob"));
    });
  });

  describe("receive()", () => {
    it("ignores what isn't a tag", async () => {
      await IdentityBroadcast.receive({tag: "6.bob"});

      sinon.assert.notCalled(settling);
      sinon.assert.notCalled(catchingUp);
    });

    // What moved the tracker may have left the stream alone, as a prefetched page does.
    it("catches up on the tag the tracker holds without asking", async () => {
      await IdentityBroadcast.receive("5.ann");

      sinon.assert.notCalled(settling);
      sinon.assert.calledOnceWithExactly(catchingUp, {settling: null});
    });

    it("catches up on the tag the tracker holds while a run is under way", async () => {
      answer("5.ann", "6.bob");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("5.ann");

      sinon.assert.calledOnce(settling);
      sinon.assert.calledOnce(catchingUp);

      await first;

      sinon.assert.calledTwice(catchingUp);
    });

    it("skips the ask once the tracker has moved while the run waited", async () => {
      const clock = sinon.useFakeTimers({toFake: ["setTimeout"]});
      const receiving = IdentityBroadcast.receive("6.bob");

      // The first ask has answered and the run waits out the next delay.
      await clock.tickAsync(0);
      sinon.assert.calledOnce(settling);

      // The stream moves the tracker meanwhile.
      IdentityTracker.observe("6.bob");

      await clock.tickAsync(1);
      await receiving;

      sinon.assert.calledOnce(settling);
      sinon.assert.calledOnce(catchingUp);
    });

    it("ignores a tag from before the one the tracker holds", async () => {
      await IdentityBroadcast.receive("4.bob");

      sinon.assert.notCalled(settling);
      sinon.assert.notCalled(catchingUp);
    });

    it("asks the server and catches up once the answer moves the tracker", async () => {
      answer("6.bob");

      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledOnce(settling);
      sinon.assert.calledOnceWithExactly(catchingUp, {settling: null});
      assert.equal(IdentityTracker.tag, "6.bob");
    });

    // The post came before the login's cookie landed.
    it("asks again while the answer names the tag the tracker holds", async () => {
      answer("5.ann", "5.ann", "6.bob");

      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledThrice(settling);
      sinon.assert.calledOnce(catchingUp);
      assert.equal(IdentityTracker.tag, "6.bob");
    });

    it("catches up on whatever tag the answer moves the tracker to", async () => {
      answer("7.cid");

      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledOnce(catchingUp);
      assert.equal(IdentityTracker.tag, "7.cid");
    });

    it("stops asking without a catch-up when the answer never moves the tracker", async () => {
      answer("5.ann");

      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledThrice(settling);
      sinon.assert.notCalled(catchingUp);
    });

    it("starts no second run while one is under way", async () => {
      answer("5.ann", "6.bob");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("6.bob");
      await first;

      sinon.assert.calledTwice(settling);
      sinon.assert.calledOnce(catchingUp);
    });

    it("runs again once a run has ended", async () => {
      answer("5.ann");
      await IdentityBroadcast.receive("6.bob");

      answer("6.bob");
      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledOnce(catchingUp);
    });

    // A logout's tag has no stamp, so it isn't from before the current one.
    it("asks about a tag with no session", async () => {
      answer("none.x");

      await IdentityBroadcast.receive("none.x");

      sinon.assert.calledOnce(settling);
      sinon.assert.calledOnce(catchingUp);
    });

    it("asks about a tag with the same stamp", async () => {
      answer("5.bob");

      await IdentityBroadcast.receive("5.bob");

      sinon.assert.calledOnce(settling);
      sinon.assert.calledOnce(catchingUp);
    });
  });
});
