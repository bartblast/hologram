defmodule Hologram.Compiler.Bytecode.FrameSizesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.FrameSizes

  alias Hologram.Compiler.Bytecode.BeamFile

  @call {:call, 1, {:m, :f, 1}}

  # The highest y register the instruction names, or -1.
  defp max_y({:y, n}), do: n

  defp max_y({:literal, _term}), do: -1

  defp max_y(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> max_y()
  end

  defp max_y([head | tail]), do: max(max_y(head), max_y(tail))

  defp max_y(_term), do: -1

  describe "list/1" do
    test "no instructions" do
      assert list([]) == []
    end

    test "no frame" do
      assert list([{:move, {:x, 1}, {:x, 0}}, :return]) == [0, 0]
    end

    test "each allocate instruction" do
      for allocate <- [
            {:allocate, 2, 1},
            {:allocate_heap, 2, 5, 1},
            {:allocate_heap_zero, 2, 5, 1},
            {:allocate_zero, 2, 1}
          ] do
        assert list([allocate, @call]) == [0, 2]
      end
    end

    test "trim" do
      assert list([{:allocate, 5, 1}, @call, {:trim, 3, 2}, @call]) == [0, 5, 5, 2]
    end

    test "deallocate, then a new frame" do
      instructions = [
        {:allocate, 3, 1},
        @call,
        {:deallocate, 3},
        {:allocate, 1, 1},
        @call,
        {:call_last, 1, {:m, :f, 1}, 1}
      ]

      assert list(instructions) == [0, 3, 3, 0, 1, 1]
    end

    test "a branch keeps the size of where it was taken" do
      instructions = [
        {:allocate, 4, 1},
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        {:trim, 3, 1},
        {:call_last, 1, {:m, :f, 1}, 1},
        {:label, 2},
        @call
      ]

      assert list(instructions) == [0, 4, 4, 1, 4, 4]
    end

    test "a jump back to code before it" do
      instructions = [
        {:jump, {:f, 3}},
        {:label, 2},
        @call,
        {:deallocate, 2},
        :return,
        {:label, 3},
        {:allocate, 2, 1},
        {:jump, {:f, 2}}
      ]

      assert list(instructions) == [0, 2, 2, 2, 0, 0, 0, 2]
    end

    test "a loop" do
      instructions = [
        {:allocate, 1, 1},
        {:label, 2},
        @call,
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        {:jump, {:f, 2}}
      ]

      assert list(instructions) == [0, 1, 1, 1, 1]
    end

    test "every label of a select" do
      select_val =
        {:select_val, {:x, 0}, {:f, 4},
         {:list, [{:atom, :a}, {:f, 2}, {:literal, {:f, 5}}, {:f, 3}]}}

      select_tuple_arity =
        {:select_tuple_arity, {:x, 0}, {:f, 4}, {:list, [{:integer, 1}, {:f, 2}, 2, {:f, 3}]}}

      for select <- [select_val, select_tuple_arity] do
        instructions = [
          {:allocate, 2, 1},
          select,
          {:label, 2},
          :return,
          {:label, 3},
          :return,
          {:label, 4},
          :return,
          {:label, 5}
        ]

        assert list(instructions) == [0, 2, 2, 2, 2, 2, 2, 2, nil]
      end
    end

    test "the handler label of a try and of a catch" do
      for opcode <- [:catch, :try] do
        instructions = [
          {:allocate, 2, 1},
          {opcode, {:y, 0}, {:f, 2}},
          {:call_ext, 1, {:extfunc, :erlang, :exit, 1}},
          {:label, 2},
          @call
        ]

        assert list(instructions) == [0, 2, 2, 2, 2]
      end
    end

    test "a receive" do
      instructions = [
        {:allocate, 1, 1},
        {:label, 2},
        {:loop_rec, {:f, 4}, {:x, 0}},
        {:test, :is_atom, {:f, 3}, [{:x, 0}]},
        :remove_message,
        {:deallocate, 1},
        :return,
        {:label, 3},
        {:loop_rec_end, {:f, 2}},
        {:label, 4},
        {:wait, {:f, 2}}
      ]

      assert list(instructions) == [0, 1, 1, 1, 1, 1, 0, 1, 1, 1, 1]
    end

    test "code after an instruction that ends a block isn't reached from it" do
      mfa = {:m, :f, 1}
      extfunc = {:extfunc, :m, :f, 1}

      for instruction <- [
            {:apply_last, 1, 2},
            {:badmatch, {:x, 0}},
            {:badrecord, {:x, 0}},
            {:bif, :raise, {:f, 0}, [{:x, 2}, {:x, 1}], {:x, 0}},
            {:call_ext_last, 1, extfunc, 2},
            {:call_ext_only, 1, extfunc},
            {:call_fun2_last, {:atom, :safe}, 1, {:y, 0}},
            {:call_fun_last, 1},
            {:call_last, 1, mfa, 2},
            {:call_only, 1, mfa},
            {:case_end, {:x, 0}},
            :if_end,
            {:jump, {:f, 9}},
            {:loop_rec_end, {:f, 9}},
            :return,
            {:select_tuple_arity, {:x, 0}, {:f, 9}, {:list, []}},
            {:select_val, {:x, 0}, {:f, 9}, {:list, []}},
            {:try_case_end, {:x, 0}},
            {:wait, {:f, 9}}
          ] do
        assert list([{:allocate, 2, 1}, instruction, {:label, 3}, @call]) == [0, 2, nil, nil]
      end
    end

    test "code after a call that never returns isn't reached from it" do
      for {name, arity} <- [error: 1, error: 2, error: 3, exit: 1, throw: 1] do
        call = {:call_ext, arity, {:extfunc, :erlang, name, arity}}

        assert list([{:allocate, 2, 1}, call, {:label, 3}, @call]) == [0, 2, nil, nil]
      end
    end

    test "code after a raise that can return is reached from it" do
      for raise <- [:raw_raise, {:call_ext, 3, {:extfunc, :erlang, :raise, 3}}] do
        assert list([{:allocate, 2, 1}, raise, @call]) == [0, 2, 2]
      end
    end

    test "code after a raise has the size of the code that jumps to it" do
      instructions = [
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        {:allocate, 3, 1},
        {:bif, :raise, {:f, 0}, [{:x, 2}, {:x, 1}], {:x, 0}},
        {:label, 2},
        {:allocate, 1, 1},
        @call
      ]

      assert list(instructions) == [0, 0, 3, 0, 0, 1]
    end

    test "the label a call_fun2 is tagged with isn't a jump" do
      instructions = [
        {:allocate, 2, 1},
        {:call_fun2, {:f, 2}, 1, {:y, 0}},
        {:call_fun2_last, {:f, 2}, 1, {:y, 0}},
        {:label, 2},
        @call
      ]

      assert list(instructions) == [0, 2, 2, nil, nil]
    end

    test "labels outside the function and no label" do
      instructions = [
        {:test, :is_atom, {:f, 99}, [{:x, 0}]},
        {:bif, :hd, {:f, 0}, [{:x, 0}], {:x, 0}},
        :return
      ]

      assert list(instructions) == [0, 0, 0]
    end

    test "a label reached with two sizes" do
      instructions = [
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        {:allocate, 3, 1},
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        @call,
        {:deallocate, 3},
        :return,
        {:label, 2},
        {:case_end, {:x, 0}}
      ]

      assert list(instructions) == [0, 0, 3, 3, 3, 0, :ambiguous, :ambiguous]
    end

    test "code after a label reached with two sizes, up to what sets the size again" do
      start = [
        {:test, :is_atom, {:f, 2}, [{:x, 0}]},
        {:allocate, 3, 1},
        {:label, 2},
        @call
      ]

      assert list(start ++ [{:trim, 1, 2}, @call]) == [
               0,
               0,
               :ambiguous,
               :ambiguous,
               :ambiguous,
               2
             ]

      assert list(start ++ [{:deallocate, 3}, :return]) ==
               [0, 0, :ambiguous, :ambiguous, :ambiguous, 0]
    end

    # Every read of a y register is checked against the size at the read itself, and every frame
    # drop against the size it names, which together hold only when the size at each call before
    # them is right. An exit BIF's tail call can name any size: erlc knows it isn't used.
    test "real modules" do
      for module <- [:erl_scan, :gen_server, :lists] do
        {^module, binary, _path} = :code.get_object_code(module)

        for function <- BeamFile.read(binary).functions,
            {instruction, size} <- Enum.zip(function.body, list(function.body)) do
          where = {module, function.name, function.arity, instruction}

          case instruction do
            {opcode, _arity, _target} when opcode in [:call, :call_ext] ->
              assert {where, is_integer(size)} == {where, true}

            {opcode, _arity} when opcode in [:apply, :call_fun] ->
              assert {where, is_integer(size)} == {where, true}

            {:call_fun2, _tag, _arity, _fun} ->
              assert {where, is_integer(size)} == {where, true}

            {:call_ext_last, _arity, {:extfunc, :erlang, name, _name_arity}, _n}
            when name in [:error, :exit, :throw] ->
              :ok

            {opcode, _arity, _target, n} when opcode in [:call_ext_last, :call_last] ->
              assert {where, size} == {where, n}

            {:deallocate, n} ->
              assert {where, size} == {where, n}

            {:trim, n, remaining} ->
              assert {where, size} == {where, n + remaining}

            _instruction ->
              :ok
          end

          if is_integer(size), do: assert({where, size > max_y(instruction)} == {where, true})
        end
      end
    end
  end
end
