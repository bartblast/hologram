defmodule Hologram.ExJsConsistency.Erlang.InetConfigTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/inet_config_test.mjs
  Always update both together.
  """

  # Not async, since the server's version sets how the whole VM looks up host names.
  use Hologram.Test.BasicCase, async: false

  @moduletag :consistency

  setup do
    lookup = :inet_db.res_option(:lookup)
    on_exit(fn -> :inet_db.set_lookup(lookup) end)
  end

  describe "do_load_resolv/2" do
    # The client-only test has no counterpart here:
    # "returns ok for long names, with no files to read" (the server would load the resolver files of
    #   the machine into the VM)

    test "returns ok" do
      assert :inet_config.do_load_resolv({:unix, :linux}, :shortnames) == :ok
    end
  end
end
