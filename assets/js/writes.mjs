/* eslint-disable hologram/no-term-field-access -- fetch responses, not terms */
"use strict";

import App from "./app.mjs";
import Client from "./client.mjs";
import Config from "./config.mjs";
import Hologram from "./hologram.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Replica from "./replica.mjs";
import Serializer from "./serializer.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// The client side of the write endpoint: the envelope a batch of writes ships as, and the
// request that carries it to the server and reads back its answer.
export default class Writes {
  // The envelope a batch ships as. Plain JSON, the spelling a sync frame uses in reverse - the
  // client holds rows as the wire spells them, so what goes back is what came in.
  //
  // The identity is whichever pair this browser presents - the one it remembered from an earlier
  // page load, or the current page's when it remembers none. Both halves are the server's: it
  // mints them at an initial page render, and the token is its signed statement of whom the id
  // belongs to, which is what stops a stranger who learns an id from spending its sequence
  // numbers.
  //
  // A batch an earlier bundle queued goes out under the data model digest and the pair it was
  // queued under, which the caller hands in.
  static buildPayload(
    batch,
    {
      dataModelDigest = globalThis.Hologram.sync.dataModelDigest,
      replica = Replica.current(),
    } = {},
  ) {
    return {
      actor_key: batch.actorKey,
      answered_through: batch.answeredThrough,
      batch_id: batch.id,
      copy: batch.copy,
      data_model_digest: dataModelDigest,
      instance_id: App.instanceId,
      instance_token: App.instanceToken,
      replica_id: replica.id,
      replica_token: replica.token,
      seq: batch.seq,
      writes: batch.writes,
    };
  }

  // The envelope's JSON as bytes, since a browser adds a content type to a string and none to
  // bytes. The host's Plug.Parsers leaves a body without one unread, whatever it is configured with,
  // so the server's write endpoint reads it, with a limit of its own.
  static encodePayload(batch, origin) {
    return new TextEncoder().encode(
      Utils.stringifyWellFormed($.buildPayload(batch, origin)),
    );
  }

