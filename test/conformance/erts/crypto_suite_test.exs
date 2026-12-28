defmodule Hologram.Conformance.ERTS.CryptoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "crypto_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "crypto_SUITE"}, tmp_dir,
      # random_lists compares checksums of random lists 2,700 times, which takes about 15 seconds,
      # over the default limit.
      case_timeout: 50_000
    )
  end
end
