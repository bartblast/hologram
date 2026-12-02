defmodule Hologram.Sync.RebuildTest do
  # The boot step reads the app env and caches in a persistent term, both shared by every test.
  use Hologram.Test.FixtureDatabaseCase, async: false

  import Hologram.Sync.Rebuild

  alias Hologram.Sync.Rebuild

  @seq_key {Rebuild, :seq}

  setup do
    seq = seq()
    on_exit(fn -> put_seq(seq) end)
  end

  defp boot(enabled) do
    put_app_env(:sync, rebuild_local_databases: enabled)

    at_boot()
  end

  describe "at_boot/0" do
    test "leaves no process running" do
      assert boot(false) == :ignore
    end

    test "starts no rebuild when the option is off" do
      boot(false)

      assert seq() == 0
    end

    test "starts a rebuild when the option is turned on" do
      boot(false)
      boot(true)

      assert seq() == 1
    end

    test "starts a rebuild when the first boot has the option on" do
      boot(true)

      assert seq() == 1
    end

    test "starts no other rebuild when the option stays on" do
      boot(true)
      boot(true)

      assert seq() == 1
    end

    test "keeps the number of the last rebuild when the option is turned off" do
      boot(true)
      boot(false)

      assert seq() == 1
    end

    test "starts another rebuild when the option is turned off and on again" do
      boot(true)
      boot(false)
      boot(true)

      assert seq() == 2
    end

    test "raises when the option isn't a boolean" do
      assert_raise ArgumentError, fn -> boot("true") end
    end
  end

  describe "enabled?/0" do
    test "answers the configured option" do
      put_app_env(:sync, rebuild_local_databases: true)
      assert enabled?()

      put_app_env(:sync, rebuild_local_databases: false)
      refute enabled?()
    end

    test "answers false when the option isn't configured" do
      sync = Application.get_env(:hologram, :sync)
      on_exit(fn -> Application.put_env(:hologram, :sync, sync) end)
      Application.put_env(:hologram, :sync, Keyword.delete(sync, :rebuild_local_databases))

      refute enabled?()
    end

    test "answers false when the option is nil" do
      put_app_env(:sync, rebuild_local_databases: nil)

      refute enabled?()
    end

    test "raises for anything but a boolean" do
      put_app_env(:sync, rebuild_local_databases: 1)

      expected_msg =
        "config :hologram, :sync, rebuild_local_databases: expects a boolean, got: 1"

      assert_raise ArgumentError, expected_msg, fn -> enabled?() end
    end
  end

  describe "put_seq/1" do
    test "caches the number seq/0 returns" do
      assert put_seq(7) == :ok
      assert seq() == 7
    end
  end

  describe "seq/0" do
    test "returns 0 before any boot" do
      :persistent_term.erase(@seq_key)

      assert seq() == 0
    end
  end
end
