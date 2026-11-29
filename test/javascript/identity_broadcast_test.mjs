"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Client from "../../assets/js/client.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";

defineRuntimeGlobals();

class FakeBroadcastChannel {
  static instances = [];

  constructor(name) {
    this.closed = false;
    this.name = name;
    this.onmessage = null;
    this.posts = [];

    FakeBroadcastChannel.instances.push(this);
  }

  close() {
    this.closed = true;
  }

  postMessage(message) {
    this.posts.push(message);
  }
}

function responseNaming(tag) {
  return {
    headers: {get: (name) => (name === IdentityTracker.HEADER ? tag : null)},
  };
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

  // Through Client.observeIdentity, which takes in every response's tag.
  describe("confirm()", () => {
    function posts() {
      return FakeBroadcastChannel.instances[0].posts;
    }

    // The stream moved the tracker before the login's cookie landed.
    it("posts the tag again when a response names it", () => {
      IdentityBroadcast.start();
      IdentityTracker.observe("6.bob");

      Client.observeIdentity(responseNaming("6.bob"));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob", "6.bob"]);
    });

    it("posts a tag once however many responses name it", () => {
      IdentityBroadcast.start();
      IdentityTracker.observe("6.bob");

      Client.observeIdentity(responseNaming("6.bob"));
      Client.observeIdentity(responseNaming("6.bob"));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob", "6.bob"]);
    });

    it("posts a tag a response moved the tracker to only as it moves", () => {
      IdentityBroadcast.start();

      Client.observeIdentity(responseNaming("6.bob"));
      Client.observeIdentity(responseNaming("6.bob"));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob"]);
    });

    // The tracker came back to the tag before its cookie did.
    it("posts a tag again when a response names it after the tracker left it and came back", () => {
      IdentityBroadcast.start();
      IdentityTracker.observe("6.bob");
      IdentityTracker.observe("5.ann");

      Client.observeIdentity(responseNaming("5.ann"));
      Client.observeIdentity(responseNaming("5.ann"));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob", "5.ann", "5.ann"]);
    });

    it("posts the document's tag again for no response", () => {
      IdentityBroadcast.start();

      Client.observeIdentity(responseNaming("5.ann"));

      assert.deepStrictEqual(posts(), ["5.ann"]);
    });

    it("posts nothing for a response that names an identity the session has left", () => {
      IdentityBroadcast.start();
      IdentityTracker.observe("6.bob");

      Client.observeIdentity(responseNaming("5.ann"));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob"]);
    });

    it("posts nothing for a response with no tag", () => {
      IdentityBroadcast.start();
      IdentityTracker.observe("6.bob");

      Client.observeIdentity(responseNaming(null));

      assert.deepStrictEqual(posts(), ["5.ann", "6.bob"]);
    });

    it("posts nothing before the channel opens", () => {
      IdentityTracker.observe("6.bob");
      Client.observeIdentity(responseNaming("6.bob"));

      IdentityBroadcast.start();

      assert.deepStrictEqual(posts(), ["6.bob"]);
    });
  });

  describe("suspend() and resume()", () => {
    it("closes the channel and posts nothing while it's closed", () => {
      IdentityBroadcast.start();
      IdentityBroadcast.suspend();

      IdentityTracker.observe("6.bob");

      const channel = FakeBroadcastChannel.instances[0];

      assert.isTrue(channel.closed);
      assert.isNull(IdentityBroadcast.channel);
      assert.deepStrictEqual(channel.posts, ["5.ann"]);
    });

    it("opens the channel again and posts the tag the tracker holds", () => {
      IdentityBroadcast.start();
      IdentityBroadcast.suspend();
      IdentityTracker.observe("6.bob");

      IdentityBroadcast.resume(IdentityBroadcast.leaveCount);

      assert.equal(FakeBroadcastChannel.instances.length, 2);

      const channel = FakeBroadcastChannel.instances[1];

      assert.equal(IdentityBroadcast.channel, channel);
      assert.deepStrictEqual(channel.posts, ["6.bob"]);

      IdentityTracker.observe("7.cid");

      assert.deepStrictEqual(channel.posts, ["6.bob", "7.cid"]);
    });

    it("opens nothing for a page whose channel was never opened", () => {
      IdentityBroadcast.suspend();
      IdentityBroadcast.resume(IdentityBroadcast.leaveCount);

      assert.equal(FakeBroadcastChannel.instances.length, 0);
      assert.isNull(IdentityBroadcast.channel);
    });

    it("opens nothing for a page left again before the identity check answered", () => {
      IdentityBroadcast.start();
      IdentityBroadcast.suspend();

      const leaveCount = IdentityBroadcast.leaveCount;

      IdentityBroadcast.suspend();
      IdentityBroadcast.resume(leaveCount);

      assert.equal(FakeBroadcastChannel.instances.length, 1);
      assert.isNull(IdentityBroadcast.channel);

      IdentityBroadcast.resume(IdentityBroadcast.leaveCount);

      assert.equal(FakeBroadcastChannel.instances.length, 2);
    });

    it("opens the channel once for a second resume", () => {
      IdentityBroadcast.start();
      IdentityBroadcast.suspend();

      IdentityBroadcast.resume(IdentityBroadcast.leaveCount);
      IdentityBroadcast.resume(IdentityBroadcast.leaveCount);

      assert.equal(FakeBroadcastChannel.instances.length, 2);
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

    it("asks once about a tag from before the one the tracker holds", async () => {
      answer("5.ann");

      await IdentityBroadcast.receive("4.bob");

      sinon.assert.calledOnceWithExactly(settling, "4.bob");
      sinon.assert.notCalled(catchingUp);
    });

    // A late response set the other tab's cookie back.
    it("catches up when the answer to a tag from before the one the tracker holds moves it", async () => {
      answer("4.bob");

      await IdentityBroadcast.receive("4.bob");

      sinon.assert.calledOnceWithExactly(catchingUp, {settling: null});
      assert.equal(IdentityTracker.tag, "4.bob");
    });

    it("asks the server and catches up once the answer moves the tracker", async () => {
      answer("6.bob");

      await IdentityBroadcast.receive("6.bob");

      sinon.assert.calledOnceWithExactly(settling, "6.bob");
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

    // The post that came after the login's cookie landed while the run's last ask was out.
    it("asks once more when a tag was posted during a run that gave up", async () => {
      answer("5.ann", "5.ann", "5.ann", "6.bob");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("6.bob");
      await first;

      sinon.assert.callCount(settling, 4);
      sinon.assert.calledWithExactly(settling.getCall(3), "6.bob");
      sinon.assert.calledOnceWithExactly(catchingUp, {settling: null});
      assert.equal(IdentityTracker.tag, "6.bob");
    });

    it("gives up after the extra ask when it answers the tag the tracker holds", async () => {
      answer("5.ann");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("6.bob");
      await first;

      sinon.assert.callCount(settling, 4);
      sinon.assert.notCalled(catchingUp);
    });

    it("runs again for a tag heard during a run that ended on another tag", async () => {
      answer("5.ann", "6.bob", "7.cid");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("7.cid");
      await first;

      sinon.assert.calledThrice(settling);
      sinon.assert.calledTwice(catchingUp);
      assert.equal(IdentityTracker.tag, "7.cid");
    });

    it("runs again for a tag heard before an older one that the run ended on", async () => {
      answer("5.ann", "6.bob", "7.cid");

      const first = IdentityBroadcast.receive("6.bob");
      await IdentityBroadcast.receive("7.cid");
      await IdentityBroadcast.receive("6.bob");
      await first;

      sinon.assert.calledThrice(settling);
      sinon.assert.calledTwice(catchingUp);
      assert.equal(IdentityTracker.tag, "7.cid");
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
