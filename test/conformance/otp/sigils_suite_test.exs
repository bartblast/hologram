defmodule Hologram.Conformance.OTP.SigilsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sigils_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sigils_SUITE"}, tmp_dir,
      failing: [
        {"expects an atom over 255 characters to be refused, which the client doesn't do yet (#2560)",
         [:scan_sigils]}
      ]
    )
  end
end
