defmodule Hologram.Conformance.Elixir.InspectTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
     [
       :"test Exception.message/1 with bad implementation",
       :"test custom_options",
       :"test exception",
       :"test exported regex",
       :"test map set",
       :"test public struct",
       :"test raise when trying to inspect with a bad implementation from inside another exception that is being raised",
       :"test regex",
       :"test safely inspect bad implementation",
       :"test safely inspect bad implementation disables colors",
       :"test struct with :except option",
       :"test struct with :except, :order, and :optional options",
       :"test struct with :only option",
       :"test struct with :optional set to :all",
       :"test struct with all fields in the :only option",
       :"test struct with both :only and :except options",
       :"test struct with both :order and :optional options",
       :"test struct with empty :only option",
       :"test struct without options",
       :"test unsafely inspect bad implementation"
     ]},
    {"the client's inspect ignores the syntax_colors option (#2972)",
     [
       {Inspect.AtomTest, :"test colors"},
       {Inspect.ListTest, :"test colors"},
       {Inspect.MapTest, :"test colors"},
       {Inspect.TupleTest, :"test colors"},
       :"test bitstring",
       :"test float colors",
       :"test integer colors",
       :"test keyword with colors",
       :"test limit with colors"
     ]},
    {"the client's inspect ignores inspect functions (#2972)",
     [
       :"test inspect_fun",
       :"test safely inspect missing implementation",
       :"test unsafely inspect missing implementation"
     ]},
    {"define a module, which waits for a message, and a case can't do that until it runs in " <>
       "its own process (#2996), and past that compile it, which the client can't do yet " <>
       "either (#2330)",
     [
       :"test outdated functions",
       :"test passing a non-list to the :only option",
       :"test struct missing fields in the :except option",
       :"test struct missing fields in the :only option"
     ]}
  ]

  # The test file of Elixir 1.19 doesn't have this test, and it skips itself before OTP 29.
  @failing_since_1_20_on_otp_29 [
    {"needs a temporary directory, and the client has no files yet (#1532), and past that " <>
       "writes a file, which it can't do yet either (#3180), runs a command, which needs a " <>
       "port, and the client has none, and loads a BEAM file, which it can't do yet either " <>
       "(#2330)", [{Inspect.NativeRecordTest, :"test basic"}]}
  ]

  test "inspect_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "inspect_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", from_otp(29, @failing_since_1_20_on_otp_29))
    )
  end
end
