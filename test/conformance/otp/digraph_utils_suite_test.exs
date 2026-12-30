defmodule Hologram.Conformance.OTP.DigraphUtilsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "digraph_utils_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "digraph_utils_SUITE"}, tmp_dir,
      called: [:digraph_utils],
      failing: [
        {"expects the vertices in the order the BEAM's own hash gives the keys of a set table",
         [:traversals]}
      ],
      not_run:
        before_otp(29, [
          {"passes or fails depending on which atoms the page hashed before: preorder/1 and " <>
             "postorder/1 can miss a vertex with an edge to itself before OTP 29, depending on " <>
             "the order of the keys of a set table, and the client's hash of an atom depends on " <>
             "which atoms it hashed before", [:simple]}
        ])
    )
  end
end
