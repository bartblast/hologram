defmodule Hologram.Conformance.Elixir.BaseTest do
  use Hologram.Test.StdlibCase, async: false

  test "base_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "base_test"}, tmp_dir,
      # "test encode then decode is identity, and valid? agrees with decode" takes longer than the
      # default limit.
      case_timeout: 50_000
    )
  end
end
