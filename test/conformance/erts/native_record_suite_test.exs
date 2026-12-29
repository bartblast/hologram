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
          {"wait for a message, which a case can't do until it runs in its own process (#2996)",
           [:create, :messages]},
          {"starts another node, which the client can't do", [:dist]}
        ]
      )
    end
  end
end
