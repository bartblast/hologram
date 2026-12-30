defmodule Hologram.Conformance.ERTS.EvilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "evil_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "evil_SUITE"}, tmp_dir,
      failing: [
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:heap_frag]}
      ]
    )
  end
end
