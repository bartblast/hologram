defmodule Hologram.Conformance.OTP.DigraphSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "digraph_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "digraph_SUITE"}, tmp_dir,
      called: [:digraph],
      own_process: true
    )
  end
end
