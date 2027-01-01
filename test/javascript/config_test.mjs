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

  describe("inspectLimit()", () => {
    let config;

    beforeEach(() => {
      config = globalThis.Hologram.config;
    });

    afterEach(() => {
      globalThis.Hologram.config = config;
    });

    it("the limit the runtime bundle carries", () => {
      globalThis.Hologram.config = {inspectLimit: 100};
      assert.equal(Config.inspectLimit(), 100);
    });

    it("without a limit in the client config", () => {
      globalThis.Hologram.config = {};
      assert.equal(Config.inspectLimit(), 200);
    });

    it("without the client config", () => {
      globalThis.Hologram.config = undefined;
      assert.equal(Config.inspectLimit(), 200);
    });
  });

  describe("logLevel()", () => {
    let config;

    beforeEach(() => {
      config = globalThis.Hologram.config;
    });

    afterEach(() => {
      globalThis.Hologram.config = config;
    });

    it("the level the runtime bundle carries", () => {
      globalThis.Hologram.config = {logLevel: "warning"};
      assert.equal(Config.logLevel(), "warning");
    });

    it("without a level in the client config", () => {
      globalThis.Hologram.config = {};
      assert.equal(Config.logLevel(), "debug");
    });

    it("without the client config", () => {
      globalThis.Hologram.config = undefined;
      assert.equal(Config.logLevel(), "debug");
    });
  });

  // IMPORTANT!
  // The same default is pinned by "max_write_batch_size/0" in test/elixir/hologram_test.exs.
  // Always update both together.
  it("maxBatchSize", () => {
    assert.equal(Config.maxBatchSize, 8_000_000);
  });
});
