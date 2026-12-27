defmodule HologramFeatureTests.StringPatternsPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  js_import from: "./javascript_interop/helpers.mjs", as: :helpers

  route "/string-patterns"

  layout HologramFeatureTests.Components.DefaultLayout

  # The args are kept in the state, so the compiler can't tell what the calls are given.
  state :empty_pattern, :string

  state :invalid_replacement, :atom

  state :patterns, :any

  state :replacement, :string

  state :result, :any

  state :subject, :string

  def init(_params, component, _server) do
    put_state(component,
      empty_pattern: "",
      invalid_replacement: :invalid,
      patterns: ["-", "é"],
      replacement: "+",
      result: nil,
      subject: "a-bé-c"
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="replace_list"> Replace list </button>
      <button $click="replace_empty"> Replace empty </button>
      <button $click="replace_regex"> Replace regex </button>
      <button $click="replace_with_function"> Replace with function </button>
      <button $click="replace_compiled"> Replace compiled </button>
      <button $click="replace_with_waiting_function"> Replace with waiting function </button>
      <button $click="replace_with_invalid"> Replace with invalid </button>
      <button $click="contains_compiled"> Contains compiled </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:contains_compiled, _params, component) do
    %{empty_pattern: empty_pattern, patterns: patterns, subject: subject} = component.state
    compiled = :binary.compile_pattern(patterns)

    result = {String.contains?(subject, compiled), String.contains?(empty_pattern, compiled)}

    put_state(component, :result, result)
  end

  def action(:replace_compiled, _params, component) do
    %{patterns: patterns, replacement: replacement, subject: subject} = component.state
    compiled = :binary.compile_pattern(patterns)

    put_state(component, :result, String.replace(subject, compiled, replacement))
  end

  def action(:replace_empty, _params, component) do
    %{empty_pattern: pattern, replacement: replacement, subject: subject} = component.state

    put_state(component, :result, String.replace(subject, pattern, replacement))
  end

  def action(:replace_list, _params, component) do
    %{patterns: patterns, replacement: replacement, subject: subject} = component.state

    put_state(component, :result, String.replace(subject, patterns, replacement))
  end

  def action(:replace_regex, _params, component) do
    %{replacement: replacement, subject: subject} = component.state

    result = String.replace(subject, ~r/-(\w)/u, replacement <> "[\\1]")

    put_state(component, :result, result)
  end

  def action(:replace_with_function, _params, component) do
    %{patterns: patterns, replacement: replacement, subject: subject} = component.state

    result =
      String.replace(subject, patterns, fn match -> replacement <> match <> replacement end)

    put_state(component, :result, result)
  end

  def action(:replace_with_invalid, _params, component) do
    %{invalid_replacement: replacement, patterns: patterns, subject: subject} = component.state

    put_state(component, :result, String.replace(subject, patterns, replacement))
  end

  def action(:replace_with_waiting_function, _params, component) do
    %{patterns: patterns, subject: subject} = component.state

    result =
      String.replace(subject, patterns, fn match ->
        :helpers
        |> JS.call(:promiseSum, [byte_size(match), 10])
        |> Task.await()
        |> Integer.to_string()
      end)

    put_state(component, :result, result)
  end
end
