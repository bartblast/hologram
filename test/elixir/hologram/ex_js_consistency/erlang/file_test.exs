defmodule Hologram.ExJsConsistency.Erlang.FileTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/file_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "native_name_encoding/0" do
    test "returns utf8" do
      assert :file.native_name_encoding() == :utf8
    end
  end
end
