defmodule Hologram.ExJsConsistency.Elixir.Hologram.Router.HelpersTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/hologram/router/helpers_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: false

  import Hologram.Router.Helpers
  import Hologram.Test.Stubs
  import Mox

  @moduletag :consistency

  use_module_stub :asset_path_registry

  setup :set_mox_global

  describe "asset_path/1" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
    end

    test "asset exists" do
      assert asset_path("test_dir_1/test_dir_2/test_file_1.css") ==
               "/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css"
    end

    test "asset doesn't exist" do
      assert_error Hologram.AssetNotFoundError,
                   ~s/there is no such asset: "invalid_file.css"/,
                   fn -> asset_path("invalid_file.css") end
    end
  end
end
