defmodule Hologram.Compiler.Bytecode.ErrorInfoFormattersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ErrorInfoFormatters

  @formatters [{:m, :format_error, 2}]

  # Puts #{cause => X, module => m} in x1.
  @put_map {:put_map_assoc, {:f, 0}, {:literal, %{}}, {:x, 1}, 1,
            {:list, [atom: :cause, x: 0, atom: :module, atom: :m]}}

  # Puts {error_info, x1} in x1.
  @put_tuple {:put_tuple2, {:x, 1}, {:list, [atom: :error_info, x: 1]}}

  describe "list/2" do
    test "map with a module" do
      assert list([@put_map, @put_tuple], :my_module) == @formatters
    end

    test "map without a module" do
      assert list_for_pairs(atom: :cause, x: 0) == [{:my_module, :format_error, 2}]
    end

    test "map with a function" do
      assert list_for_pairs(atom: :function, atom: :fmt) == [{:my_module, :fmt, 2}]

      assert list_for_pairs(atom: :function, atom: :fmt, atom: :module, atom: :m) ==
               [{:m, :fmt, 2}]
    end

    test "map with a module or a function that isn't a known atom" do
      for key <- [:module, :function],
          value <- [{:x, 0}, {:tr, {:x, 0}, {:t_atom, :any}}, {:literal, "m"}, {:integer, 1}] do
        assert list_for_pairs([{:atom, key}, value]) == []
      end
    end

    test "map updated from a literal" do
      assert list_for_source({:literal, %{module: :m, cause: 1}}) == @formatters
      assert list_for_source({:literal, %{module: :m, function: :fmt}}) == [{:m, :fmt, 2}]
      assert list_for_source({:literal, %{module: "m"}}) == []
    end

    test "map updated from a tracked register" do
      for source <- [{:x, 1}, {:tr, {:x, 1}, {:t_map, :any, :any}}] do
        instructions = [
          @put_map,
          {:put_map_exact, {:f, 0}, source, {:x, 1}, 2, {:list, [atom: :cause, atom: :a]}},
          @put_tuple
        ]

        assert list(instructions, :my_module) == @formatters
      end
    end

    test "map whose module is replaced" do
      instruction =
        {:put_map_exact, {:f, 0}, {:x, 1}, {:x, 1}, 2, {:list, [atom: :module, atom: :m2]}}

      assert list([@put_map, instruction, @put_tuple], :my_module) == [{:m2, :format_error, 2}]
    end

    test "map updated from an untracked register" do
      assert list_for_source({:x, 5}) == []
      assert list_for_source({:x, 5}, atom: :module, atom: :m) == []
      assert list_for_source({:x, 5}, atom: :function, atom: :fmt) == []

      assert list_for_source({:x, 5}, atom: :function, atom: :fmt, atom: :module, atom: :m) ==
               [{:m, :fmt, 2}]
    end

    test "map with a key in a register" do
      for key <- [{:x, 0}, {:y, 0}, {:tr, {:x, 0}, {:t_atom, :any}}] do
        assert list_for_pairs([{:atom, :module}, {:atom, :m}, key, {:atom, :a}]) == []
      end
    end

    test "map with a key that isn't an atom" do
      assert list_for_pairs([{:literal, "module"}, {:x, 0}, {:integer, 1}, {:x, 0}]) ==
               [{:my_module, :format_error, 2}]
    end

    test "map moved to another register, also with a type" do
      for source <- [{:x, 1}, {:tr, {:x, 1}, {:t_map, :any, :any}}],
          operand <- [{:x, 3}, {:tr, {:x, 3}, {:t_map, :any, :any}}] do
        instructions = [
          @put_map,
          {:move, source, {:x, 3}},
          {:put_tuple2, {:x, 1}, {:list, [{:atom, :error_info}, operand]}}
        ]

        assert list(instructions, :my_module) == @formatters
      end
    end

    test "literal map moved to a register" do
      instructions = [{:move, {:literal, %{module: :m}}, {:x, 1}}, @put_tuple]

      assert list(instructions, :my_module) == @formatters
    end

    test "map in a y register is kept across a call" do
      for call <- calls() do
        instructions = [
          @put_map,
          {:move, {:x, 1}, {:y, 0}},
          call,
          {:put_tuple2, {:x, 1}, {:list, [atom: :error_info, y: 0]}}
        ]

        assert list(instructions, :my_module) == @formatters
      end
    end

    test "map in an x register is lost across a call" do
      for call <- calls() do
        assert list_with_between(call) == []
      end
    end

    test "map in a y register is lost when y registers are cleared or renumbered" do
      for instruction <- [{:trim, 1, 1}, {:init_yregs, {:list, [{:y, 0}]}}] do
        instructions = [
          @put_map,
          {:move, {:x, 1}, {:y, 0}},
          instruction,
          {:put_tuple2, {:x, 1}, {:list, [atom: :error_info, y: 0]}}
        ]

        assert list(instructions, :my_module) == []
        assert list_with_between(instruction) == @formatters
      end
    end

    test "instructions that don't write the map's register keep it" do
      for instruction <- [
            {:test, :is_map, {:f, 1}, [{:x, 1}]},
            {:test_heap, 7, 2},
            {:line, []},
            {:put_list, {:x, 0}, nil, {:x, 0}},
            {:put_tuple2, {:x, 0}, {:list, [atom: :a, x: 1]}},
            {:bif, :self, {:f, 0}, [], {:x, 0}},
            {:gc_bif, :length, {:f, 0}, 2, [{:x, 0}], {:x, 0}},
            {:bs_create_bin, {:f, 0}, 12, 3, 8, {:x, 0},
             {:list, [{:atom, :append}, 1, 8, nil, {:x, 0}, {:atom, :all}]}},
            {:make_fun3, {:my_module, :"-f/2-fun-0-", 1}, 0, 0, {:x, 0}, {:list, [x: 0]}},
            {:move, {:x, 5}, {:x, 0}}
          ] do
        assert list_with_between(instruction) == @formatters
      end
    end

    test "a write to the map's register loses it" do
      for instruction <- [
            {:put_list, {:x, 0}, nil, {:x, 1}},
            {:put_tuple2, {:x, 1}, {:list, [atom: :a, x: 1]}},
            {:bif, :self, {:f, 0}, [], {:x, 1}},
            {:gc_bif, :length, {:f, 0}, 2, [{:x, 0}], {:x, 1}},
            {:bs_create_bin, {:f, 0}, 12, 3, 8, {:x, 1},
             {:list, [{:atom, :append}, 1, 8, nil, {:x, 0}, {:atom, :all}]}},
            {:make_fun3, {:my_module, :"-f/2-fun-0-", 1}, 0, 0, {:x, 1}, {:list, [x: 0]}},
            {:move, {:x, 5}, {:x, 1}},
            {:move, {:atom, :a}, {:x, 1}}
          ] do
        assert list_with_between(instruction) == []
      end
    end

    test "a test that writes a register, a label and an unknown instruction lose the map" do
      for instruction <- [
            {:test, :bs_get_binary2, {:f, 1}, 2, [{:x, 0}], {:x, 1}},
            {:test, :bs_get_utf8, {:f, 1}, [{:x, 0}, 2, {:field_flags, []}, {:x, 1}]},
            {:test, :bs_get_utf16, {:f, 1}, [{:x, 0}, 2, {:field_flags, []}, {:x, 1}]},
            {:test, :bs_get_utf32, {:f, 1}, [{:x, 0}, 2, {:field_flags, []}, {:x, 1}]},
            {:label, 5},
            {:unknown, {:x, 5}},
            :unknown
          ] do
        assert list_with_between(instruction) == []
      end
    end

    test "tuple with another tag" do
      put_tuple = {:put_tuple2, {:x, 1}, {:list, [atom: :other, x: 1]}}

      assert list([@put_map, put_tuple], :my_module) == []
    end

    defp calls do
      [
        {:apply, 0},
        {:call, 0, {:m, :f, 0}},
        {:call_ext, 0, {:extfunc, :m, :f, 0}},
        {:call_fun, 0},
        {:call_fun2, {:atom, :safe}, 0, {:x, 0}}
      ]
    end

    defp list_for_pairs(pairs) do
      put_map = {:put_map_assoc, {:f, 0}, {:literal, %{}}, {:x, 1}, 1, {:list, pairs}}
      list([put_map, @put_tuple], :my_module)
    end

    defp list_for_source(source, pairs \\ [atom: :cause, x: 0]) do
      put_map = {:put_map_assoc, {:f, 0}, source, {:x, 1}, 1, {:list, pairs}}
      list([put_map, @put_tuple], :my_module)
    end

    defp list_with_between(instruction),
      do: list([@put_map, instruction, @put_tuple], :my_module)
  end
end
