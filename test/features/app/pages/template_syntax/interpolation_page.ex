defmodule HologramFeatureTests.TemplateSyntax.InterpolationPage do
  use Hologram.Page

  alias HologramFeatureTests.Components.TemplateSyntax.Component1

  route "/template-syntax/interpolation"

  layout HologramFeatureTests.Components.DefaultLayout

  state :big_float, :float
  state :brace_char, :integer
  state :drive, :string
  state :float, :float
  state :number, :integer
  state :quote_char, :integer
  state :quoted, :string
  state :round_float, :float

  # The values come from state rather than literals, so the template can't fold them into static text.
  def init(_params, component, _server) do
    put_state(component,
      float: 1.0,
      round_float: 1000.0,
      big_float: 1.0e16,
      number: 7,
      drive: "C",
      quote_char: ?",
      brace_char: ?},
      quoted: ~s(a "b")
    )
  end

  def template do
    ~HOLO"""
    <span class="node_1">a{1 + 1}c</span>

    <span class="node_{1 + 1}">xyz</span>

    <span id="string_chars_protocol">{%Version{major: 1, minor: 2, patch: 3}}</span>

    <span id="float_text">{@float}</span>

    <span id="round_float_text">{@round_float}</span>

    <span id="float_attribute" data-value={@big_float}>x</span>

    <span id="float_inspect">{inspect(@big_float)}</span>

    <div id="hash_attribute"><a href="/posts#{@number}">link</a></div>

    <div id="dollar_attribute"><span title="Price: ${@number}">price</span></div>

    <div id="hash_prop"><Component1 my_prop="No. #{@number}" /></div>

    <span id="backslash_text">{@drive <> ":\\"}abc</span>

    <span id="backslash_attribute" data-value={@drive <> ":\\"}>x</span>

    <span id="backslash_block">{%if @drive <> ":\\" == "C:\\"}xyz{/if}</span>

    <span id="quote_char_literal">{@quote_char == ?"}</span>

    <span id="brace_char_literal">{@brace_char == ?}}</span>

    <span id="apostrophe_sigil">{@drive <> ~s( isn't D)}</span>

    <span id="brace_sigil">{Enum.join(~w(a } b) ++ [@drive], "-")}</span>

    <span id="quote_regex">{Regex.match?(~r/ "b/, @quoted)}</span>

    <span id="block_comment">{%if @number == 7 # it's the state's number
    }xyz{/if}</span>
    """
  end
end
