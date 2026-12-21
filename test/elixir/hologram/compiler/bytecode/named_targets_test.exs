defmodule Hologram.Compiler.Bytecode.NamedTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.NamedTargets

  # The registers of spawn(m, w, [x0]), without the call.
  @setup [
    {:put_list, {:x, 0}, nil, {:x, 2}},
    {:move, {:atom, :w}, {:x, 1}},
    {:move, {:atom, :m}, {:x, 0}}
  ]

  @spawn {:call_ext, 3, {:extfunc, :erlang, :spawn, 3}}

  describe "list/1" do
    test "each external call instruction, with spawn/3 and hibernate/3" do
      for function <- [:spawn, :hibernate] do
        mfa = {:extfunc, :erlang, function, 3}

        assert list_after_setup([{:call_ext, 3, mfa}]) == [{:m, :w, 1}]
        assert list_after_setup([{:call_ext_last, 3, mfa, 0}]) == [{:m, :w, 1}]
        assert list_after_setup([{:call_ext_only, 3, mfa}]) == [{:m, :w, 1}]
      end
    end

    test "call of another function" do
      assert list_after_setup([{:call_ext, 3, {:extfunc, :erlang, :spawn_link, 3}}]) == []
    end

    test "registers copied from other registers, also with a type" do
      instructions = [
        {:move, {:atom, :w}, {:y, 0}},
        {:move, nil, {:x, 3}},
        {:put_list, {:x, 0}, {:tr, {:x, 3}, {:t_list, :any, nil}}, {:x, 2}},
        {:move, {:tr, {:y, 0}, {:t_atom, [:w]}}, {:x, 1}},
        {:move, {:atom, :m}, {:x, 0}},
        @spawn
      ]

      assert list(instructions) == [{:m, :w, 1}]
    end

    test "literal args" do
      assert list_after_setup([{:move, {:literal, [1, 2]}, {:x, 2}}, @spawn]) == [{:m, :w, 2}]
      assert list_after_setup([{:move, {:literal, [1 | 2]}, {:x, 2}}, @spawn]) == []
      assert list_after_setup([{:move, {:literal, "ab"}, {:x, 2}}, @spawn]) == []
    end

    test "instructions that write no x register keep what's known" do
      for instruction <- [
            {:line, []},
            {:recv_marker_bind, {:x, 5}, {:x, 6}},
            {:test_heap, 2, 1},
            {:try, {:y, 0}, {:f, 5}},
            {:init_yregs, {:list, [{:y, 0}]}},
            {:trim, 1, 0}
          ] do
        assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
      end
    end

    test "registers matched with a value" do
      instructions = [
        {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:atom, :m}]},
        {:test, :is_eq_exact, {:f, 1}, [{:tr, {:x, 1}, {:t_atom, :any}}, {:atom, :w}]},
        {:test, :is_nil, {:f, 1}, [{:x, 2}]},
        @spawn
      ]

      assert list(instructions) == [{:m, :w, 0}]
    end

    test "a register matched with an unknown value keeps what's known" do
      instruction = {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:x, 5}]}

      assert list_after_setup([instruction, @spawn]) == [{:m, :w, 1}]
    end

    test "a register written with an unknown value is forgotten" do
      for instruction <- [
            {:move, {:x, 5}, {:x, 0}},
            {:move, {:integer, 1}, {:x, 1}},
            {:put_list, {:x, 0}, {:x, 5}, {:x, 2}},
            {:put_tuple2, {:x, 2}, {:list, [{:x, 0}]}}
          ] do
        assert list_after_setup([instruction, @spawn]) == []
      end
    end

    test "y registers are forgotten when they are cleared or renumbered" do
      for instruction <- [{:trim, 1, 1}, {:init_yregs, {:list, [{:y, 0}]}}] do
        instructions = [
          {:move, {:atom, :w}, {:y, 0}},
          instruction,
          {:move, {:y, 0}, {:x, 1}},
          @spawn
        ]

        assert list_after_setup(instructions) == []
      end
    end

    test "everything is forgotten at a label, a call and an unknown instruction" do
      for instruction <- [{:label, 5}, {:call, 0, {:m, :f, 0}}, {:unknown, {:x, 5}}, :unknown] do
        assert list_after_setup([instruction, @spawn]) == []
      end
    end

    defp list_after_setup(instructions), do: list(@setup ++ instructions)
  end

  test "naming_mfas/0" do
    assert naming_mfas() == [
             {:erlang, :hibernate, 3},
             {:erlang, :spawn, 3},
             {:proc_lib, :hibernate, 3},
             {:proc_lib, :spawn, 3},
             {Process, :hibernate, 3}
           ]
  end

  test "no_writes/0" do
    result = no_writes()

    assert :test_heap in result
    assert :line in result
    refute :move in result
  end
end
