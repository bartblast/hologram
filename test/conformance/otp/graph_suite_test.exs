defmodule Hologram.Conformance.OTP.GraphSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # OTP 28 has no graph module.
  if String.to_integer(System.otp_release()) >= 29 do
    test "graph_SUITE", %{tmp_dir: tmp_dir} do
      assert_suite_passes({:otp, "graph_SUITE"}, tmp_dir, [])
    end
  end
end
