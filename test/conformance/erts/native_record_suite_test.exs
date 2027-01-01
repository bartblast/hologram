defmodule Hologram.Conformance.ERTS.NativeRecordSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # OTP 28 has no native records.
  if String.to_integer(System.otp_release()) >= 29 do
    test "native_record_SUITE", %{tmp_dir: tmp_dir} do
      assert_suite_passes({:erts, "native_record_SUITE"}, tmp_dir,
        failing: [
          {"asks for the BEAM's own definition of a record with " <>
             "erts_debug:get_internal_state/1, which the client doesn't have",
           [:external_term_format]},
          {"deletes a module that came with the page, and the client keeps those on " <>
             "purpose", [:create]},
          {"starts another node, which the client can't do", [:dist]}
        ]
      )
    end
  end
end
