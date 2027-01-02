"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
} from "../../../support/helpers.mjs";

import AssetPathRegistry from "../../../../../assets/js/asset_path_registry.mjs";
import * as Elixir_Hologram_Router_Helpers from "../../../../../assets/js/elixir/hologram/router/helpers.mjs";
import Type from "../../../../../assets/js/type.mjs";

defineRuntimeGlobals();

const assetManifest = {
  "test_dir_1/test_dir_2/test_file_1.css":
    "/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css",
  "test_dir_1/test_dir_2/test_file_2.css":
    "/test_dir_1/test_dir_2/test_file_2-d41d8cd98f00b204e9800998ecf8427e.css",
};

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/hologram/router/helpers_test.exs
// Always update both together.

describe("Elixir_Hologram_Router_Helpers", () => {
  beforeEach(() => {
    AssetPathRegistry.populate(assetManifest);
  });

  describe("asset_path/1", () => {
    const asset_path = Elixir_Hologram_Router_Helpers["asset_path/1"];

    it("asset exists", () => {
      const result = asset_path(
        Type.bitstring("test_dir_1/test_dir_2/test_file_1.css"),
      );

      assert.deepStrictEqual(
        result,
        Type.bitstring(
          "/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css",
        ),
      );
    });

    it("asset doesn't exist", () => {
      assertBoxedError(
        () => asset_path(Type.bitstring("invalid_file.css")),
        "Hologram.AssetNotFoundError",
        'there is no such asset: "invalid_file.css"',
      );
    });
  });
});
