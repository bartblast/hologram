defmodule Hologram.Conformance.OTP.MsTransformSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "ms_transform_SUITE", %{tmp_dir: tmp_dir} do
    # The app of dbg, whose fun2ms/1 the suite calls. Mix leaves it out of the code path.
    Mix.ensure_application!(:runtime_tools)

    assert_suite_passes({:otp, "ms_transform_SUITE"}, tmp_dir,
      called: [:dbg, :ms_transform],
      failing: [
        {"write a file, which the client can't do yet (#1532), and past that compile it, and the " <>
           "client doesn't have the compiler",
         [:no_warnings, :otp_16824, :unused_record, :warnings]},
        {"write a file, which the client can't do yet (#1532), and past that compile it, and the " <>
           "client doesn't have the compiler, and load the module's code, which it can't do yet " <>
           "either (#2318)",
         [
           :action_function,
           :andalso_orelse,
           :autoimported,
           :basic_dbg,
           :basic_ets,
           :binary_bifs,
           :bitsyntax,
           :eep37,
           :float_1_function,
           :map_expr_in_head,
           :map_exprs,
           :map_pattern,
           :multipass,
           :old_guards,
           :otp_14454,
           :record_defaults,
           :record_index,
           :records,
           :semicolon,
           :top_match
         ]}
      ]
    )
  end
end
