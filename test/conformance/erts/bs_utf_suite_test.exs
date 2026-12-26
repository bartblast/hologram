defmodule Hologram.Conformance.ERTS.BsUtfSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_utf_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_utf_SUITE"}, tmp_dir,
      # utf16_illegal_sequences takes over half the default limit, so it can take longer than that
      # on a slow machine.
      case_timeout: 50_000,
      failing: [
        {"asks for the number of schedulers, which the client can't answer yet (#2312), and past " <>
           "that spawns processes, which it can't do yet either (#2304)",
         [:utf8_illegal_sequences]},
        {"reads a file, which the client can't do yet (#1532)", [:utf8_big_file]},
        {"spawns processes, which the client can't do yet (#2304)",
         [:utf16_roundtrip, :utf32_roundtrip]}
      ],
      not_run: [
        {"goes through all 1.1 million code points, which takes longer than a case may run",
         [:utf8_roundtrip]}
      ]
    )
  end
end
