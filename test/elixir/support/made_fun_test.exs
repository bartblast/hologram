defmodule Hologram.Test.MadeFunTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.MadeFun

  alias Hologram.Test.MadeFun

  describe "build/2" do
    test "gives a fun of each arity" do
      for arity <- 0..max_arity() do
        fun = build(arity, {:args})
        args = Enum.take([:a, :b, :c], arity)

        assert is_function(fun, arity)
        assert apply(fun, args) == args
      end
    end

    test "{:value, term} returns the term" do
      assert build(1, {{:value, {:my_term, 1}}}).(:a) == {:my_term, 1}
    end

    test ":args returns the args" do
      assert build(2, {:args}).(:a, [1]) == [:a, [1]]
    end

    test ":ordered returns whether the args are in order" do
      fun = build(2, {:ordered})

      assert fun.(1, 2)
      assert fun.(1, 1.0)
      refute fun.(2, 1)
    end

    test "{:raise, class} raises the args with the class" do
      for class <- [:error, :throw, :exit] do
        fun = build(2, {{:raise, class}})

        result =
          try do
            fun.(1, :b)
          catch
            kind, reason -> {kind, reason}
          end

        assert result == {class, {:made_fun, [1, :b]}}
      end
    end

    test "the same args give the same outcome, also in another fun with the same outcomes" do
      outcomes = {{:value, 1}, {:value, 2}, {:value, 3}, {:value, 4}}
      fun = build(1, outcomes)
      other_fun = build(1, outcomes)

      for arg <- [1, -1, 2.5, :a, "a", <<1::3>>, [1 | 2], {1, [2]}, %{a: 1}, self()] do
        assert fun.(arg) == fun.(arg)
        assert fun.(arg) == other_fun.(arg)
      end
    end

    test "different args reach every outcome" do
      outcomes = {{:value, 1}, {:value, 2}, {:value, 3}, {:value, 4}}

      arg_lists = [
        Enum.to_list(-20..-1),
        Enum.to_list(1..20),
        Enum.map(1..20, &(&1 / 4)),
        Enum.map(?a..?t, &<<&1>>),
        Enum.map(0..15, &<<&1::4>>),
        Enum.map(1..20, &[&1]),
        Enum.map(1..20, &[0 | &1]),
        Enum.map(1..20, &{&1, :a}),
        Enum.map(0..20, fn size -> Map.new(1..size//1, &{&1, &1}) end),
        [:a, :b, :c, :d, :e, :f, :g, :h, :i, :j, :k, :l]
      ]

      for args <- arg_lists do
        results = MapSet.new(args, build(1, outcomes))
        assert results == MapSet.new(1..4)
      end
    end

    test "maps of the same size give the same outcome" do
      outcomes = Enum.map(1..97, &{:value, &1})
      fun = build(1, List.to_tuple(outcomes))

      assert fun.(%{a: 1, b: 2}) == fun.(%{"c" => 3, 4 => 5})
    end
  end

  describe "made?/1" do
    test "is true for a built fun of each arity" do
      for arity <- 0..max_arity(), do: assert(made?(build(arity, {:args})))
    end

    test "is false for any other term" do
      for term <- [fn -> :a end, &MadeFun.build/2, :a, {build(0, {:args})}],
          do: refute(made?(term))
    end
  end

  describe "outcomes/1" do
    test "returns the outcomes of a fun of each arity" do
      outcomes = {{:value, build(0, {:args})}, :args, {:raise, :exit}}

      for arity <- 0..max_arity(), do: assert(outcomes(build(arity, outcomes)) == outcomes)
    end

    test "raises for any other fun" do
      for fun <- [fn -> :a end, &MadeFun.build/2] do
        assert_raise ArgumentError, ~r/^not a made-up fun: /, fn -> outcomes(fun) end
      end
    end
  end
end
