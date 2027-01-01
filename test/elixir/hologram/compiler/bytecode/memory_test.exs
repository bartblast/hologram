defmodule Hologram.Compiler.Bytecode.MemoryTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  @moduletag :tmp_dir

  # Gives the error of a call with its first frame, which has the args and the error info when the BEAM adds
  # them. The file and the line are left out, since only some builds of OTP, like the one for Windows, have
  # them in the erlang module.
  @source """
  -module(memory_test).
  -export([call/1]).
  call(Args) ->
    try apply_memory(Args)
    catch Class:Reason:Stack ->
      [{Module, Function, ArityOrArgs, Info} | _] = Stack,
      {Class, Reason, {Module, Function, ArityOrArgs}, [Item || {error_info, _} = Item <- Info]}
    end.
  apply_memory([]) -> erlang:memory();
  apply_memory([Arg]) -> erlang:memory(Arg).
  """

  # The erlang module with only the functions that run here, so they don't replace the hand ports of the
  # others.
  defp memory_beam_file do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)
    beam_file = BeamFile.read(binary)

    functions =
      Enum.filter(beam_file.functions, fn %{name: name} ->
        name in [
          :badarg_with_info,
          :error_with_info,
          :fix_proc,
          :get_fix_proc,
          :get_memval,
          :memory,
          :memory_1,
          :receive_emd
        ] or String.starts_with?(Atom.to_string(name), ["aa_mem_", "au_mem_"])
      end)

    %{beam_file | functions: functions}
  end

  # Client-only, since the BEAM measures its memory unless one of its allocators is turned off. The
  # expected errors are the ones of a BEAM started with +Mea min, which turns them off.
  test "memory/0,1 raise notsup on the client", %{tmp_dir: tmp_dir} do
    args_list = [[], [:total], [:ets], [[:total, :ets]], [[]], [:abc], [[:abc]], [1]]
    calls = Enum.map(args_list, &{:call, [&1]})
    info = [error_info: %{module: :erl_erts_errors}]

    assert run_js(compile_erlang(@source), calls, tmp_dir,
             other_modules: [memory_beam_file()],
             pausable: :listed,
             stacktraces: true
           ) == [
             {:ok, {:error, :notsup, {:erlang, :memory, 0}, []}},
             {:ok, {:error, :notsup, {:erlang, :memory, [:total]}, info}},
             {:ok, {:error, :notsup, {:erlang, :memory, [:ets]}, info}},
             {:ok, {:error, :notsup, {:erlang, :memory, [[:total, :ets]]}, info}},
             {:ok, {:error, :notsup, {:erlang, :memory, [[]]}, info}},
             {:ok, {:error, :notsup, {:erlang, :memory, [:abc]}, info}},
             {:ok, {:error, :notsup, {:erlang, :memory, [[:abc]]}, info}},
             {:ok, {:error, :badarg, {:erlang, :memory, [1]}, info}}
           ]
  end
end