  // Answers what became of a batch sent to the server, in one of three shapes:
  //
  //   {status: "confirmed", overridden_values, replacement_values}
  //     - applied; overridden_values names the values that LOST and replacement_values the ones
  //       standing in their place, with the digest of the sync tokens their numbers were taken under
  //       as sync_tokens_digest, when it is known
  //   {status: "rejected", rejection_reason, rejection_write_index}
  //     - refused; rejection_reason is a serialized term
  //   {status: "failed", httpStatus}
  //     - no verdict at all, so the batch is still pending; a 403 also carries refusal (see below)
  //
  // A confirmation is handed back exactly as it arrived. Both of its maps are keyed by the
  // write's position as a string, and their values are wire spellings - the same shape a frame
  // carries - so nothing here has to know what a column holds in order to pass it on.
  //
  // A confirmed answer also carries `other_replica: true` when the server answered it from a record
  // of another replica, which is a batch resent after a switch of identity. Its rows are the
  // stream's to bring then (see Batches.settle).
  //
  // A 413 is answered as a rejection of the whole batch, with the reason :batch_too_large, since the
  // same bytes would be refused again on every resend. Its body is not read, since it can be a proxy's
  // (with a limit lower than the app's), and so a page of its own. The answer also carries
  // request_size, the bytes the request took, for the console line that says what a proxy has to let
  // through (see Batches.warnTooLarge), and the limit the server names on a 413 of its own:
  // server_limit, its batch limit, or memory_limit, how many bytes of memory decoding a batch may
  // take. Each is null when not named, and a proxy's 413 names neither.
  //
  // The third is not a rejection and must never be treated as one: a 403 says the CSRF token or the
  // identity was refused before the writes were read, and a network failure says nothing was read at
  // all. What the sender does about it is its own decision.
  //
  // A 403 carries what became of it as refusal (see Client.takeRefusal):
  //
  //   "resend"
  //     - the CSRF check refused the batch and it may go once more, as the tab is on the session the
  //       browser holds now, or its page holds another seal than the batch went with
  //   "reloading"
  //     - the browser moved to another user, and the page is reloading
  //   "failed"
  //     - any other, the refused identity among them
  //
  // The batch is never sent again from here: the recovery can take up to Config.reattachTimeoutMs,
  // and what the sender asks before a send, like whether this tab still sends the queue, can have
  // changed by then. Only a send with mayRecover recovers, so that the sender can keep a batch
  // refused each time from recovering each time. A stream whose expired receipts have it wait for the
  // sender (see Sse.connect) can be the one the recovery waits for, and both go on once that time is
  // over.
  //
  // The page reloads once the store holds what this tab wrote, or after a deadline (see
  // DataLayer.saved). It doesn't reload while the tab holds writes and has no store, whoever made
  // them, since the reload could lose them. The refusal is "failed" then.
  //
  // A 400 is different again - it means this client built a malformed envelope, which is a bug in
  // the framework rather than an answer about the writes, so it is raised loudly.
  //
  // The deadline is not politeness either: a request that connects and then goes quiet never
  // settles, and the sender loop holds its guard until it does - so one dead connection would stop
  // the queue for the life of the page rather than for one send. Aborting makes it an ordinary
  // no-verdict answer, which the loop already keeps pending and tries again. A big body gets longer,
  // since it can't be told from a dead connection while it uploads. It covers the answer and not the
  // recovery from a refusal, which has a limit of its own.
  //
  // The origin is {dataModelDigest, replica}, each half defaulting to the one in use (see
  // buildPayload).
  static async send(batch, origin, {mayRecover = false} = {}) {
    const body = $.encodePayload(batch, origin);
    const controller = new AbortController();

    // Read when sent, so that a refusal is recovered from only while the tab still holds it.
    const sentToken = globalThis.Hologram.csrfToken;

    const headers = {
      "X-Csrf-Token": sentToken,
    };

    // The user the page on screen acts for, which a refusal by the CSRF check is answered by.
    const sentSeal = globalThis.Hologram.pageUserSeal;

    if (sentSeal) {
      headers["X-Hologram-User-Seal"] = sentSeal;
    }

    const opts = {
      method: "POST",
      headers,
      body,
      signal: controller.signal,
    };

    const uploadTimeoutMs = Math.ceil(
      (body.byteLength / Config.writeUploadBytesPerSecond) * 1_000,
    );

    const deadline = setTimeout(
      () => controller.abort(),
      Config.writeTimeoutMs + uploadTimeoutMs,
    );

    // Checked once the answer is taken in, whatever came of it.
    let identity = null;

    // Cleared only once the answer is READ, not once the response arrives - a body that never
    // streams is the same silence as a request that never answers.
    try {
      const response = await fetch("/hologram/write", opts);

      // Takes in the identity itself, before it recovers.
      if (response.status === 403) {
        clearTimeout(deadline);

        const refusal = await Client.takeRefusal(
          response,
          sentToken,
          mayRecover,
          sentSeal,
          () => !Hologram.dataLayer?.holdsWritesWithNoStore(),
        );

        return {httpStatus: 403, refusal, status: "failed"};
      }

      // A tab that only saves sends no command, and while its stream serves the previous user, the
      // server answers each of its saves with a conflict: this reply is where the tab learns of the
      // identity.
      identity = Client.observeIdentity(response);

      if (response.status === 400) {
        throw new HologramRuntimeError(
          `write failed: ${await response.text()}`,
        );
      }

      if (response.status === 413) {
        return {
          memory_limit: $.#limitFromHeader(
            response,
            "hologram-write-batch-memory-limit",
          ),
          rejection_reason: Serializer.serialize(Type.atom("batch_too_large")),
          rejection_write_index: null,
          request_size: body.byteLength,
          server_limit: $.#limitFromHeader(
            response,
            "hologram-write-batch-limit",
          ),
          status: "rejected",
        };
      }

      if (!response.ok) {
        return {httpStatus: response.status, status: "failed"};
      }

      // Answered exactly as the server spelled it, the serialized reason of its refusal included.
      // Reading that term is the queue's, at the one place a reason is ever looked at - which is
      // what leaves this answer a plain JSON value, and so something a browser can hand from one
      // tab to another the way it hands a frame.
      return await response.json();
    } finally {
      clearTimeout(deadline);

      if (identity !== null) {
        Client.catchUpIdentity(identity);
      }
    }
  }

  // Null when the response has no such header.
  static #limitFromHeader(response, name) {
    const limit = Number.parseInt(response.headers.get(name), 10);

    return Number.isNaN(limit) ? null : limit;
  }
}

const $ = Writes;
