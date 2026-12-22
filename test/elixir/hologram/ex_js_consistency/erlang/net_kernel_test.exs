defmodule Hologram.ExJsConsistency.Erlang.NetKernelTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/net_kernel_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "dflag_unicode_io/1" do
    test "returns true for a PID of the own node" do
      assert :net_kernel.dflag_unicode_io(self()) == true
    end

    test "returns false for a PID of a node that isn't connected" do
      # NEW_PID_EXT with the node as a SMALL_ATOM_UTF8_EXT.
      pid =
        :erlang.binary_to_term(<<131, 88, 119, 15, "my_node@my_host", 1::32, 0::32, 1::32>>)

      assert node(pid) == :my_node@my_host
      assert :net_kernel.dflag_unicode_io(pid) == false
    end

    test "raises ArgumentError if the argument is not a PID" do
      for arg <- [:user, 1] do
        assert_error ArgumentError, "argument error", {:net_kernel, :dflag_unicode_io, [arg]}
      end
    end

    test "error frame carries args and no error_info" do
      arg = wrap_term(1)

      frame =
        try do
          :net_kernel.dflag_unicode_io(arg)
        rescue
          _error ->
            __STACKTRACE__
            |> wrap_term()
            |> hd()
        end

      assert frame == {:net_kernel, :dflag_unicode_io, [1], []}
    end
  end
end
