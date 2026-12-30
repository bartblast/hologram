defmodule HologramFeatureTests.InspectColorsPage do
  use Hologram.Page

  alias HologramFeatureTests.InspectFixtures.PlainStruct

  # Nothing here may use IO.ANSI or dbg. They bring the code that styles the console by themselves,
  # so the tests couldn't show that the syntax_colors option brings it.

  route "/inspect-colors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="custom_fun"> Custom function </button>
      <button $click="custom_reset"> Custom reset </button>
      <button $click="nested_term"> Nested term </button>
      <button $click="print"> Print to console </button>
      <button $click="regex"> Regex </button>
      <button $click="struct"> Struct </button>
      <button $click="unknown_color"> Unknown color </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:custom_fun, _params, component) do
    result = inspect([1, {2, :a}, 3], inspect_fun: &color_tuples/2)

    put_state(component, :result, result)
  end

  def action(:custom_reset, _params, component) do
    result = inspect([1, :a], syntax_colors: [number: :yellow, reset: [:reset, :faint]])

    put_state(component, :result, result)
  end

  def action(:nested_term, _params, component) do
    term = [{:a, 1.5, nil}, %{"b" => true}, [c: ~c"d"], <<1, 171>>]

    result =
      inspect(term,
        syntax_colors: [
          atom: :cyan,
          binary: :light_blue,
          boolean: :magenta,
          charlist: :light_green,
          list: :white,
          map: [:bright, :blue],
          nil: "\e[38;5;208m",
          number: :yellow,
          string: :green,
          tuple: :red
        ]
      )

    put_state(component, :result, result)
  end

  def action(:print, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    IO.inspect({:a, 1.5}, syntax_colors: [atom: :cyan, number: :yellow])

    component
  end

  def action(:regex, _params, component) do
    put_state(component, :result, inspect(~r/a+/i, syntax_colors: [regex: :red]))
  end

  def action(:struct, _params, component) do
    struct = %PlainStruct{size: 1, label: "abc", held_on: ~D[2026-03-01]}

    result =
      inspect(struct, syntax_colors: [atom: :cyan, map: :blue, number: :yellow, string: :green])

    put_state(component, :result, result)
  end

  def action(:unknown_color, _params, component) do
    result =
      try do
        inspect(1, syntax_colors: [number: :my_color])
      rescue
        error in ArgumentError -> Exception.message(error)
      end

    put_state(component, :result, result)
  end

  @doc """
  Prints the numbers in each tuple in yellow, and any other term the default way.
  """
  @spec color_tuples(any, Inspect.Opts.t()) :: Inspect.Algebra.t()
  def color_tuples(tuple, opts) when is_tuple(tuple) do
    Inspect.inspect(tuple, %{opts | syntax_colors: [number: :yellow]})
  end

  def color_tuples(term, opts), do: Inspect.inspect(term, opts)
end
