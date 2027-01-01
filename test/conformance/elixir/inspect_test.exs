defmodule Hologram.Conformance.Elixir.InspectTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test outdated functions",
       :"test passing a non-list to the :only option",
       :"test struct missing fields in the :except option",
       :"test struct missing fields in the :only option"
     ]}
  ]

  # The test file of Elixir 1.19 doesn't have this test, and it skips itself before OTP 29.
  @failing_since_1_20_on_otp_29 [
    {"opens a file (#3184) to write it (#3180), which the client can't do yet, and past that " <>
       "runs a command, which needs a port, and the client has none, and loads a BEAM file, " <>
       "which it can't do yet either (#3297)", [{Inspect.NativeRecordTest, :"test basic"}]}
  ]

  test "inspect_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "inspect_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", from_otp(29, @failing_since_1_20_on_otp_29))
    )
  end
end
