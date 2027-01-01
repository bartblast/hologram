defmodule Hologram.Compiler.Bytecode.Differential.GlobalTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection
  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  @ported CompiledErlang.hand_ported_functions(
            :global,
            Path.join([Reflection.root_dir(), "assets", "js", "erlang"])
          )

  # No generated calls: they would take random locks on the name server of the test VM. Only the
  # functions of locks and sync/0,1, which has a test of its own. disconnect/0 and stop/0 would change
  # the VM, and info/0 gives the internal state of OTP's server, so OtpServersTest covers those.
  #
  # Each call has a resource ID of its own, since the client runs them all in one process. The BEAM's
  # node is another node on the client, so the node lists here don't name it, and only set_lock/1,
  # del_lock/1 and trans/2 take a lock at the own node. Their errors for an invalid ID hold the own
  # node, so they can't be compared. The consistency tests cover the locks at the own node, and
  # OtpServersTest what other processes see of them.
  test "locks of :global", %{tmp_dir: tmp_dir} do
    nodes = [:my_node@my_host]
    fun = MadeFun.build(0, {{:value, :my_result}})

    raising_funs =
      for class <- [:error, :exit, :throw], do: {class, MadeFun.build(0, {{:raise, class}})}

    args = %{
      {:del_lock, 1} => [[id(1)]],
      {:del_lock, 2} => [
        [id(2), []],
        [id(3), nodes],
        [id(4), [1]],
        [id(5), :abc],
        [:abc, nodes]
      ],
      {:set_lock, 1} => [[id(6)], [{{__MODULE__, 1.0}, [1]}]],
      {:set_lock, 2} => [
        [id(7), []],
        [id(8), nodes],
        [id(9), [1]],
        [id(10), :abc],
        [:abc, nodes]
      ],
      {:set_lock, 3} => [
        [id(11), [], 0],
        [id(12), nodes, 0],
        [id(13), nodes, 3],
        [id(14), nodes, :infinity],
        [id(15), nodes, -1],
        [id(16), nodes, :abc],
        [:abc, nodes, 0]
      ],
      {:trans, 2} => [
        [id(17), fun],
        [id(18), :abc]
        | for({class, fun} <- raising_funs, do: [id({2, class}), fun])
      ],
      {:trans, 3} => [
        [id(19), fun, []],
        [id(20), fun, nodes],
        [id(21), fun, :abc],
        [:abc, fun, nodes] | for({class, fun} <- raising_funs, do: [id({3, class}), fun, nodes])
      ],
      {:trans, 4} => [
        [id(22), fun, [], 0],
        [id(23), fun, nodes, 0],
        [id(24), fun, nodes, :infinity],
        [id(25), fun, nodes, -1],
        [id(26), :abc, nodes, 0],
        [:abc, fun, nodes, 0]
        | for({class, fun} <- raising_funs, do: [id({4, class}), fun, nodes, 0])
      ]
    }

    run =
      assert_module_runs_like_beam(:global, tmp_dir,
        args: args,
        calls: 0,
        only: [
          del_lock: 1,
          del_lock: 2,
          set_lock: 1,
          set_lock: 2,
          set_lock: 3,
          trans: 2,
          trans: 3,
          trans: 4
        ],
        ported: [
          {:global, :_for_client_node, 4},
          {:global, :del_lock, 2},
          {:global, :set_lock_on_nodes, 2}
        ]
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  # sync/1 gets no nodes, since on a BEAM without distribution another node crashes the process that
  # OTP's server syncs with, and the call waits forever.
  test "sync of :global", %{tmp_dir: tmp_dir} do
    run =
      assert_module_runs_like_beam(:global, tmp_dir,
        args: %{{:sync, 0} => [[]], {:sync, 1} => [[[]]]},
        calls: 0,
        only: [sync: 0, sync: 1],
        other_modules: [
          :gen,
          :gen_server,
          :global_group,
          :hologram_global_name_server,
          :hologram_kernel,
          :logger,
          :proc_lib,
          :sys
        ],
        pausable: :all,
        ported: for({name, arity} <- @ported, do: {:global, name, arity})
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  defp id(key), do: {{__MODULE__, key}, :my_requester}
end
