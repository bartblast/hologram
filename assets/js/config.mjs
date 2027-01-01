"use strict";

export default class Config {
  // How many bytes a write request may take on the server on top of the JSON of its batch's writes,
  // for the ids, the token and the data model digest.
  // IMPORTANT: @envelope_size in Hologram.WriteBatch.Body is the hand-ported twin, pinned on both
  // tiers - always update both together ("envelope_size/0" in
  // test/elixir/hologram/write_batch/body_test.exs, "batchEnvelopeSize" in
  // test/javascript/config_test.mjs).
  static batchEnvelopeSize = 64_000;

  static clientFetchTimeoutMs = 3000;

  // How many items inspect prints when the runtime bundle carries no default of the server's Elixir
  // (see inspectLimit()): the default of the :limit option in Elixir 1.20.
  static defaultInspectLimit = 200;

  // The level the client logs at when the runtime bundle carries none (see logLevel()): the default of
  // the :level option of Elixir's Logger.
  static defaultLogLevel = "debug";

  static fetchPageTimeoutMs = 3000;

  // How many bytes the JSON of a batch's writes may take when the runtime bundle carries no limit of
  // the app's (see batchLimit()): the default of max_write_batch_size under :sync.
  // IMPORTANT: @default_max_write_batch_size in lib/hologram.ex is the hand-ported twin, pinned on
  // both tiers - always update both together ("max_write_batch_size/0" in
  // test/elixir/hologram_test.exs, "maxBatchSize" in test/javascript/config_test.mjs).
  static maxBatchSize = 8_000_000;

  // How long a tab recovering a request the CSRF check refused waits for its stream to open again
  // under the session the browser holds now (see Sse.reattach). Past it the request is sent anyway,
  // and fails as it would have with no recovery, so a stream that neither opens nor dies doesn't
  // hold the refused request, and every one refused after it, for good.
  static reattachTimeoutMs = 10_000;

  // How long a write POST may go unanswered before the client gives up on it, on top of the time
  // its body gets to upload (see writeUploadBytesPerSecond). Policy rather than a measured bound:
  // giving up early costs one resend, which the batch's id makes idempotent, and giving up late
  // costs a wait nobody sees, since the rows are on screen and the next action's close tries again.
  // So it is set where "the connection is gone" is the only remaining reading, not where "this is
  // slow" is.
  static writeTimeoutMs = 30_000;

  // The slowest upload a write POST waits for, so a big batch on a slow connection goes through
  // instead of being given up on and resent forever. The server's own floor is about 1,000 (see
  // Hologram.WriteBatch.Body), and this one is above it since a lower number makes a dead connection
  // hold the queue longer (33 minutes for 8 MB at this one).
  static writeUploadBytesPerSecond = 4_000;

  // How many bytes the JSON of a batch's writes may take, as the app set it with
  // max_write_batch_size under :sync, which the runtime bundle carries. A write that would take the
  // batch over it is refused in the action that makes it.
  static batchLimit() {
    return globalThis.Hologram.config?.maxBatchSize ?? Config.maxBatchSize;
  }

  // The default of inspect's :limit option in the Elixir the app was built with, which the runtime
  // bundle carries, as it depends on the Elixir version.
  static inspectLimit() {
    return (
      globalThis.Hologram.config?.inspectLimit ?? Config.defaultInspectLimit
    );
  }

  // The name of the level the client logs at, as the app set it with config :logger, level:, which the
  // runtime bundle carries.
  static logLevel() {
    return globalThis.Hologram.config?.logLevel ?? Config.defaultLogLevel;
  }
}
