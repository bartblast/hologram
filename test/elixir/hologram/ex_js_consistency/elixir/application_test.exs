defmodule Hologram.ExJsConsistency.Elixir.ApplicationTest do
  @moduledoc """
  No JavaScript test mirrors these tests, since the function is compiled from its BEAM file.
  Hologram.Compiler.Bytecode.DifferentialTest compares the compiled function with the BEAM.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "get_env/3" do
    test "returns value when app env is set" do
      Application.put_env(:my_app, :my_key, 42)

      assert Application.get_env(:my_app, :my_key, nil) == 42
    after
      Application.delete_env(:my_app, :my_key)
    end

    test "returns default when app is not set" do
      assert Application.get_env(:my_app_not_set, :my_key, :default) == :default
    end

    test "returns default when key is not set" do
      Application.put_env(:my_app, :other_key, 1)

      assert Application.get_env(:my_app, :nonexistent_key, :default) == :default
    after
      Application.delete_env(:my_app, :other_key)
    end

    test "returns the default time zone database of :elixir" do
      assert Application.get_env(:elixir, :time_zone_database, nil) ==
               Calendar.UTCOnlyTimeZoneDatabase
    end
  end
end
