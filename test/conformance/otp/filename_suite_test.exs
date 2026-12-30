defmodule Hologram.Conformance.OTP.FilenameSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "filename_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "filename_SUITE"}, tmp_dir,
      failing: [
        {"change the current directory, which a case can't do until it runs in its own process " <>
           "(#2996), and past that need a /usr directory, which the browser doesn't have",
         [:absname, :absname_bin]},
        {"reads the home dir from the environment, which is empty on the client",
         [:t_basedir_xdg]}
      ]
    )
  end
end
