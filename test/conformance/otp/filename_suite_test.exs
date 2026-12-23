defmodule Hologram.Conformance.OTP.FilenameSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "filename_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "filename_SUITE"}, tmp_dir,
      failing: [
        {"changes the working directory, which the client doesn't have (#1532)",
         [:absname, :absname_bin]},
        {"reads the home dir from the environment, which is empty on the client",
         [:t_basedir_xdg]}
      ]
    )
  end
end
