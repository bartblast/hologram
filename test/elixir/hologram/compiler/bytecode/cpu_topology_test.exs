defmodule Hologram.Compiler.Bytecode.CpuTopologyTest do
  # Not async, because the topology is set in the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  # The BEAM logs that the flag is deprecated.
  @moduletag :capture_log
  @moduletag :tmp_dir

  # Sets the topologies one after another, and returns the result of each call after the first with what
  # system_info/1 gives. The first result is the topology that the BEAM detects on some platforms and
  # the client can't, so it's left out. The last call puts back the topology that was defined before, like
  # one the VM was started with, or undefined. The file and line of an error's frame are left out too,
  # since the client gives them for the erlang module and the BEAM doesn't (#3243).
  @source """
  -module(cpu_topology_test).
  -export([set/1]).
  set([First | Topologies]) ->
    Defined = erlang:system_info({cpu_topology, defined}),
    set_topology(First),
    Results = [{set_topology(Topology), info()} || Topology <- Topologies],
    {Results, set_topology(Defined)}.
  set_topology(Topology) ->
    try erlang:system_flag(cpu_topology, Topology)
    catch Class:Reason:Stack ->
      [{Module, Function, Args, Info}, {CallerModule, Caller, Arity, _} | _] = Stack,
      Frame = {Module, Function, Args, lists:keyfind(error_info, 1, Info)},
      {Class, Reason, Frame, {CallerModule, Caller, Arity}}
    end.
  info() ->
    [erlang:system_info(Item)
     || Item <- [cpu_topology, {cpu_topology, defined}, {cpu_topology, used}]].
  """

  # The erlang module with only the functions that run here, so they don't replace the hand ports of the
  # others.
  defp cpu_topology_beam_file do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)
    beam_file = BeamFile.read(binary)

    functions =
      Enum.filter(beam_file.functions, fn %{name: name} ->
        name in [:badarg_with_info, :format_cpu_topology, :rvrs, :set_cpu_topology] or
          String.starts_with?(Atom.to_string(name), "cput_")
      end)

    %{beam_file | functions: functions}
  end

  # The differential test can't run erlang:set_cpu_topology/1, see there. system_flag/2 calls it here.
  test "system_flag(cpu_topology, _) keeps, sorts and refuses topologies", %{tmp_dir: tmp_dir} do
    topologies = [
      [processor: {:logical, 0}],
      [processor: [core: {:logical, 0}, core: {:logical, 1}]],
      [processor: [core: [thread: {:logical, 1}, thread: {:logical, 0}]]],
      [node: [processor: {:logical, 3}], node: [processor: {:logical, 1}]],
      [processor: [node: [core: {:logical, 5}], node: [core: {:logical, 4}]]],
      [node: [processor: {:logical, 0}], processor: [node: {:logical, 1}, node: {:logical, 2}]],
      # Kept in a shorter form
      [node: [processor: [core: {:logical, 0}]]],
      [core: {:logical, 1}],
      {:logical, 4},
      [{:processor, [], {:logical, 65_535}}],
      # Refused, so the one before stays
      [],
      :abc,
      [abc: 1],
      [processor: {:logical, 65_536}],
      [processor: {:logical, -1}],
      [processor: {:logical, :a}],
      [processor: [core: {:logical, 0}, core: {:logical, 0}]],
      [processor: {:logical, 7}]
    ]

    calls = [{:set, [topologies]}]
    binary = compile_erlang(@source)

    assert [{:ok, {results, last}}] = expected = run_beam(binary, calls)

    assert run_js(binary, calls, tmp_dir,
             other_modules: [cpu_topology_beam_file()],
             stacktraces: true
           ) == expected

    # What the BEAM gives, so the comparison isn't one of errors alone.
    assert last == [processor: {:logical, 7}]

    # No frame of system_flag/2 is between the two.
    assert Enum.count(
             results,
             &match?(
               {{:error, :badarg, {:erlang, :set_cpu_topology, [_topology], _error_info},
                 {:cpu_topology_test, :set_topology, 1}}, _info},
               &1
             )
           ) == 7
  end
end
