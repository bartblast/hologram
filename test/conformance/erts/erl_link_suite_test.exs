defmodule Hologram.Conformance.ERTS.ErlLinkSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_link_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "erl_link_SUITE"}, tmp_dir,
      # otp_17127_local_random waits 100 ms in each of its 100 rounds, which alone takes the default
      # limit.
      case_timeout: 60_000,
      failing: [
        {"starts another node, which the client can't do",
         [
           :busy_dist_port_link,
           :busy_dist_port_monitor,
           :dist_links,
           :dist_process_monitors,
           :monitor_nodes,
           :otp_17127_dist_link_with_simultaneous_link_unlink,
           :otp_17127_dist_random,
           :otp_5772_dist_link,
           :otp_5772_dist_monitor,
           :otp_7946
         ]}
      ],
      own_process: true
    )
  end
end
