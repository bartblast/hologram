defmodule Hologram.Template.PropReadsTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Template.PropReads

  alias Hologram.Template
  alias Hologram.Test.Fixtures.Template.Module1
  alias Hologram.Test.Fixtures.Template.Module6
  alias Hologram.Test.Fixtures.Template.Module7
  alias Hologram.Test.Fixtures.Template.Module8
  alias Hologram.Test.Fixtures.Template.Module9

  # What is recorded for each prop that isn't a framework name, in template order: its name (or
  # :spread) with the recorded reads, or with nil when nothing is recorded.
  defp reads(markup, unrecorded_names \\ []) do
    recorded_ast =
      markup
      |> Template.dom_ast()
      |> record(unrecorded_names)

    {_ast, reads} =
      Macro.prewalk(recorded_ast, [], fn
        {:{}, _meta, [type, _tag, props, _children]} = node, acc
        when type in [:component, :dynamic_tag] ->
          {node, acc ++ Enum.flat_map(props, &prop_reads/1)}

        node, acc ->
          {node, acc}
      end)

    reads
  end

  defp prop_reads({"$" <> _name, _value}), do: []

  defp prop_reads({name, _value}), do: [{name, nil}]

  defp prop_reads({:{}, _meta, ["$" <> _name, _value, _modifiers]}), do: []

  defp prop_reads({:{}, _meta, [name, _value, reads]}), do: [{name, reads}]

  describe "record/2, expressions" do
    test "a plain field" do
      assert reads("<MyComponent a={@x} />") == [{"a", [:x]}]
    end

    test "a field read through vars" do
      assert reads("<MyComponent a={vars.x} />") == [{"a", [:x]}]
    end

    test "a field of a field" do
      assert reads("<MyComponent a={@x.y.z} />") == [{"a", [:x]}]
    end

    test "fields inside a call, sorted and each once" do
      assert reads("<MyComponent a={Enum.filter(@y, &(&1.price < @x and &1 in @y))} />") == [
               {"a", [:x, :y]}
             ]
    end

    test "a field inside an anonymous function" do
      assert reads("<MyComponent a={fn z -> z + @x end} />") == [{"a", [:x]}]
    end

    test "a field inside an interpolated string" do
      assert reads(~S'<MyComponent a={"b#{@x}"} />') == [{"a", [:x]}]
    end

    test "fields in a map, a keyword list and a tuple" do
      assert reads("<MyComponent a={%{k: @x}} b={k: @y} c={@z, 1} />") == [
               {"a", [:x]},
               {"b", [:y]},
               {"c", [:z]}
             ]
    end

    test "fields in several parts of a value" do
      assert reads(~s'<MyComponent a="b{@x}c{@y}" />') == [{"a", [:x, :y]}]
    end

    test "a field in a spread" do
      assert reads("<MyComponent ...{@x} b={1} ...{%{a: @y}} />") == [
               {:spread, [:x]},
               {"b", nil},
               {:spread, [:y]}
             ]
    end

    test "cid" do
      assert reads("<MyComponent cid={@x} />") == [{"cid", [:x]}]
    end

    test "no field" do
      assert reads(~s'<MyComponent a="b" c={1 + 2} d={Enum.map([1], fn y -> y end)} />') == [
               {"a", nil},
               {"c", nil},
               {"d", nil}
             ]
    end

    test "a readiness check" do
      assert reads("<MyComponent a={ready?(:x)} b={ready?(@y)} />") == [{"a", nil}, {"b", [:y]}]
    end
  end

  describe "record/2, whole vars" do
    test "passed on" do
      assert reads("<MyComponent a={vars} b={@x} />") == [{"a", :all}, {"b", [:x]}]
    end

    test "inside a call, next to a field" do
      assert reads("<MyComponent a={my_fun(vars, @x)} />") == [{"a", :all}]
    end

    test "in a spread" do
      assert reads("<MyComponent ...{vars} />") == [{:spread, :all}]
    end

    test "read by a key" do
      assert reads("<MyComponent a={vars[:x]} />") == [{"a", :all}]
    end

    test "updated" do
      assert reads("<MyComponent a={%{vars | x: 1}} />") == [{"a", :all}]
    end

    test "taken by binding and dbg/0" do
      assert reads(
               "<MyComponent a={binding()} b={Kernel.binding()} c={dbg()} d={Kernel.dbg()} />"
             ) ==
               [{"a", :all}, {"b", :all}, {"c", :all}, {"d", :all}]
    end

    test "not taken by a piped dbg" do
      markup =
        "<MyComponent a={@x |> dbg()} b={@y |> Kernel.dbg()} c={@x |> Map.get(@y) |> dbg() |> length()} />"

      assert reads(markup) == [{"a", [:x]}, {"b", [:y]}, {"c", [:x, :y]}]
    end

    test "not taken by dbg/1" do
      assert reads("<MyComponent a={dbg(@x)} b={Kernel.dbg(1)} />") == [{"a", [:x]}, {"b", nil}]
    end

    test "are all the fields even when all names are unrecorded" do
      assert reads("<MyComponent a={vars} />", [:x]) == [{"a", :all}]
    end
  end

  describe "record/2, unrecorded names" do
    test "only such a name read" do
      assert reads("<MyComponent a={@x} ...{@x} />", [:x]) == [{"a", nil}, {:spread, nil}]
    end

    test "such a name read next to another one" do
      assert reads("<MyComponent a={@x + @y} />", [:x]) == [{"a", [:y]}]
    end

    test "a loop over such a name" do
      assert reads("{%for y <- @x}<MyComponent a={y} />{/for}", [:x]) == [{"a", nil}]
    end

    test "leave the DOM as it is when no other name is read" do
      ast =
        Template.dom_ast(
          "<MyComponent a={@x} b={1}>{%if @x}<div c={@y}>{@z}</div>{/if}</MyComponent>"
        )

      assert record(ast, [:x]) == ast
    end
  end

  describe "record/2, loops" do
    test "a loop variable" do
      assert reads("{%for y <- @x}<MyComponent a={y.id} b={1} />{/for}") == [
               {"a", [:x]},
               {"b", nil}
             ]
    end

    test "a loop variable next to a field" do
      assert reads("{%for y <- @x}<MyComponent a={y + @z} />{/for}") == [{"a", [:x, :z]}]
    end

    test "a loop variable outside its loop" do
      assert reads("{%for y <- @x}<MyComponent a={y} />{/for}<MyComponent a={y} />") == [
               {"a", [:x]},
               {"a", nil}
             ]
    end

    test "variables of a pattern" do
      assert reads("{%for %{k: [y | _], l: {z, w}} <- @x}<MyComponent a={y} b={z} c={w} />{/for}") ==
               [{"a", [:x]}, {"b", [:x]}, {"c", [:x]}]
    end

    test "pinned variables and the variables of a guard" do
      markup =
        "{%for v <- @v}{%for {^v, y} when y > v <- @x}<MyComponent a={v} b={y} />{/for}{/for}"

      assert reads(markup) == [{"a", [:v]}, {"b", [:x]}]
    end

    test "a guard on a plain variable in a loop with several generators" do
      assert reads("{%for y when y > 1 <- @x, z <- @z}<MyComponent a={y} b={z} />{/for}") == [
               {"a", [:x]},
               {"b", [:z]}
             ]
    end

    test "a bitstring generator" do
      assert reads("{%for <<y::8, z::size(y) <- @x>>}<MyComponent a={y} b={z} />{/for}") == [
               {"a", [:x]},
               {"b", [:x]}
             ]
    end

    test "a bitstring generator with a size bound around it" do
      assert reads("{%for w <- @w, <<y::size(w) <- @x>>}<MyComponent a={y} />{/for}") == [
               {"a", [:w, :x]}
             ]
    end

    test "a bitstring pattern with a size bound around it" do
      assert reads("{%for w <- @w, <<y::size(w)>> <- @x}<MyComponent a={y} />{/for}") == [
               {"a", [:w, :x]}
             ]
    end

    test "a map pattern with a pinned key" do
      assert reads("{%for k <- @k, %{^k => y} <- @x}<MyComponent a={y} />{/for}") == [
               {"a", [:k, :x]}
             ]
    end

    test "a generator over the variable of an earlier one" do
      assert reads("{%for y <- @x, z <- y.items}<MyComponent a={z} />{/for}") == [{"a", [:x]}]
    end

    test "a variable matched in a filter" do
      assert reads("{%for y <- @x, z = y.id + @w}<MyComponent a={y} b={z} />{/for}") == [
               {"a", [:x]},
               {"b", [:w, :x]}
             ]
    end

    test "a variable matched in a generator's source" do
      assert reads("{%for y <- (z = @x)}<MyComponent a={z} b={y} />{/for}") == [
               {"a", [:x]},
               {"b", [:x]}
             ]
    end

    test "a filter alone doesn't count" do
      assert reads("{%for y <- @x, @z}<MyComponent a={y} />{/for}") == [{"a", [:x]}]
    end

    test "a generator over the whole vars" do
      assert reads("{%for {_k, y} <- vars}<MyComponent a={y} />{/for}") == [{"a", :all}]
    end

    test "a nested loop" do
      markup = """
      {%for y <- @x}
        {%for z <- y.items}
          <MyComponent a={y} b={z} c={z + @w} />
        {/for}
      {/for}
      """

      assert reads(markup) == [{"a", [:x]}, {"b", [:x]}, {"c", [:w, :x]}]
    end

    test "a loop variable named vars" do
      assert reads("{%for vars <- @x}<MyComponent a={@y} b={vars} />{/for}") == [
               {"a", [:x]},
               {"b", [:x]}
             ]
    end

    test "a nested loop's variable takes the place of an outer one of the same name" do
      markup = """
      {%for y <- @x}
        {%for y <- @z}<MyComponent a={y} />{/for}
        {%for y <- [1]}<MyComponent b={y} />{/for}
        <MyComponent c={y} />
      {/for}
      """

      assert reads(markup) == [{"a", [:z]}, {"b", nil}, {"c", [:x]}]
    end

    test "a generator over an outer variable of the same name" do
      assert reads("{%for y <- @x}{%for y <- y}<MyComponent a={y} />{/for}{/for}") == [
               {"a", [:x]}
             ]
    end
  end

  describe "record/2, conditions" do
    test "both branches" do
      assert reads("{%if @z}<MyComponent a={@x} />{%else}<MyComponent b={@y} />{/if}") == [
               {"a", [:x]},
               {"b", [:y]}
             ]
    end

    test "a variable matched in the condition" do
      assert reads("{%if y = @x.item}<MyComponent a={y} />{/if}<MyComponent b={y} />") == [
               {"a", [:x]},
               {"b", nil}
             ]
    end

    test "a variable destructured in the condition" do
      assert reads("{%if destructure([y], @x)}<MyComponent a={y} />{/if}") == [{"a", [:x]}]
    end

    test "a variable matched in the condition adds to an outer one of the same name" do
      assert reads("{%for y <- @x}{%if y = @z || y}<MyComponent a={y} />{/if}{/for}") == [
               {"a", [:x, :z]}
             ]
    end
  end

  describe "record/2, nodes" do
    test "slot content" do
      assert reads("<MyComponent><div><MyComponent a={@x} /></div></MyComponent>") == [
               {"a", [:x]}
             ]
    end

    test "slot content in a loop" do
      assert reads("{%for y <- @x}<MyComponent><MyComponent a={y} /></MyComponent>{/for}") == [
               {"a", [:x]}
             ]
    end

    test "a loop in slot content" do
      assert reads("<MyComponent>{%for y <- @x}<MyComponent a={y} />{/for}</MyComponent>") == [
               {"a", [:x]}
             ]
    end

    test "a public comment" do
      assert reads("<!-- <MyComponent a={@x} /> --><MyComponent b={@y} />") == [{"b", [:y]}]
    end

    test "a dynamic tag, with its children" do
      assert reads("<{@t} a={@x} ...{@y}><MyComponent b={@z} /></{@t}>") == [
               {"a", [:x]},
               {:spread, [:y]},
               {"b", [:z]}
             ]
    end

    test "an element's attributes" do
      ast = Template.dom_ast(~s'<div a={@x} ...{@y} $click="my_action">{@z}</div>')

      assert record(ast, []) == ast
    end

    test "framework names" do
      ast =
        Template.dom_ast(
          ~s'{%for z <- @z}<{@t} $key={z} $click={@y} $click.debounce={:my_action, z: z}></{@t}>{/for}'
        )

      assert record(ast, []) == ast
    end
  end

  describe "record_in_module/2" do
    test "a component records props and derived fields, not state, and fields declared below" do
      vars = %{items: [1], count: 2, total: 3, label: "Total: 3"}

      assert [
               {:component, Module1,
                [
                  {"a", [expression: {[1]}], [:items]},
                  {"b", [expression: {2}]},
                  {"c", [expression: {5}], [:total]},
                  {"d", [expression: {^vars}], :all},
                  {"e", [expression: {"Total: 3"}], [:label]},
                  {:spread, {[1]}, [:items]}
                ], children}
             ] = Module6.template().(vars)

      assert [
               [
                 {:loop_item, {1},
                  [{:component, Module1, [{"a", [expression: {1}], [:items]}], []}]}
               ]
             ] = Enum.filter(children, &is_list/1)
    end

    test "a component with a colocated template knows the state declared anywhere" do
      assert [
               {:component, Module1,
                [
                  {"a", [expression: {1}], [:item]},
                  {"b", [expression: {2}]},
                  {"c", [expression: {3}], [:label]}
                ], []}
             ] = Module9.template().(%{item: 1, count: 2, label: 3})
    end

    test "a page records derived fields, not params or state" do
      assert [
               {:component, Module1,
                [
                  {"a", [expression: {1}]},
                  {"b", [expression: {2}]},
                  {"c", [expression: {"Label 1"}], [:label]}
                ], []}
             ] = Module7.template().(%{id: 1, count: 2, label: "Label 1"})
    end

    test "a module without fields records nothing" do
      vars = %{x: 1}

      assert [{:component, Module1, [{"a", [expression: {1}]}, {"b", [expression: {^vars}]}], []}] =
               Module8.template().(vars)
    end

    test "no module" do
      ast = Template.dom_ast("<MyComponent a={@x} />")

      assert record_in_module(ast, nil) == ast
    end

    test "a module that is compiled already" do
      ast = Template.dom_ast("<MyComponent a={@x} />")

      assert record_in_module(ast, __MODULE__) == ast
    end
  end
end
