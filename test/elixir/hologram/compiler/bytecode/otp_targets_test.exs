defmodule Hologram.Compiler.Bytecode.OtpTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.OtpTargets
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.OtpBehaviours

  # The targets of f/2 with the given Erlang code as its body, which can use its params A and B.
  defp targets(code) do
    source = """
    -module(otp_targets_test).
    -export([f/2]).
    f(A, B) -> #{code}.
    """

    beam_file =
      source
      |> compile_erlang()
      |> BeamFile.read()

    beam_file.functions
    |> Enum.find(&(&1.name == :f))
    |> Map.fetch!(:body)
    |> list()
  end

  # An Erlang call of a start function with the given code as the argument that holds the module.
  defp start_call({module, function, arity}, index, argument) do
    args =
      "A"
      |> List.duplicate(arity)
      |> List.replace_at(index, argument)
      |> Enum.join(", ")

    "'#{module}':#{function}(#{args})"
  end

  describe "list/1, calls that start a server" do
    test "each start function" do
      for {mfa, {index, kind}} <- OtpBehaviours.start_functions() do
        argument = if kind == :new_handler, do: "{my_server, B}", else: "my_server"

        # A tail call and one that isn't
        for template <- ["CALL", "{ok, CALL}", "B ! x, CALL"] do
          code = String.replace(template, "CALL", start_call(mfa, index, argument))
          assert {mfa, targets(code)} == {mfa, [{:otp, :my_server}]}
        end
      end
    end

    test "server with a registered name" do
      assert targets("gen_server:start_link({local, my_name}, my_server, A, [])") ==
               [{:otp, :my_server}]

      assert targets("gen_server:start_link({local, B}, my_server, A, [])") ==
               [{:otp, :my_server}]

      # What gen_server:start_link({local, ?MODULE}, ?MODULE, [], []) compiles to
      assert targets("gen_server:start_link({local, my_server}, my_server, [], [])") ==
               [{:otp, :my_server}]
    end

    test "Elixir module" do
      assert targets("gen_server:start_link('Elixir.MyServer', A, [])") == [{:otp, MyServer}]
    end

    test "gen_event handler with an id" do
      for handler <- ["{my_handler, B}", "{my_handler, 1}"] do
        assert targets("gen_event:add_handler(A, #{handler}, B)") == [{:otp, :my_handler}]
      end
    end

    test "new handler of a swap" do
      for new_handler <- [
            "{my_handler, B}",
            "{my_handler, []}",
            "{{my_handler, 1}, B}",
            "{{my_handler, B}, []}",
            "{{my_handler, 1}, []}"
          ] do
        assert targets("gen_event:swap_handler(A, {old_handler, []}, #{new_handler})") ==
                 [{:otp, :my_handler}]
      end
    end

    test "module or handler from a variable" do
      assert targets("gen_server:start_link(A, my_arg, [])") == []
      assert targets("gen_server:start_link({local, my_name}, A, my_arg, [])") == []
      assert targets("gen_event:add_handler(my_manager, {A, my_id}, B)") == []
      assert targets("gen_event:swap_handler(A, {old_handler, []}, B)") == []
    end

    test "tuple where only a module can be" do
      assert targets("gen_server:start_link({my_server, 1}, A, B)") == []
    end

    test "atom that only names a server module" do
      assert targets("my_server") == []
      assert targets("{my_server, A}") == []
      assert targets("gen_server:call(my_server, A)") == []
      assert targets("gen_server:start(A, B)") == []
      assert targets("my_server:start_link(my_server, A, [])") == []
    end
  end
end
