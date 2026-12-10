"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Config from "../../assets/js/config.mjs";

defineRuntimeGlobals();

describe("Config", () => {
  // IMPORTANT!
  // The same size is pinned by "envelope_size/0" in test/elixir/hologram/write_batch/body_test.exs.
  // Always update both together.
  it("batchEnvelopeSize", () => {
    assert.equal(Config.batchEnvelopeSize, 64_000);
  });

  // IMPORTANT!
  // The same limit is pinned by "max_batch_size/0" in test/elixir/hologram/write_batch/body_test.exs.
  // Always update both together.
  it("maxBatchSize", () => {
    assert.equal(Config.maxBatchSize, 8_000_000);
  });
});
