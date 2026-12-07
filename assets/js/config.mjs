"use strict";

export default class Config {
  static clientFetchTimeoutMs = 3000;
  static fetchPageTimeoutMs = 3000;

  // How many bytes the JSON of a batch's writes may take. A write that would take the batch over it
  // is refused in the action that makes it.
  // IMPORTANT: @max_batch_size in Hologram.WriteBatch.Body is the hand-ported twin, pinned on both
  // tiers - always update both together ("max_batch_size/0" in
  // test/elixir/hologram/write_batch/body_test.exs, "maxBatchSize" in test/javascript/config_test.mjs).
  static maxBatchSize = 8_000_000;

  // How long a mutation POST may go unanswered before the client gives up on it, on top of the time
  // its body gets to upload (see mutationUploadBytesPerSecond). Policy rather than a measured bound:
  // giving up early costs one resend, which the batch's id makes idempotent, and giving up late
  // costs a wait nobody sees, since the rows are on screen and the next action's close tries again.
  // So it is set where "the connection is gone" is the only remaining reading, not where "this is
  // slow" is.
  static mutationTimeoutMs = 30_000;

  // The slowest upload a mutation POST waits for, so a big batch on a slow connection goes through
  // instead of being given up on and resent forever. The server's own floor is about 1,000 (see
  // Hologram.WriteBatch.Body), and this one is above it since a lower number makes a dead connection
  // hold the queue longer (33 minutes for 8 MB at this one).
  static mutationUploadBytesPerSecond = 4_000;
}
