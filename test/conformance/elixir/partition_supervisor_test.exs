defmodule Hologram.Conformance.Elixir.PartitionSupervisorTest do
  use Hologram.Test.StdlibCase, async: false

  test "partition_supervisor_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "partition_supervisor_test"}, tmp_dir,
      # PartitionSupervisor, Registry: a name given as a via tuple is looked up through the module
      # in the tuple.
      called: [PartitionSupervisor, Registry]
    )
  end
end
