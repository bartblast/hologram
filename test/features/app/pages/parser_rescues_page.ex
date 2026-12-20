defmodule HologramFeatureTests.ParserRescuesPage do
  use Hologram.Page

  route "/parser-rescues"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run"> Run </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:run, _params, component) do
    result =
      Enum.map(["5 + 5h", "foo(", "(1]"], fn source ->
        try do
          Code.eval_string(source)
        rescue
          SyntaxError -> :syntax_error
          TokenMissingError -> :token_missing_error
          MismatchedDelimiterError -> :mismatched_delimiter_error
        end
      end)

    put_state(component, :result, result)
  end
end
