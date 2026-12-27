defmodule Hologram.Conformance.ERTS.ListBifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "list_bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "list_bif_SUITE"}, tmp_dir,
      # t_list_to_integer converts 3,000,000 digits three times, which can take longer
      # than the default limit.
      case_timeout: 50_000,
      failing: [
        {"needs a port, and the client has none", [:t_list_to_port]},
        {"starts another node, which the client can't do", [:t_list_to_ext_pidportref]}
      ]
    )
  end
end
