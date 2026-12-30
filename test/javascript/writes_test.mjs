"use strict";

import {assert, sinon, waitForEventLoop} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import Batches from "../../assets/js/batches.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import Config from "../../assets/js/config.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import Durability from "../../assets/js/durability.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Replica from "../../assets/js/replica.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Type from "../../assets/js/type.mjs";
import Writes from "../../assets/js/writes.mjs";

describe("Writes", () => {
  describe("send()", () => {
    let fetchStub, originalHologram, originalInstanceId, originalInstanceToken;

    const batch = {
      actorKey: "i42",
      answeredThrough: 6,
      copy: "cursor-1",
      id: "4fXPgrMlrHtYA9xPEmAuCe",
      seq: 7,
      writes: [
        {
          entity_id: "02wLIRxqmq3AUo6vl2OW37",
          entity_type: "MyApp.Task",
          new_data: {title: "alpha"},
          op: "create",
          stamp: 1_756_100_000_123_000,
        },
      ],
    };

    const sentBody = () =>
      new TextDecoder().decode(fetchStub.firstCall.args[1].body);

    // The body's upload time included.
    const deadlineFor = (sentBatch) => {
      const size = Writes.encodePayload(sentBatch).length;

      return Config.writeTimeoutMs + Math.ceil(size / 4);
    };

    const hanging = () =>
      (fetchStub = sinon.stub(globalThis, "fetch").callsFake(
        (_url, opts) =>
          new Promise((_resolve, reject) => {
            opts.signal.addEventListener("abort", () =>
              reject(opts.signal.reason),
            );
          }),
      ));

    const responding = (body, status = 200, identityTag = null) =>
      (fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers(
          identityTag ? {"hologram-identity-tag": identityTag} : {},
        ),
        json: async () => body,
        ok: status >= 200 && status < 300,
        status,
        text: async () => (typeof body === "string" ? body : ""),
      }));

    beforeEach(() => {
      originalHologram = globalThis.Hologram;

      globalThis.Hologram = {
        csrfToken: "test-csrf-token-123",
        sync: {dataModelDigest: "test-data-model-digest"},
      };

      Replica.adopt({id: "test-replica-id", token: "test-replica-token"});

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";
    });

    afterEach(() => {
      sinon.restore();
      globalThis.Hologram = originalHologram;
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      Replica.reset();
    });

    it("posts the batch to the write endpoint", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch);

      assert.equal(fetchStub.firstCall.args[0], "/hologram/write");
      assert.equal(fetchStub.firstCall.args[1].method, "POST");

      assert.deepStrictEqual(fetchStub.firstCall.args[1].headers, {
        "X-Csrf-Token": "test-csrf-token-123",
      });
    });

    it("sends the seal of the user the page acts for", async () => {
      globalThis.Hologram.pageUserSeal = "seal-1";
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch);

      assert.deepStrictEqual(fetchStub.firstCall.args[1].headers, {
        "X-Csrf-Token": "test-csrf-token-123",
        "X-Hologram-User-Seal": "seal-1",
      });
    });

    // A string body would go out as text/plain, which the host's Plug.Parsers could refuse.
    it("sends the body as bytes", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send({...batch, writes: [{new_data: {title: "zażółć"}}]});

      assert.instanceOf(fetchStub.firstCall.args[1].body, Uint8Array);

      assert.deepStrictEqual(JSON.parse(sentBody()).writes, [
        {new_data: {title: "zażółć"}},
      ]);
    });

    // The identity is whatever pair the browser is presenting - the page's on a first visit, the
    // one it remembered on every visit after that - and this client invents neither half of it.
    it("sends the envelope the endpoint parses", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch);

      assert.deepStrictEqual(JSON.parse(sentBody()), {
        actor_key: "i42",
        answered_through: 6,
        batch_id: "4fXPgrMlrHtYA9xPEmAuCe",
        copy: "cursor-1",
        data_model_digest: "test-data-model-digest",
        instance_id: "test-instance-id",
        instance_token: "test-instance-token",
        replica_id: "test-replica-id",
        replica_token: "test-replica-token",
        seq: 7,
        writes: batch.writes,
      });
    });

    it("sends a batch under the given data model digest and pair", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch, {
        dataModelDigest: "old-data-model-digest",
        replica: {id: "old-replica-id", token: "old-replica-token"},
      });

      const body = JSON.parse(sentBody());

      assert.equal(body.data_model_digest, "old-data-model-digest");
      assert.equal(body.replica_id, "old-replica-id");
      assert.equal(body.replica_token, "old-replica-token");
      assert.equal(body.batch_id, batch.id);
      assert.equal(body.seq, 7);
      assert.deepStrictEqual(body.writes, batch.writes);
    });

    it("sends under the pair in use when given only a data model digest", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch, {dataModelDigest: "old-data-model-digest"});

      const body = JSON.parse(sentBody());

      assert.equal(body.data_model_digest, "old-data-model-digest");
      assert.equal(body.replica_id, "test-replica-id");
      assert.equal(body.replica_token, "test-replica-token");
    });

    it("sends under the current data model digest when given only a pair", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send(batch, {
        replica: {id: "old-replica-id", token: "old-replica-token"},
      });

      const body = JSON.parse(sentBody());

      assert.equal(body.data_model_digest, "test-data-model-digest");
      assert.equal(body.replica_id, "old-replica-id");
      assert.equal(body.replica_token, "old-replica-token");
    });

    // The server applies a batch as the session's user, so it has to know whose this one is.
    it("names a visitor's batch as nobody's", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send({...batch, actorKey: null});

      const body = JSON.parse(sentBody());

      assert.property(body, "actor_key");
      assert.isNull(body.actor_key);
    });

    it("sends a batch made against no copy with a null copy", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send({...batch, copy: null});

      const body = JSON.parse(sentBody());

      assert.property(body, "copy");
      assert.isNull(body.copy);
    });

    it("sends a big integer as its digits", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send({
        ...batch,
        writes: [
          {
            attribute_ops: {m: {increment: -9007199254740993n}},
            new_data: {n: 9007199254740993n},
          },
        ],
      });

      assert.deepStrictEqual(JSON.parse(sentBody()).writes, [
        {
          attribute_ops: {m: {increment: "-9007199254740993"}},
          new_data: {n: "9007199254740993"},
        },
      ]);
    });

    // A batch queued before the browser mended these holds the surrogate as it was typed, and the
    // server's JSON parser would refuse the whole body for it.
    it("sends a lone surrogate as U+FFFD", async () => {
      responding({overridden_values: {}, status: "confirmed"});

      await Writes.send({
        ...batch,
        writes: [{new_data: {title: "a\uD800b"}}],
      });

      const body = sentBody();

      assert.notInclude(body.toLowerCase(), "\\ud800");

      assert.deepStrictEqual(JSON.parse(body).writes, [
        {new_data: {title: "a\uFFFDb"}},
      ]);
    });

    // Both halves of a confirmation reach the caller: what this client's write lost, and the value
    // standing in its place with the revision it carries. The second is what lets a losing write
    // give way to the winner as the answer lands, rather than to whatever the row held before
    // either of them - which is a value nobody wrote.
    it("answers a confirmation with what lost and what stands", async () => {
      responding({
        overridden_values: {0: {title: "Standup"}},
        replacement_values: {
          0: {title: "Retro", $revisions: {title: 1_756_100_000_123_004}},
        },
        status: "confirmed",
      });

      assert.deepStrictEqual(await Writes.send(batch), {
        overridden_values: {0: {title: "Standup"}},
        replacement_values: {
          0: {title: "Retro", $revisions: {title: 1_756_100_000_123_004}},
        },
        status: "confirmed",
      });
    });

    it("answers a confirmation that lost nothing with both halves empty", async () => {
      responding({
        overridden_values: {},
        replacement_values: {},
        status: "confirmed",
      });

      assert.deepStrictEqual(await Writes.send(batch), {
        overridden_values: {},
        replacement_values: {},
        status: "confirmed",
      });
    });

    // The reason travels as an encoded client term, because it carries regexes, ranges and
    // exception structs - and it is handed on exactly as it arrived, so what this answers stays a
    // plain JSON value. Reading the term is the queue's, at the one place it is looked at.
    it("answers a rejection as the server spelled it", async () => {
      responding({
        rejection_reason: 'Type.atom("unknown_data_model")',
        rejection_write_index: null,
        status: "rejected",
      });

      assert.deepStrictEqual(await Writes.send(batch), {
        rejection_reason: 'Type.atom("unknown_data_model")',
        rejection_write_index: null,
        status: "rejected",
      });
    });

    it("names the write a rejection refused", async () => {
      responding({
        rejection_reason: 'Type.atom("entity_not_found")',
        rejection_write_index: 2,
        status: "rejected",
      });

      assert.equal((await Writes.send(batch)).rejection_write_index, 2);
    });

    // A 403 says the identity was refused before the writes were read, so it is not a verdict
    // about them - the batch is still pending, and what to do about it is the sender's call.
    it("answers a failure for a status carrying no verdict", async () => {
      responding({}, 403);

      assert.deepStrictEqual(await Writes.send(batch), {
        httpStatus: 403,
        refusal: "failed",
        status: "failed",
      });
    });

    it("answers a failure for a server error", async () => {
      responding({}, 500);

      assert.deepStrictEqual(await Writes.send(batch), {
        httpStatus: 500,
        status: "failed",
      });
    });

    // The same bytes would be refused again on every resend, so it is final. A proxy answers it with
    // a page of its own, so nothing in the body is an answer. The size is the request's, for the
    // console line.
    it("answers a rejection of the whole batch for a 413 with the request's size, reading no body", async () => {
      responding("<html>413 Request Entity Too Large</html>", 413);

      const response = await globalThis.fetch();

      response.json = sinon.spy();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      response.text = sinon.spy();

      assert.deepStrictEqual(await Writes.send(batch), {
        memory_limit: null,
        rejection_reason: Serializer.serialize(Type.atom("batch_too_large")),
        rejection_write_index: null,
        request_size: Writes.encodePayload(batch).byteLength,
        server_limit: null,
        status: "rejected",
      });

      sinon.assert.notCalled(response.json);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      sinon.assert.notCalled(response.text);
    });

    // The server's own 413 names its batch limit, a proxy's doesn't.
    it("answers a 413 with the batch limit the server names", async () => {
      responding({}, 413);

      const response = await globalThis.fetch();
      response.headers.set("hologram-write-batch-limit", "984576");

      const answer = await Writes.send(batch);

      assert.equal(answer.server_limit, 984_576);
      assert.isNull(answer.memory_limit);
    });

    it("answers a 413 with the memory limit the server names", async () => {
      responding({}, 413);

      const response = await globalThis.fetch();
      response.headers.set("hologram-write-batch-memory-limit", "128000000");

      const answer = await Writes.send(batch);

      assert.equal(answer.memory_limit, 128_000_000);
      assert.isNull(answer.server_limit);

      assert.equal(
        answer.rejection_reason,
        Serializer.serialize(Type.atom("batch_too_large")),
      );
    });

    it("clears the deadline once the answer is read", async () => {
      const timers = sinon.useFakeTimers();

      let signal;

      sinon.stub(globalThis, "fetch").callsFake((_url, opts) => {
        signal = opts.signal;

        return Promise.resolve({
          headers: new Headers(),
          json: async () => ({overridden_values: {}, status: "confirmed"}),
          ok: true,
          status: 200,
        });
      });

      await Writes.send(batch);
      await timers.tickAsync(deadlineFor(batch));

      assert.isFalse(signal.aborted);
    });

    // A malformed envelope is this client's own bug, not an answer about the writes.
    it("raises for an envelope the endpoint could not parse", async () => {
      responding("seq must be a non-negative integer", 400);

      let errorThrown = false;

      try {
        await Writes.send(batch);
      } catch (error) {
        errorThrown = true;
        assert.instanceOf(error, HologramRuntimeError);

        assert.equal(
          error.message,
          "write failed: seq must be a non-negative integer",
        );
      }

      assert.isTrue(errorThrown, "Expected HologramRuntimeError to be thrown");
    });

    // A tab that only saves sends no command, and a stream that missed the change answers each of
    // its saves with a conflict.
    describe("checking the stream against the identity", () => {
      let catchingUp, originalDataLayer;

      beforeEach(() => {
        IdentityTracker.init("1.tag-1");

        originalDataLayer = Hologram.dataLayer;
        catchingUp = sinon.spy();

        Hologram.dataLayer = {catchUpIdentity: catchingUp};
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;

        IdentityTracker.documentPeriod = null;
        IdentityTracker.period = null;
        IdentityTracker.periods = new Set();
        IdentityTracker.tag = null;
      });

      it("checks after taking in the reply's tag", async () => {
        let tagSeen;

        Hologram.dataLayer = {
          catchUpIdentity: () => (tagSeen = IdentityTracker.tag),
        };

        responding(
          {overridden_values: {}, status: "confirmed"},
          200,
          "2.tag-2",
        );

        await Writes.send(batch);

        assert.equal(tagSeen, "2.tag-2");
      });

      it("checks on a conflict", async () => {
        responding({}, 409, "2.tag-2");

        assert.deepStrictEqual(await Writes.send(batch), {
          httpStatus: 409,
          status: "failed",
        });

        sinon.assert.calledOnce(catchingUp);
      });

      it("checks on a 413, taking in the tag the server's carries", async () => {
        responding({}, 413, "2.tag-2");

        assert.equal((await Writes.send(batch)).status, "rejected");

        assert.equal(IdentityTracker.tag, "2.tag-2");
        sinon.assert.calledOnce(catchingUp);
      });

      // A proxy's 413 names no identity.
      it("keeps the identity it knows on a 413 with no tag", async () => {
        responding({}, 413);

        assert.equal((await Writes.send(batch)).status, "rejected");

        assert.equal(IdentityTracker.tag, "1.tag-1");
      });

      it("checks on an envelope the endpoint could not parse", async () => {
        responding("seq must be a non-negative integer", 400, "2.tag-2");

        let thrownError = null;

        try {
          await Writes.send(batch);
        } catch (error) {
          thrownError = error;
        }

        assert.instanceOf(thrownError, HologramRuntimeError);
        sinon.assert.calledOnce(catchingUp);
      });

      // The server's answer can move the identity the client knows.
      it("checks a reply no newer than what the client knows once the server has answered", async () => {
        IdentityTracker.observe("3.tag-3");

        let answer;

        sinon
          .stub(Client, "settleIdentity")
          .returns(new Promise((resolve) => (answer = resolve)));

        responding({}, 409, "2.tag-2");

        await Writes.send(batch);

        sinon.assert.notCalled(catchingUp);

        answer();
        await Promise.resolve();

        sinon.assert.calledOnce(catchingUp);
      });

      it("checks nothing when no reply came", async () => {
        sinon.stub(globalThis, "fetch").rejects(new Error("offline"));

        try {
          await Writes.send(batch);
        } catch {
          // The failure reaches the caller.
        }

        sinon.assert.notCalled(catchingUp);
      });
    });

    describe("a refusal by the CSRF check", () => {
      let originalDataLayer, reattachStub, reloadStub;

      const refusing = (headers = {}) =>
        (fetchStub = sinon
          .stub(globalThis, "fetch")
          .callsFake(async () => new Response(null, {headers, status: 403})));

      const answered = (refusal) => ({
        httpStatus: 403,
        refusal,
        status: "failed",
      });

      beforeEach(() => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        originalDataLayer = Hologram.dataLayer;

        Hologram.dataLayer = {
          catchUpIdentity: sinon.spy(),
          holdsWritesWithNoStore: sinon.stub().returns(false),
          saved: sinon.stub().resolves(),
        };

        reattachStub = sinon.stub(Sse, "reattach").resolves(true);
        reloadStub = sinon.stub(BrowserLocation, "reload");
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;

        IdentityTracker.documentPeriod = null;
        IdentityTracker.period = null;
        IdentityTracker.periods = new Set();
        IdentityTracker.tag = null;
      });

      it("takes the session's token and answers resend, sending nothing again itself", async () => {
        refusing({"hologram-csrf-token": "token-2"});

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("resend"),
        );

        sinon.assert.calledOnce(reattachStub);
        sinon.assert.calledOnce(fetchStub);
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
        sinon.assert.notCalled(reloadStub);
      });

      it("answers failed without recovering when the send may not recover", async () => {
        refusing({"hologram-csrf-token": "token-2"});

        assert.deepStrictEqual(await Writes.send(batch), answered("failed"));

        sinon.assert.notCalled(reattachStub);
        assert.equal(globalThis.Hologram.csrfToken, "test-csrf-token-123");
      });

      it("answers failed for a refusal with no token to recover with", async () => {
        refusing();

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("failed"),
        );

        sinon.assert.notCalled(reattachStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("reloads the page and answers reloading when the browser moved to another user", async () => {
        refusing({"hologram-user-changed": "true"});

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("reloading"),
        );

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(reattachStub);
      });

      it("answers failed without reloading while the tab holds writes only in its memory", async () => {
        Hologram.dataLayer.holdsWritesWithNoStore.returns(true);
        refusing({"hologram-user-changed": "true"});

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("failed"),
        );

        sinon.assert.notCalled(reloadStub);
        sinon.assert.notCalled(reattachStub);
      });

      // One made while the request was out would be lost to the reload too.
      it("asks whether the tab holds such writes once the refusal is in", async () => {
        fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
          Hologram.dataLayer.holdsWritesWithNoStore.returns(true);

          return new Response(null, {
            headers: {"hologram-user-changed": "true"},
            status: 403,
          });
        });

        assert.deepStrictEqual(await Writes.send(batch), answered("failed"));

        sinon.assert.notCalled(reloadStub);
      });

      describe("in a tab with no store", () => {
        let sealed;

        // Refuses the batch once the given function ran, which stands for what happens while the
        // request is out.
        const refusingAfter = (happen) =>
          (fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
            happen();

            return new Response(null, {
              headers: {"hologram-user-changed": "true"},
              status: 403,
            });
          }));

        beforeEach(() => {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          sinon.stub(Durability, "mode").value("memory");
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          sinon.stub(LocalDatabase, "actorKey").value("u1");
          sinon.stub(SyncStream, "scheduleRender");

          Hologram.dataLayer.holdsUnsentWrites = DataLayer.holdsUnsentWrites;
          Hologram.dataLayer.holdsWritesWithNoStore =
            DataLayer.holdsWritesWithNoStore;

          Batches.reset();
          Batches.open("todos");
          Batches.current().append(batch.writes[0]);
          sealed = Batches.close();
        });

        afterEach(() => Batches.reset());

        it("keeps the page for a batch put aside while its request was out", async () => {
          refusingAfter(() => Batches.releaseForeign("u2"));

          assert.deepStrictEqual(await Writes.send(sealed), answered("failed"));

          sinon.assert.notCalled(reloadStub);
        });

        it("keeps the page for a batch in the queue while the tab holds its writes", async () => {
          refusingAfter(() =>
            sinon.stub(SyncStream, "holdsWrites").returns(true),
          );

          assert.deepStrictEqual(await Writes.send(sealed), answered("failed"));

          sinon.assert.notCalled(reloadStub);
        });

        it("keeps the page for a batch the store fails to take while the page waits to reload", async () => {
          Hologram.dataLayer.saved = DataLayer.saved;

          let failFiling;

          sinon
            .stub(Durability, "fileBatch")
            .returns(new Promise((resolve) => (failFiling = resolve)));

          Batches.reset();
          Durability.mode = "indexeddb";
          Batches.open("todos");
          Batches.current().append(batch.writes[0]);
          const filing = Batches.close();

          refusingAfter(() => {});

          let settled = false;

          const sending = Writes.send(sealed).finally(() => {
            settled = true;
          });

          await waitForEventLoop();

          assert.isNull(filing.filed);
          assert.isFalse(settled);
          sinon.assert.notCalled(reloadStub);

          Durability.mode = "memory";
          failFiling(false);

          assert.deepStrictEqual(await sending, answered("failed"));
          assert.isFalse(filing.filed);
          sinon.assert.notCalled(reloadStub);
        });
      });

      it("reloads only once what the tab wrote is saved", async () => {
        let save;

        Hologram.dataLayer.saved.returns(
          new Promise((resolve) => (save = resolve)),
        );

        refusing({"hologram-user-changed": "true"});

        const sending = Writes.send(batch, {}, {mayRecover: true});
        await waitForEventLoop();

        sinon.assert.calledOnce(Hologram.dataLayer.saved);
        sinon.assert.notCalled(reloadStub);

        save();

        assert.deepStrictEqual(await sending, answered("reloading"));
        sinon.assert.calledOnce(reloadStub);
        sinon.assert.calledOnce(fetchStub);
      });

      it("answers failed without reloading when the store is lost while the page waits to reload", async () => {
        Hologram.dataLayer.saved.callsFake(async () => {
          Hologram.dataLayer.holdsWritesWithNoStore.returns(true);
        });

        refusing({"hologram-user-changed": "true"});

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("failed"),
        );

        sinon.assert.calledOnce(Hologram.dataLayer.saved);
        sinon.assert.notCalled(reloadStub);
      });

      it("answers resend without reloading when the page takes another seal while it waits to reload", async () => {
        Hologram.dataLayer.saved.callsFake(async () => {
          globalThis.Hologram.pageUserSeal = "seal-2";
        });

        refusing({"hologram-user-changed": "true"});

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("resend"),
        );

        sinon.assert.calledOnce(Hologram.dataLayer.saved);
        sinon.assert.notCalled(reloadStub);
        sinon.assert.notCalled(reattachStub);
      });

      it("answers resend without reloading when the page holds another seal than the batch went with", async () => {
        fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
          globalThis.Hologram.pageUserSeal = "seal-2";

          return new Response(null, {
            headers: {"hologram-user-changed": "true"},
            status: 403,
          });
        });

        assert.deepStrictEqual(
          await Writes.send(batch, {}, {mayRecover: true}),
          answered("resend"),
        );

        sinon.assert.notCalled(reloadStub);
        sinon.assert.notCalled(reattachStub);
      });

      it("takes in the refusal's identity once, before it recovers", async () => {
        IdentityTracker.init("1.tag-1");

        const observing = sinon.spy(Client, "observeIdentity");

        refusing({
          "hologram-csrf-token": "token-2",
          [IdentityTracker.HEADER]: "2.tag-2",
        });

        await Writes.send(batch, {}, {mayRecover: true});

        assert.equal(IdentityTracker.tag, "2.tag-2");
        sinon.assert.calledOnce(observing);
        sinon.assert.calledOnce(Hologram.dataLayer.catchUpIdentity);

        assert.isTrue(
          Hologram.dataLayer.catchUpIdentity.firstCall.calledBefore(
            reattachStub.firstCall,
          ),
        );
      });

      it("doesn't end the recovery at the request's deadline", async () => {
        const timers = sinon.useFakeTimers();

        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));
        refusing({"hologram-csrf-token": "token-2"});

        const sending = Writes.send(batch, {}, {mayRecover: true});

        await timers.tickAsync(deadlineFor(batch));

        assert.isFalse(fetchStub.firstCall.args[1].signal.aborted);

        reattached(true);

        assert.deepStrictEqual(await sending, answered("resend"));
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
      });
    });

    it("lets a network failure through to the caller", async () => {
      sinon.stub(globalThis, "fetch").rejects(new Error("offline"));

      let errorThrown = false;

      try {
        await Writes.send(batch);
      } catch (error) {
        errorThrown = true;
        assert.equal(error.message, "offline");
      }

      assert.isTrue(errorThrown, "Expected the failure to reach the caller");
    });

    // Left to itself a request that connects and goes quiet never settles, and the sender loop
    // holds its guard until it does - so the queue would be stopped for the life of the page.
    it("gives up on a request that never answers", async () => {
      const timers = sinon.useFakeTimers();

      hanging();

      let errorThrown = false;

      const caught = Writes.send(batch).catch((error) => {
        errorThrown = true;

        return error;
      });

      await timers.tickAsync(deadlineFor(batch) - 1);

      assert.isFalse(
        errorThrown,
        "Expected the request to still be waited for",
      );

      await timers.tickAsync(1);

      assert.isTrue(errorThrown, "Expected the deadline to end the request");
      assert.equal((await caught).name, "AbortError");
    });

    // At 4,000 bytes a second, so 1 MB takes 250 s.
    it("gives a big body time to upload", async () => {
      const timers = sinon.useFakeTimers();

      hanging();

      const empty = {...batch, writes: [{new_data: {title: ""}}]};
      const envelopeSize = Writes.encodePayload(empty).length;
      const title = "a".repeat(1_000_000 - envelopeSize);

      Writes.send({...batch, writes: [{new_data: {title}}]}).catch(() => {});

      const {body, signal} = fetchStub.firstCall.args[1];

      assert.equal(body.length, 1_000_000);

      await timers.tickAsync(60_000);

      assert.isFalse(signal.aborted);

      await timers.tickAsync(219_999);

      assert.isFalse(signal.aborted);

      await timers.tickAsync(1);

      assert.isTrue(signal.aborted);
    });

    // A body that never streams is the same silence as a request that never answers, so the
    // deadline covers reading the answer and not just receiving the response.
    it("gives up on an answer whose body never arrives", async () => {
      const timers = sinon.useFakeTimers();

      let signal;

      sinon.stub(globalThis, "fetch").callsFake((_url, opts) => {
        signal = opts.signal;

        return Promise.resolve({
          headers: new Headers(),
          json: () => new Promise(() => {}),
          ok: true,
          status: 200,
        });
      });

      Writes.send(batch);

      await timers.tickAsync(deadlineFor(batch));

      assert.isTrue(signal.aborted);
    });
  });
});
