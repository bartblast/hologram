defmodule Hologram.ExJsConsistency.Erlang.AtomicsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/atomics_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @max_signed 0x7FFFFFFFFFFFFFFF
  @max_unsigned 0xFFFFFFFFFFFFFFFF
  @min_signed -0x8000000000000000

  @wrong_increments [@min_signed - 1, @max_unsigned + 1, 1.0, :abc]
  @wrong_signed_values [@min_signed - 1, @max_signed + 1, 1.0, :abc]
  @wrong_unsigned_values [-1, @max_unsigned + 1, 1.0, :abc]

  setup do
    [signed: :erts_internal.atomics_new(3, 1), unsigned: :erts_internal.atomics_new(3, 0)]
  end

  # Fails unless the function raises badarg, with its own name and args in the top frame.
  defp assert_badarg(function, args) do
    {error, top_frame} =
      try do
        apply(:atomics, function, args)
        flunk("nothing raised")
      catch
        :error, error ->
          [top_frame | _rest] = __STACKTRACE__
          {error, top_frame}
      end

    assert error == :badarg
    assert top_frame == {:atomics, function, args, [error_info: %{module: :erl_erts_errors}]}
  end

  defp assert_wrong_increments(function, context) do
    for increment <- @wrong_increments do
      assert_badarg(function, [context.signed, 1, increment])
      assert_badarg(function, [context.unsigned, 1, increment])
    end
  end

  defp assert_wrong_indexes(function, ref, other_args) do
    for index <- [0, -1, 4, @max_unsigned + 1, 1.0, :abc] do
      assert_badarg(function, [ref, index | other_args])
    end
  end

  defp assert_wrong_refs(function, other_args) do
    for ref <- wrong_refs() do
      assert_badarg(function, [ref | other_args])
    end
  end

  # The callback gets the args for the wrong value.
  defp assert_wrong_values(function, context, build_args) do
    for value <- @wrong_signed_values do
      assert_badarg(function, build_args.(context.signed, value))
    end

    for value <- @wrong_unsigned_values do
      assert_badarg(function, build_args.(context.unsigned, value))
    end

    assert :atomics.get(context.signed, 1) == 0
    assert :atomics.get(context.unsigned, 1) == 0
  end

  # The array of counters without write_concurrency is an atomics one.
  defp wrong_refs do
    {:write_concurrency, counters_ref} = :counters.new(3, [:write_concurrency])

    [:abc, make_ref(), counters_ref, :ets.new(:my_table, [])]
  end

  describe "add/3" do
    test "adds to the atomic at the index only", %{signed: signed} do
      assert :atomics.add(signed, 2, 5) == :ok
      assert :atomics.add(signed, 2, -7) == :ok

      assert :atomics.get(signed, 1) == 0
      assert :atomics.get(signed, 2) == -2
      assert :atomics.get(signed, 3) == 0
    end

    test "wraps around past the ends of a signed array", %{signed: signed} do
      :atomics.put(signed, 1, @max_signed)
      :atomics.add(signed, 1, 1)
      assert :atomics.get(signed, 1) == @min_signed

      :atomics.add(signed, 1, -1)
      assert :atomics.get(signed, 1) == @max_signed
    end

    test "wraps around past the ends of an unsigned array", %{unsigned: unsigned} do
      :atomics.add(unsigned, 1, -1)
      assert :atomics.get(unsigned, 1) == @max_unsigned

      :atomics.add(unsigned, 1, 1)
      assert :atomics.get(unsigned, 1) == 0
    end

    test "takes any signed or unsigned 64-bit increment for both kinds of array", %{
      signed: signed,
      unsigned: unsigned
    } do
      :atomics.add(signed, 1, @max_unsigned)
      assert :atomics.get(signed, 1) == -1

      :atomics.add(unsigned, 1, @min_signed)
      assert :atomics.get(unsigned, 1) == @max_signed + 1
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:add, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:add, signed, [1])
    end

    test "raises ArgumentError if the increment is not valid", context do
      assert_wrong_increments(:add, context)
    end
  end

  describe "add_get/3" do
    test "adds to the atomic and returns the new value", %{signed: signed} do
      assert :atomics.add_get(signed, 2, 5) == 5
      assert :atomics.add_get(signed, 2, -7) == -2
      assert :atomics.get(signed, 2) == -2
    end

    test "wraps around past the ends of a signed array", %{signed: signed} do
      :atomics.put(signed, 1, @max_signed)

      assert :atomics.add_get(signed, 1, 1) == @min_signed
      assert :atomics.add_get(signed, 1, -1) == @max_signed
    end

    test "wraps around past the ends of an unsigned array", %{unsigned: unsigned} do
      assert :atomics.add_get(unsigned, 1, -1) == @max_unsigned
      assert :atomics.add_get(unsigned, 1, 1) == 0
    end

    test "takes any signed or unsigned 64-bit increment for both kinds of array", %{
      signed: signed,
      unsigned: unsigned
    } do
      assert :atomics.add_get(signed, 1, @max_unsigned) == -1
      assert :atomics.add_get(signed, 2, @min_signed) == @min_signed
      assert :atomics.add_get(unsigned, 1, @max_unsigned) == @max_unsigned
      assert :atomics.add_get(unsigned, 2, @min_signed) == @max_signed + 1
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:add_get, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:add_get, signed, [1])
    end

    test "raises ArgumentError if the increment is not valid", context do
      assert_wrong_increments(:add_get, context)
    end
  end

  describe "compare_exchange/4" do
    test "puts the value and returns ok if the atomic has the expected one", %{
      signed: signed,
      unsigned: unsigned
    } do
      assert :atomics.compare_exchange(signed, 1, 0, @min_signed) == :ok
      assert :atomics.get(signed, 1) == @min_signed

      assert :atomics.compare_exchange(unsigned, 1, 0, @max_unsigned) == :ok
      assert :atomics.get(unsigned, 1) == @max_unsigned
    end

    test "returns the value of the atomic and keeps it if it isn't the expected one", %{
      signed: signed
    } do
      :atomics.put(signed, 1, 5)

      assert :atomics.compare_exchange(signed, 1, 4, 6) == 5
      assert :atomics.get(signed, 1) == 5
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:compare_exchange, [1, 0, 1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:compare_exchange, signed, [0, 1])
    end

    test "expected value, raises ArgumentError if the value doesn't fit in the array", context do
      assert_wrong_values(:compare_exchange, context, &[&1, 1, &2, 1])
    end

    test "desired value, raises ArgumentError if the value doesn't fit in the array", context do
      assert_wrong_values(:compare_exchange, context, &[&1, 1, 0, &2])
    end
  end

  describe "exchange/3" do
    test "puts the value and returns the old one", %{signed: signed, unsigned: unsigned} do
      assert :atomics.exchange(signed, 1, @min_signed) == 0
      assert :atomics.exchange(signed, 1, @max_signed) == @min_signed
      assert :atomics.get(signed, 1) == @max_signed

      assert :atomics.exchange(unsigned, 1, @max_unsigned) == 0
      assert :atomics.exchange(unsigned, 1, 1) == @max_unsigned
      assert :atomics.get(unsigned, 1) == 1
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:exchange, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:exchange, signed, [1])
    end

    test "raises ArgumentError if the value doesn't fit in the array", context do
      assert_wrong_values(:exchange, context, &[&1, 1, &2])
    end
  end

  describe "get/2" do
    test "returns 0 for each atomic of a new array", %{signed: signed, unsigned: unsigned} do
      for index <- 1..3 do
        assert :atomics.get(signed, index) == 0
        assert :atomics.get(unsigned, index) == 0
      end
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:get, [1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:get, signed, [])
    end
  end

  describe "info/1" do
    test "signed array" do
      ref = :erts_internal.atomics_new(1, 1)

      assert :atomics.info(ref) == %{max: @max_signed, memory: 48, min: @min_signed, size: 1}
    end

    test "unsigned array" do
      ref = :erts_internal.atomics_new(10, 0)

      assert :atomics.info(ref) == %{max: @max_unsigned, memory: 120, min: 0, size: 10}
    end

    test "raises ArgumentError if the argument is not a reference of an atomics array" do
      assert_wrong_refs(:info, [])
    end
  end

  describe "put/3" do
    test "puts the lowest and the highest value of the array", %{
      signed: signed,
      unsigned: unsigned
    } do
      for {ref, value} <- [
            {signed, @min_signed},
            {signed, @max_signed},
            {unsigned, @max_unsigned},
            {unsigned, 0}
          ] do
        assert :atomics.put(ref, 1, value) == :ok
        assert :atomics.get(ref, 1) == value
      end
    end

    test "puts the value at the index only", %{signed: signed} do
      :atomics.put(signed, 3, 5)

      assert :atomics.get(signed, 1) == 0
      assert :atomics.get(signed, 2) == 0
      assert :atomics.get(signed, 3) == 5
    end

    test "raises ArgumentError if the first argument is not a reference of an atomics array" do
      assert_wrong_refs(:put, [1, 1])
    end

    test "raises ArgumentError if the index is not valid", %{signed: signed} do
      assert_wrong_indexes(:put, signed, [1])
    end

    test "raises ArgumentError if the value doesn't fit in the array", context do
      assert_wrong_values(:put, context, &[&1, 1, &2])
    end
  end
end
