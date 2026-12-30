defmodule Hologram.Conformance.OTP.DigraphUtilsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "digraph_utils_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "digraph_utils_SUITE"}, tmp_dir,
      called: [:digraph_utils],
      failing:
        [
          {"expects the vertices in the order the BEAM's own hash gives the keys of a set table",
           [:traversals]}
        ] ++
          before_otp(29, [
            {"expects preorder/1 and postorder/1 to give every vertex, but before OTP 29 they can " <>
               "miss one with an edge to itself, depending on the order of the keys of a set " <>
               "table, which on the BEAM comes from its own hash", [:simple]}
          ])
    )
  end
end
