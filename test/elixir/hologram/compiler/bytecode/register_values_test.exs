defmodule Hologram.Compiler.Bytecode.RegisterValuesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.RegisterValues

  @known %{
    {:x, 0} => {:atom, :a},
    {:x, 1} => {:list, [{:atom, :c}, :unknown]},
    {:y, 0} => {:atom, :b}
  }

  test "no_writes/0" do
    result = no_writes()

    assert :test_heap in result
    assert :line in result
    refute :move in result
  end

  describe "update/2" do
    test "move" do
      assert update(%{}, {:move, {:atom, :a}, {:x, 0}}) == %{{:x, 0} => {:atom, :a}}
      assert update(@known, {:move, {:x, 1}, {:x, 0}})[{:x, 0}] == @known[{:x, 1}]
    end

    test "move of an unknown value forgets the register" do
      assert update(@known, {:move, {:x, 5}, {:x, 0}}) == Map.delete(@known, {:x, 0})
      assert update(@known, {:move, {:integer, 1}, {:x, 0}}) == Map.delete(@known, {:x, 0})
    end

    test "swap" do
      result = update(@known, {:swap, {:x, 0}, {:x, 1}})

      assert result[{:x, 0}] == @known[{:x, 1}]
      assert result[{:x, 1}] == {:atom, :a}

      assert update(@known, {:swap, {:x, 0}, {:x, 5}}) == %{
               {:x, 1} => {:list, [{:atom, :c}, :unknown]},
               {:x, 5} => {:atom, :a},
               {:y, 0} => {:atom, :b}
             }
    end

    test "put_list" do
      assert update(@known, {:put_list, {:x, 9}, nil, {:x, 2}})[{:x, 2}] == {:list, [:unknown]}

      assert update(@known, {:put_list, {:x, 0}, {:x, 1}, {:x, 1}})[{:x, 1}] ==
               {:list, [{:atom, :a}, {:atom, :c}, :unknown]}

      assert update(@known, {:put_list, {:x, 9}, {:x, 5}, {:x, 1}}) == Map.delete(@known, {:x, 1})
    end

    test "put_tuple2" do
      elements = [{:x, 0}, {:x, 5}, {:literal, [1, 2]}]

      assert update(@known, {:put_tuple2, {:x, 0}, {:list, elements}})[{:x, 0}] ==
               {:tuple, [{:atom, :a}, :unknown, {:list, [{:literal, 1}, {:literal, 2}]}]}
    end

    test "put_tuple2 with more than 3 elements forgets the register" do
      elements = List.duplicate({:atom, :a}, 4)

      assert update(@known, {:put_tuple2, {:x, 0}, {:list, elements}}) ==
               Map.delete(@known, {:x, 0})
    end

    test "instructions that compute a value forget only the register they write" do
      dst = {:x, 0}

      for instruction <- [
            {:put_map_assoc, {:f, 0}, {:literal, %{}}, dst, 1, {:list, [{:atom, :k}, {:x, 1}]}},
            {:put_map_exact, {:f, 0}, {:x, 1}, dst, 1, {:list, [{:atom, :k}, {:x, 1}]}},
            {:put_record, {:f, 0}, {:atom, :r}, nil, dst, {:list, [{:atom, :k}, {:x, 1}]}},
            {:update_record, {:atom, :copy}, 3, {:x, 1}, dst, {:list, [2, {:x, 1}]}},
            {:update_record, {:atom, :inplace}, 3, {:x, 5}, dst, {:list, [2, {:x, 1}]}},
            {:bif, :self, {:f, 0}, [], dst},
            {:gc_bif, :length, {:f, 0}, 1, [{:x, 1}], dst},
            {:make_fun3, {:m, :f, 0}, 0, 0, dst, {:list, []}},
            {:get_tuple_element, {:x, 5}, 0, dst},
            {:get_hd, {:x, 5}, dst},
            {:get_tl, {:x, 5}, dst}
          ] do
        assert update(@known, instruction) == Map.delete(@known, dst)
      end
    end

    test "get_list forgets the registers of the head and the tail" do
      assert update(@known, {:get_list, {:x, 5}, {:x, 0}, {:y, 0}}) ==
               Map.drop(@known, [{:x, 0}, {:y, 0}])
    end

    test "get_map_elements forgets the registers of the values, not the ones of the keys" do
      instruction = {:get_map_elements, {:f, 1}, {:x, 5}, {:list, [{:y, 0}, {:x, 0}]}}
      assert update(@known, instruction) == Map.delete(@known, {:x, 0})
    end

    test "test for an exact value" do
      test_instruction = {:test, :is_eq_exact, {:f, 1}, [{:x, 5}, {:atom, :c}]}
      assert update(@known, test_instruction) == Map.put(@known, {:x, 5}, {:atom, :c})

      typed_register = {:tr, {:x, 5}, {:t_atom, :any}}
      typed_instruction = {:test, :is_eq_exact, {:f, 1}, [typed_register, {:atom, :c}]}
      assert update(@known, typed_instruction) == Map.put(@known, {:x, 5}, {:atom, :c})

      unknown_instruction = {:test, :is_eq_exact, {:f, 1}, [{:x, 0}, {:x, 5}]}
      assert update(@known, unknown_instruction) == @known
    end

    test "tests that write no register" do
      args = [{:x, 0}, 3, {:atom, :my_record}]
      assert update(@known, {:test, :is_tagged_tuple, {:f, 1}, args}) == @known

      assert update(@known, {:test, :is_atom, {:f, 1}, [{:x, 0}]}) == @known
    end

    test "test for an empty list" do
      assert update(@known, {:test, :is_nil, {:f, 1}, [{:x, 5}]}) ==
               Map.put(@known, {:x, 5}, {:list, []})
    end

    test "catch and try forget the register that marks the block" do
      for opcode <- [:catch, :try] do
        assert update(@known, {opcode, {:y, 0}, {:f, 1}}) == Map.delete(@known, {:y, 0})
      end
    end

    test "init_yregs and trim forget the y registers" do
      for instruction <- [{:init_yregs, {:list, [{:y, 1}]}}, {:trim, 1, 1}] do
        assert update(@known, instruction) == Map.delete(@known, {:y, 0})
      end
    end

    test "instructions that write no register" do
      assert update(@known, {:test_heap, 3, 1}) == @known
      assert update(@known, {:line, []}) == @known
    end

    test "a label, a call and an unknown instruction forget everything" do
      for instruction <- [
            {:label, 5},
            {:call, 0, {:m, :f, 0}},
            {:test, :bs_get_utf8, {:f, 1}, [{:x, 5}, 1, {:field_flags, 0}, {:x, 0}]},
            {:test, :bs_start_match3, {:f, 1}, 1, [{:x, 5}], {:x, 0}},
            {:unknown, {:x, 5}},
            :unknown
          ] do
        assert update(@known, instruction) == %{}
      end
    end
  end

  describe "value/2" do
    test "atom" do
      assert value({:atom, :a}, %{}) == {:atom, :a}
      assert value({:literal, :a}, %{}) == {:atom, :a}
    end

    test "list" do
      assert value(nil, %{}) == {:list, []}
      assert value({:literal, [1, 2]}, %{}) == {:list, [{:literal, 1}, {:literal, 2}]}
      assert value({:literal, [1 | 2]}, %{}) == nil
    end

    test "tuple" do
      result = value({:literal, {:a, [1], 2}}, %{})

      assert {:tuple, [first, second, third]} = result
      assert value(first, %{}) == {:atom, :a}
      assert value(second, %{}) == {:list, [{:literal, 1}]}
      assert value(third, %{}) == nil

      assert value({:literal, {1, 2, 3, 4}}, %{}) == nil
    end

    test "register" do
      assert value({:x, 0}, @known) == {:atom, :a}
      assert value({:y, 0}, @known) == {:atom, :b}
      assert value({:tr, {:x, 1}, :type}, @known) == @known[{:x, 1}]
      assert value({:x, 5}, @known) == nil
    end

    test "known value" do
      for value <- [{:atom, :a}, {:list, [:unknown]}, {:tuple, [{:atom, :a}]}] do
        assert value(value, %{}) == value
      end
    end

    test "other operand" do
      assert value({:integer, 1}, %{}) == nil
      assert value(:unknown, %{}) == nil
    end
  end
end
