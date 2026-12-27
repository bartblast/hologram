defmodule Hologram.Template.Parser do
  @moduledoc false

  if Application.compile_env(:hologram, :debug_parser) do
    use Interceptor.Annotated,
      config: %{
        {Hologram.Template.Parser, :parse_tokens, 3} => [
          on_success: {Hologram.Template.Parser, :debug, 3},
          on_error: {Hologram.Template.Parser, :debug, 3}
        ]
      }
  end

  alias Hologram.Commons.StringUtils
  alias Hologram.Template.Helpers
  alias Hologram.Template.Parser
  alias Hologram.Template.Tokenizer
  alias Hologram.TemplateSyntaxError

  # The elements whose content the HTML parser reads as raw text: no markup, no entities, only
  # the element's own end tag ends them. A "<" or ">" inside one is an ordinary character, which
  # is why the text node clauses below let both through while this mode is on.
  #
  # See: https://html.spec.whatwg.org/multipage/syntax.html#raw-text-elements
  @raw_text_elems ~w(script style)

  # The tokens that open a tag, a public comment or a doctype.
  @tag_opening_symbols ~w(< <! <!-- </)

  @block_symbols ["{%raw}", "{/raw}", "{%else}", "{%for", "{/for}", "{%if", "{/if}"]

  @block_between_attributes_details StringUtils.normalize_newlines("""
                                    Reason:
                                    Block between attributes or properties detected.

                                    Hint:
                                    Use an expression as the value instead, e.g. disabled={@locked}.
                                    An attribute is not rendered when its value is nil or false.
                                    """)

  @block_inside_attribute_value_details StringUtils.normalize_newlines("""
                                        Reason:
                                        Block inside attribute or property value detected.

                                        Hint:
                                        Use an expression instead, e.g. class={if @a do "b" end}.
                                        To put a curly bracket in the value as text, escape it: '\\{'.
                                        """)

  @default_error_details StringUtils.normalize_newlines("""
                         Reason:
                         Unknown reason.

                         Hint:
                         Please report that you received this message here: https://github.com/bartblast/hologram/issues
                         and include a markup snippet that will allow us to reproduce the issue.
                         """)

  @dynamic_tag_inside_raw_block_details StringUtils.normalize_newlines("""
                                        Reason:
                                        Dynamic tag inside raw block detected.

                                        Hint:
                                        Remove the parent raw block to use the dynamic tag syntax.
                                        """)

  @unclosed_end_tag_before_tag_details StringUtils.normalize_newlines("""
                                       Reason:
                                       Unclosed end tag.

                                       Hint:
                                       Close the previous tag with '>' character.
                                       """)

  @unclosed_end_tag_details StringUtils.normalize_newlines("""
                            Reason:
                            Unclosed end tag.

                            Hint:
                            Close the end tag with '>' character.
                            """)

  @unclosed_start_tag_before_tag_details StringUtils.normalize_newlines("""
                                         Reason:
                                         Unclosed start tag.

                                         Hint:
                                         Close the previous tag with '>' character.
                                         """)

  @unescaped_lt_char_details StringUtils.normalize_newlines("""
                             Reason:
                             Unescaped '<' character inside text node.

                             Hint:
                             To escape use HTML entity: '&lt;'.
                             """)

  @type parsed_tag ::
          {:block_end
           | :block_start
           | :doctype
           | :end_tag
           | :expression
           | :public_comment_end
           | :public_comment_start
           | :self_closing_tag
           | :start_tag
           | :text, any}

  @type status ::
          :attribute_assignment
          | :attribute_name
          | :block_end
          | :block_start
          | :doctype
          | :end_tag
          | :end_tag_name
          | :expression
          | :text
          | :start_tag
          | :start_tag_name

  @type tag_name :: String.t() | {:expression, String.t()}

  defmodule Context do
    @moduledoc false

    defstruct attribute_name: nil,
              attribute_value: [],
              attributes: [],
              block_name: nil,
              block_parent_node_type: nil,
              delimiter_stack: [],
              line: 1,
              lines?: false,
              node_type: :text,
              prev_status: nil,
              processed_tags: [],
              processed_tokens: [],
              raw?: false,
              script_or_style?: false,
              tag_line: 1,
              tag_lines: [],
              tag_name: nil,
              token_buffer: []

    @type attribute_value_part :: list({:expression | :text, String.t()})

    @type delimiter ::
            :backtick
            | :curly_bracket
            | :double_quote
            | :elixir_interpolation
            | :javascript_interpolation
            | :single_quote

    @type node_type ::
            :attribute
            | :block
            | :dynamic_end_tag
            | :dynamic_start_tag
            | :public_comment
            | :spread
            | :tag
            | :text

    @type t :: %__MODULE__{
            attribute_name: String.t() | nil,
            attribute_value: list(attribute_value_part),
            attributes: list({String.t(), list(attribute_value_part())} | {:spread, String.t()}),
            block_name: String.t() | nil,
            block_parent_node_type: node_type | nil,
            delimiter_stack: list(delimiter),
            line: pos_integer,
            lines?: boolean,
            node_type: node_type,
            prev_status: Parser.status() | nil,
            processed_tags: list(Parser.parsed_tag()),
            processed_tokens: list(Tokenizer.token()),
            raw?: boolean,
            script_or_style?: boolean,
            tag_line: pos_integer,
            tag_lines: list(pos_integer),
            tag_name: Parser.tag_name() | nil,
            token_buffer: list(Tokenizer.token())
          }
  end

  defguardp is_tag_name_token(type, value)
            when type == :string or (type == :symbol and value == "-")

  @doc """
  Parses tokens into tags, like parse_tokens/1, and also returns the line each tag starts on,
  in a list parallel to the tags.

  A tag starts on the line of its "<", "{" or "<!--". A text tag starts on the line of its first
  non-whitespace character, or of its first character when it's whitespace only.

  ## Examples

      iex> tokens = Tokenizer.tokenize("<div>\\n  abc\\n</div>")
      iex> parse(tokens)
      {[start_tag: {"div", []}, text: "\\n  abc\\n", end_tag: "div"], [1, 2, 3]}
  """
  @spec parse(list(Tokenizer.token())) :: {list(parsed_tag), list(pos_integer)}
  def parse(tokens) do
    parse_tokens(%Context{lines?: true}, :text, tokens)
  end

  @doc """
  Parses markup into tags.

  ## Examples

      iex> markup = "<div id=\"test\"></div>"
      iex> parse_markup(markup)
      [start_tag: {"div", [{"id", [text: "test"]}]}, end_tag: "div"]
  """
  @spec parse_markup(String.t()) :: list(parsed_tag)
  def parse_markup(markup) do
    markup
    |> Tokenizer.tokenize()
    |> parse_tokens()
  end

  @doc """
  Parses tokens into tags.

  ## Examples

      iex> tokens = [
      ...>   symbol: "<",
      ...>   string: "div",
      ...>   whitespace: " ",
      ...>   string: "id",
      ...>   symbol: "=",
      ...>   symbol: "\"",
      ...>   string: "test",
      ...>   symbol: "\"",
      ...>   symbol: ">",
      ...>   symbol: "</",
      ...>   string: "div",
      ...>   symbol: ">"
      ...> ]
      iex> parse_tokens(tokens)
      [start_tag: {"div", [{"id", [text: "test"]}]}, end_tag: "div"]
  """
  @intercept true
  @spec parse_tokens(Context.t(), status, list(Tokenizer.token())) ::
          list(parsed_tag) | {list(parsed_tag), list(pos_integer)}
  def parse_tokens(context \\ %Context{}, status \\ :text, tokens)

  # Note: try to keep the pattern matching order from Hologram.Template.Tokenizer where possible.

  # --- ATTRIBUTE ASSIGNMENT ---

  def parse_tokens(context, :attribute_assignment, [{:symbol, "\""} = token | rest]) do
    context
    |> add_processed_token(token)
    |> set_prev_status(:attribute_assignment)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{raw?: true} = context, :attribute_assignment, [{:symbol, "{"} = token | rest]) do
    node_name = if tag_type(context.tag_name) == :element, do: "attribute", else: "property"

    details =
      StringUtils.normalize_newlines("""
      Reason:
      Expression #{node_name} value inside raw block detected.

      Hint:
      Either wrap the #{node_name} value with double quotes or remove the parent raw block".
      """)

    raise_error(details, context, :attribute_assignment, token, rest)
  end

  def parse_tokens(context, :attribute_assignment, [{:symbol, "{"} = token | rest]) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> set_prev_status(:attribute_assignment)
    |> push_delimiter_stack(:expression)
    |> parse_tokens(:expression, rest)
  end

  def parse_tokens(context, :attribute_assignment, [{:symbol, symbol} = token | rest])
      when symbol in @block_symbols do
    raise_error(
      @block_inside_attribute_value_details,
      context,
      :attribute_assignment,
      token,
      rest
    )
  end

  # --- ATTRIBUTE NAME ---

  def parse_tokens(context, :attribute_name, [{:whitespace, _value} = token | rest]) do
    context
    |> set_attribute_name()
    |> flush_attribute()
    |> add_processed_token(token)
    |> set_prev_status(:attribute_name)
    |> parse_tokens(:start_tag, rest)
  end

  def parse_tokens(context, :attribute_name, [{:symbol, "="} = token | rest]) do
    context
    |> set_attribute_name()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> set_prev_status(:attribute_name)
    |> set_node_type(:attribute)
    |> parse_tokens(:attribute_assignment, rest)
  end

  def parse_tokens(context, :attribute_name, [{:symbol, symbol} = token | rest])
      when symbol in @tag_opening_symbols do
    raise_error(@unclosed_start_tag_before_tag_details, context, :attribute_name, token, rest)
  end

  def parse_tokens(context, :attribute_name, [{:symbol, ">"} = token | rest]) do
    context
    |> set_attribute_name()
    |> flush_attribute()
    |> parse_start_tag_end(token, rest, false)
  end

  def parse_tokens(context, :attribute_name, [{:symbol, "-"} = token | rest]) do
    parse_attribute_name(context, token, rest)
  end

  def parse_tokens(context, :attribute_name, [{:string, _str} = token | rest]) do
    parse_attribute_name(context, token, rest)
  end

  def parse_tokens(context, :attribute_name, [{:symbol, symbol} = token | rest])
      when symbol in @block_symbols do
    raise_error(@block_between_attributes_details, context, :attribute_name, token, rest)
  end

  # --- DOCTYPE ---

  def parse_tokens(context, :doctype, []) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unclosed DOCTYPE declaration.

      Hint:
      Close the DOCTYPE declaration with '>' character.
      """)

    raise_error(details, context, :doctype, nil, [])
  end

  def parse_tokens(context, :doctype, [{:symbol, ">"} = token | rest]) do
    context
    |> add_doctype_declaration()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(context, :doctype, [token | rest]) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_tokens(:doctype, rest)
  end

  # --- END TAG NAME ---

  def parse_tokens(context, :end_tag_name, []) do
    raise_error(@unclosed_end_tag_details, context, :end_tag_name, nil, [])
  end

  def parse_tokens(context, :end_tag_name, [{:symbol, symbol} = token | rest])
      when symbol in @tag_opening_symbols do
    raise_error(@unclosed_end_tag_before_tag_details, context, :end_tag_name, token, rest)
  end

  def parse_tokens(%{tag_name: ""} = context, :end_tag_name, [{:symbol, "-"} = token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Tag names can't start with '-'.

      Hint:
      Tag names must start with a letter.
      """)

    raise_error(details, context, :end_tag_name, token, rest)
  end

  def parse_tokens(
        context,
        :end_tag_name,
        [{first_type, first_value} = token, {second_type, second_value} | _rest] = tokens
      )
      when is_tag_name_token(first_type, first_value) and
             is_tag_name_token(second_type, second_value) do
    context
    |> set_tag_name(context.tag_name <> first_value)
    |> add_processed_token(token)
    |> parse_tokens(:end_tag_name, tl(tokens))
  end

  # Anything else (or no more tokens) -> tag name is complete, transition
  def parse_tokens(context, :end_tag_name, [{type, value} = token | rest])
      when is_tag_name_token(type, value) do
    tag_name = context.tag_name <> value

    context
    |> set_tag_name(tag_name)
    |> maybe_disable_script_or_style_mode(tag_name)
    |> add_processed_token(token)
    |> set_prev_status(:end_tag_name)
    |> parse_tokens(:end_tag, rest)
  end

  def parse_tokens(context, :end_tag_name, [token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Missing end tag name.

      Hint:
      Specify the tag name right after the '</' characters.
      """)

    raise_error(details, context, :end_tag_name, token, rest)
  end

  # --- END TAG ---

  def parse_tokens(context, :end_tag, []) do
    raise_error(@unclosed_end_tag_details, context, :end_tag, nil, [])
  end

  def parse_tokens(context, :end_tag, [{:whitespace, _value} = token | rest]) do
    context
    |> add_processed_token(token)
    |> parse_tokens(:end_tag, rest)
  end

  def parse_tokens(context, :end_tag, [{:symbol, symbol} = token | rest])
      when symbol in @tag_opening_symbols do
    raise_error(@unclosed_end_tag_before_tag_details, context, :end_tag, token, rest)
  end

  def parse_tokens(context, :end_tag, [{:symbol, ">"} = token | rest]) do
    context
    |> add_end_tag()
    |> add_processed_token(token)
    |> set_prev_status(:end_tag)
    |> set_node_type(:text)
    |> parse_tokens(:text, rest)
  end

  # --- EXPRESSION ---

  def parse_tokens(context, :expression, []) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unclosed expression.

      Hint:
      Close the expression with '}' character.
      """)

    raise_error(details, context, :expression, nil, [])
  end

  # Inside a string, backslashes pair up from the left, so the second backslash of a pair doesn't
  # escape what follows it. The tokenizer can't tell, because it doesn't know what is a string.
  def parse_tokens(%{delimiter_stack: [delimiter | _tail]} = context, :expression, [
        {:symbol, "\\"} = token,
        {:symbol, "\\"} = next_token | rest
      ])
      when delimiter in [:double_quote, :single_quote] do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_expression(next_token, rest)
  end

  def parse_tokens(%{delimiter_stack: [delimiter | _tail]} = context, :expression, [
        {:symbol, "\\"} = token,
        {:symbol, "\\" <> char} | rest
      ])
      when delimiter in [:double_quote, :single_quote] do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_expression(token, prepend_unescaped_char(char, rest))
  end

  def parse_tokens(%{delimiter_stack: [delimiter | _tail]} = context, :expression, [
        {:symbol, "\#{"} = token | rest
      ])
      when delimiter in [:double_quote, :single_quote] do
    context
    |> push_delimiter_stack(:elixir_interpolation)
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{delimiter_stack: [:double_quote | _tail]} = context, :expression, [
        {:symbol, "\""} = token | rest
      ]) do
    context
    |> pop_delimiter_stack()
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{delimiter_stack: [:single_quote | _tail]} = context, :expression, [
        {:symbol, "\""} = token | rest
      ]) do
    parse_expression(context, token, rest)
  end

  def parse_tokens(context, :expression, [{:symbol, "\""} = token | rest]) do
    context
    |> push_delimiter_stack(:double_quote)
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{delimiter_stack: [:double_quote | _tail]} = context, :expression, [
        {:symbol, "'"} = token | rest
      ]) do
    parse_expression(context, token, rest)
  end

  def parse_tokens(%{delimiter_stack: [:single_quote | _tail]} = context, :expression, [
        {:symbol, "'"} = token | rest
      ]) do
    context
    |> pop_delimiter_stack()
    |> parse_expression(token, rest)
  end

  def parse_tokens(context, :expression, [{:symbol, "'"} = token | rest]) do
    context
    |> push_delimiter_stack(:single_quote)
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{delimiter_stack: [delimiter | _tail]} = context, :expression, [
        {:symbol, "{"} = token | rest
      ])
      when delimiter in [:double_quote, :single_quote] do
    parse_expression(context, token, rest)
  end

  def parse_tokens(context, :expression, [{:symbol, "{"} = token | rest]) do
    context
    |> push_delimiter_stack(:curly_bracket)
    |> parse_expression(token, rest)
  end

  def parse_tokens(
        %{
          delimiter_stack: [:expression],
          node_type: :attribute,
          prev_status: :attribute_assignment
        } = context,
        :expression,
        [{:symbol, "}"} = token | rest]
      ) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> add_attribute_value_part(:expression)
    |> flush_attribute()
    |> set_prev_status(:expression)
    |> pop_delimiter_stack()
    |> parse_tokens(:start_tag, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression], node_type: :attribute, prev_status: :text} = context,
        :expression,
        [{:symbol, "}"} = token | rest]
      ) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> add_attribute_value_part(:expression)
    |> reset_token_buffer()
    |> set_prev_status(:expression)
    |> pop_delimiter_stack()
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression | _tail], node_type: :block} = context,
        :expression,
        [
          {:symbol, "}"} = token | rest
        ]
      ) do
    context
    |> buffer_token(token)
    |> add_block_start_tag()
    |> add_processed_token(token)
    |> pop_delimiter_stack()
    |> reset_token_buffer()
    |> set_prev_status(:expression)
    |> set_node_type(context.block_parent_node_type)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression], node_type: :dynamic_end_tag} = context,
        :expression,
        [{:symbol, "}"} = token | rest]
      ) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> set_expression_tag_name()
    |> reset_token_buffer()
    |> pop_delimiter_stack()
    |> set_prev_status(:expression)
    |> set_node_type(:text)
    |> parse_tokens(:end_tag, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression], node_type: :dynamic_start_tag} = context,
        :expression,
        [{:symbol, "}"} = token | rest]
      ) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> set_expression_tag_name()
    |> reset_attributes()
    |> reset_token_buffer()
    |> pop_delimiter_stack()
    |> set_prev_status(:expression)
    |> set_node_type(:tag)
    |> parse_tokens(:start_tag, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression], node_type: :spread} = context,
        :expression,
        [{:symbol, "}"} = token | rest]
      ) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> add_spread_attribute()
    |> reset_token_buffer()
    |> pop_delimiter_stack()
    |> set_prev_status(:expression)
    |> set_node_type(:tag)
    |> parse_tokens(:start_tag, rest)
  end

  def parse_tokens(
        %{delimiter_stack: [:expression | _tail], node_type: node_type} = context,
        :expression,
        [
          {:symbol, "}"} = token | rest
        ]
      )
      when node_type == :text or node_type == :public_comment do
    context
    |> buffer_token(token)
    |> add_expression_tag()
    |> pop_delimiter_stack()
    |> add_processed_token(token)
    |> reset_token_buffer()
    |> set_prev_status(:expression)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{delimiter_stack: [:curly_bracket | _tail]} = context, :expression, [
        {:symbol, "}"} = token | rest
      ]) do
    context
    |> pop_delimiter_stack()
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{delimiter_stack: [:elixir_interpolation | _tail]} = context, :expression, [
        {:symbol, "}"} = token | rest
      ]) do
    context
    |> pop_delimiter_stack()
    |> parse_expression(token, rest)
  end

  def parse_tokens(context, :expression, [token | rest]) do
    parse_expression(context, token, rest)
  end

  # --- START TAG NAME ---
  def parse_tokens(%{tag_name: ""} = context, :start_tag_name, [{:symbol, "-"} = token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Tag names can't start with '-'.

      Hint:
      Tag names must start with a letter.
      """)

    raise_error(details, context, :start_tag_name, token, rest)
  end

  def parse_tokens(
        context,
        :start_tag_name,
        [{first_type, first_value} = token, {second_type, second_value} | _rest] = tokens
      )
      when is_tag_name_token(first_type, first_value) and
             is_tag_name_token(second_type, second_value) do
    context
    |> set_tag_name(context.tag_name <> first_value)
    |> add_processed_token(token)
    |> parse_tokens(:start_tag_name, tl(tokens))
  end

  # Anything else (or no more tokens) -> tag name is complete, transition
  def parse_tokens(context, :start_tag_name, [{type, value} = token | rest])
      when is_tag_name_token(type, value) do
    tag_name = context.tag_name <> value

    context
    |> reset_attributes()
    |> set_tag_name(tag_name)
    |> maybe_enable_script_or_style_mode(tag_name)
    |> add_processed_token(token)
    |> set_prev_status(:start_tag_name)
    |> parse_tokens(:start_tag, rest)
  end

  # --- START TAG ---

  def parse_tokens(context, :start_tag, []) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unclosed start tag.

      Hint:
      Close the start tag with '>' character.
      """)

    raise_error(details, context, :start_tag, nil, [])
  end

  def parse_tokens(context, :start_tag, [{:whitespace, _value} = token | rest]) do
    context
    |> add_processed_token(token)
    |> parse_tokens(:start_tag, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, "="} = token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Missing attribute name.

      Hint:
      Specify the attribute name before the '=' character.
      """)

    raise_error(details, context, :start_tag, token, rest)
  end

  # The hint spells out both steps, since the spread syntax it points at is itself rejected inside a
  # raw block.
  def parse_tokens(%{raw?: true} = context, :start_tag, [{:symbol, "{"} = token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unexpected '{' character inside raw block.

      Hint:
      Remove the parent raw block, then prefix the expression with the '...' marker to spread it, e.g. ...{@attrs}.
      """)

    raise_error(details, context, :start_tag, token, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, "{"} = token | rest]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unexpected '{' character.

      Hint:
      To spread attributes or properties prefix the expression with the '...' marker, e.g. ...{@attrs}.
      """)

    raise_error(details, context, :start_tag, token, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, symbol} = token | rest])
      when symbol in @tag_opening_symbols do
    raise_error(@unclosed_start_tag_before_tag_details, context, :start_tag, token, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, symbol} = token | rest])
      when symbol in @block_symbols do
    raise_error(@block_between_attributes_details, context, :start_tag, token, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, "/>"} = token | rest]) do
    parse_start_tag_end(context, token, rest, true)
  end

  def parse_tokens(context, :start_tag, [{:symbol, ">"} = token | rest]) do
    parse_start_tag_end(context, token, rest, false)
  end

  def parse_tokens(%{raw?: false} = context, :start_tag, [
        {:string, "..."} = marker_token,
        {:symbol, "{"} = token | rest
      ]) do
    context
    |> reset_attribute_value()
    |> reset_token_buffer()
    |> add_processed_token(marker_token)
    |> set_prev_status(:start_tag)
    |> set_node_type(:spread)
    |> push_delimiter_stack(:expression)
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{raw?: true} = context, :start_tag, [
        {:string, "..."} = marker_token,
        {:symbol, "{"} = token | rest
      ]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Spread inside raw block detected.

      Hint:
      Remove the parent raw block to use the spread syntax.
      """)

    raise_error(details, context, :start_tag, marker_token, [token | rest])
  end

  def parse_tokens(context, :start_tag, [{:string, _str} = token | rest]) do
    context
    |> reset_attribute_value()
    |> reset_token_buffer()
    |> set_prev_status(:start_tag)
    |> parse_attribute_name(token, rest)
  end

  def parse_tokens(context, :start_tag, [{:symbol, "$"} = token | rest]) do
    context
    |> reset_attribute_value()
    |> reset_token_buffer()
    |> set_prev_status(:start_tag)
    |> parse_attribute_name(token, rest)
  end

  # --- TEXT ---

  def parse_tokens(%{node_type: :public_comment} = context, :text, []) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unclosed public comment.

      Hint:
      Close the public comment with '-->' marker.
      """)

    raise_error(details, context, :text, nil, [])
  end

  def parse_tokens(context, :text, []) do
    context = maybe_add_text_tag(context)
    tags = Enum.reverse(context.processed_tags)

    if context.lines? do
      {tags, Enum.reverse(context.tag_lines)}
    else
      tags
    end
  end

  def parse_tokens(%{node_type: :attribute} = context, :text, [{:symbol, "\""} = token | rest]) do
    context
    |> add_attribute_value_part(:text)
    |> flush_attribute()
    |> add_processed_token(token)
    |> set_prev_status(:text)
    |> set_node_type(:tag)
    |> parse_tokens(:start_tag, rest)
  end

  # The attributes of a script or style tag are read with the script or style mode already on, but
  # quotes are tracked only in the tag's content. In an attribute value they are plain text.
  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: []} = context,
        :text,
        [
          {:symbol, "\""} = token | rest
        ]
      ) do
    context
    |> push_delimiter_stack(:double_quote)
    |> parse_text(token, rest)
  end

  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: [:double_quote | _tail]} =
          context,
        :text,
        [
          {:symbol, "\""} = token | rest
        ]
      ) do
    context
    |> pop_delimiter_stack()
    |> parse_text(token, rest)
  end

  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: []} = context,
        :text,
        [
          {:symbol, "'"} = token | rest
        ]
      ) do
    context
    |> push_delimiter_stack(:single_quote)
    |> parse_text(token, rest)
  end

  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: [:single_quote | _tail]} =
          context,
        :text,
        [
          {:symbol, "'"} = token | rest
        ]
      ) do
    context
    |> pop_delimiter_stack()
    |> parse_text(token, rest)
  end

  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: []} = context,
        :text,
        [
          {:symbol, "`"} = token | rest
        ]
      ) do
    context
    |> push_delimiter_stack(:backtick)
    |> parse_text(token, rest)
  end

  def parse_tokens(
        %{node_type: :text, script_or_style?: true, delimiter_stack: [:backtick | _tail]} =
          context,
        :text,
        [
          {:symbol, "`"} = token | rest
        ]
      ) do
    context
    |> pop_delimiter_stack()
    |> parse_text(token, rest)
  end

  def parse_tokens(context, :text, [{:symbol, "\\{"} = token | rest]) do
    context
    |> buffer_token({:symbol, "{"})
    |> add_processed_token(token)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{node_type: :text, script_or_style?: false} = context, :text, [
        {:symbol, "<!--"} = token | rest
      ]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_public_comment_start_tag()
    |> add_processed_token(token)
    |> set_node_type(:public_comment)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{node_type: :public_comment} = context, :text, [
        {:symbol, "<!--"} | [{:symbol, ">"} | rest]
      ]) do
    parse_tokens(context, :text, [{:symbol, "<!"} | [{:symbol, "-->"} | rest]])
  end

  def parse_tokens(%{node_type: :public_comment} = context, :text, [
        {:symbol, "<!--"} = token | rest
      ]) do
    parse_text(context, token, rest)
  end

  def parse_tokens(%{node_type: :text, script_or_style?: false} = context, :text, [
        {:symbol, "<!"} = token_1 | rest_1
      ]) do
    case rest_1 do
      [{:string, str} = token_2 | rest_2] ->
        if String.downcase(str) == "doctype" do
          context
          |> mark_tag_line()
          |> maybe_add_text_tag()
          |> reset_token_buffer()
          |> add_processed_token(token_1)
          |> add_processed_token(token_2)
          |> parse_tokens(:doctype, rest_2)
        else
          raise_error(@unescaped_lt_char_details, context, :text, token_1, rest_1)
        end

      _fallback ->
        raise_error(@unescaped_lt_char_details, context, :text, token_1, rest_1)
    end
  end

  def parse_tokens(%{node_type: :public_comment} = context, :text, [
        {:symbol, "-->"} = token | rest
      ]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_public_comment_end_tag()
    |> add_processed_token(token)
    |> set_node_type(:text)
    |> parse_tokens(:text, rest)
  end

  # An attribute value is a list of text and expressions, so there's nowhere to put a block. Inside a
  # raw block the block symbols are text, except for the one that ends the raw block.
  def parse_tokens(%{node_type: :attribute, raw?: false} = context, :text, [
        {:symbol, symbol} = token | rest
      ])
      when symbol in ["{%raw}", "{%else}", "{%for", "{/for}", "{%if", "{/if}"] do
    raise_error(@block_inside_attribute_value_details, context, :text, token, rest)
  end

  def parse_tokens(%{node_type: :attribute, raw?: true} = context, :text, [
        {:symbol, "{/raw}"} = token | rest
      ]) do
    raise_error(@block_inside_attribute_value_details, context, :text, token, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{%raw}"} = token | rest]) do
    context
    |> mark_tag_line()
    |> add_processed_token(token)
    |> add_processed_tag({:block_start, "raw"})
    |> enable_raw_mode()
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{raw?: true} = context, :text, [{:symbol, "{/raw}"} = token | rest]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> add_processed_tag({:block_end, "raw"})
    |> disable_raw_mode()
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{%else}"} = token | rest]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> add_processed_token(token)
    |> add_processed_tag({:block_start, "else"})
    |> reset_token_buffer()
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{%for"} = token | rest]) do
    parse_block_start(context, "for", token, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{/for}"} = token | rest]) do
    parse_block_end(context, "for", token, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{%if"} = token | rest]) do
    parse_block_start(context, "if", token, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{/if}"} = token | rest]) do
    parse_block_end(context, "if", token, rest)
  end

  # The "#" or "$" is text, and the "{" after it starts an expression the way any other does.
  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "\#{"} | rest]) do
    parse_text(context, {:symbol, "#"}, [{:symbol, "{"} | rest])
  end

  # The attributes of a script or style tag are read with the script or style mode already on, but
  # "${" is JavaScript's own interpolation only in the tag's content.
  def parse_tokens(%{raw?: false, node_type: :attribute} = context, :text, [
        {:symbol, "${"} | rest
      ]) do
    parse_text(context, {:symbol, "$"}, [{:symbol, "{"} | rest])
  end

  def parse_tokens(%{raw?: false, script_or_style?: false} = context, :text, [
        {:symbol, "${"} | rest
      ]) do
    parse_text(context, {:symbol, "$"}, [{:symbol, "{"} | rest])
  end

  def parse_tokens(%{raw?: false, node_type: :attribute} = context, :text, [
        {:symbol, "{"} = token | rest
      ]) do
    context
    |> add_attribute_value_part(:text)
    |> reset_token_buffer()
    |> set_prev_status(:text)
    |> push_delimiter_stack(:expression)
    |> parse_expression(token, rest)
  end

  def parse_tokens(%{raw?: false} = context, :text, [{:symbol, "{"} = token | rest]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> set_prev_status(:text)
    |> push_delimiter_stack(:expression)
    |> parse_expression(token, rest)
  end

  def parse_tokens(context, :text, [{:symbol, "\\}"} = token | rest]) do
    context
    |> buffer_token({:symbol, "}"})
    |> add_processed_token(token)
    |> parse_tokens(:text, rest)
  end

  def parse_tokens(
        %{script_or_style?: true, delimiter_stack: [delimiter | _tail]} = context,
        :text,
        [
          {:symbol, "</"} = token | rest
        ]
      )
      when delimiter in [:backtick, :double_quote, :single_quote] do
    parse_text(context, token, rest)
  end

  # Dynamic end tags are recognized inside a script or style, just like static end tags are.
  def parse_tokens(%{node_type: :text, raw?: false} = context, :text, [
        {:symbol, "</"} = token,
        {:symbol, "{"} = expression_token | rest
      ]) do
    parse_dynamic_tag_name(context, :dynamic_end_tag, token, expression_token, rest)
  end

  def parse_tokens(%{node_type: :text, raw?: true} = context, :text, [
        {:symbol, "</"} = token,
        {:symbol, "{"} = expression_token | rest
      ]) do
    raise_error(
      @dynamic_tag_inside_raw_block_details,
      context,
      :text,
      token,
      [expression_token | rest]
    )
  end

  def parse_tokens(%{node_type: :text} = context, :text, [{:symbol, "</"} = token | rest]) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> set_prev_status(:text)
    |> set_tag_name("")
    |> parse_tokens(:end_tag_name, rest)
  end

  def parse_tokens(%{node_type: :text, raw?: false, script_or_style?: false} = context, :text, [
        {:symbol, "<"} = token,
        {:symbol, "{"} = expression_token | rest
      ]) do
    parse_dynamic_tag_name(context, :dynamic_start_tag, token, expression_token, rest)
  end

  def parse_tokens(%{node_type: :text, raw?: true, script_or_style?: false} = context, :text, [
        {:symbol, "<"} = token,
        {:symbol, "{"} = expression_token | rest
      ]) do
    raise_error(
      @dynamic_tag_inside_raw_block_details,
      context,
      :text,
      token,
      [expression_token | rest]
    )
  end

  def parse_tokens(%{node_type: :text, script_or_style?: false} = context, :text, [
        {:symbol, "<"} = token | [{next_type, next_value} | _tokens] = rest
      ])
      when is_tag_name_token(next_type, next_value) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> set_prev_status(:text)
    |> set_node_type(:tag)
    |> set_tag_name("")
    |> parse_tokens(:start_tag_name, rest)
  end

  def parse_tokens(%{node_type: :text, script_or_style?: false} = context, :text, [
        {:symbol, "<"} = token | rest
      ]) do
    raise_error(@unescaped_lt_char_details, context, :text, token, rest)
  end

  def parse_tokens(%{node_type: :text, script_or_style?: false} = context, :text, [
        {:symbol, ">"} = token | rest
      ]) do
    details =
      StringUtils.normalize_newlines("""
      Reason:
      Unescaped '>' character inside text node.

      Hint:
      To escape use HTML entity: '&gt;'.
      """)

    raise_error(details, context, :text, token, rest)
  end

  def parse_tokens(context, :text, [token | rest]) do
    parse_text(context, token, rest)
  end

  # These two cases shouldn't happen once we've got template syntax errors covered.

  def parse_tokens(context, type, [token | rest]) do
    raise_error(@default_error_details, context, type, token, rest)
  end

  def parse_tokens(context, type, []) do
    raise_error(@default_error_details, context, type, nil, [])
  end

  @doc """
  Prints debug info for intercepted parse/3 calls.
  """
  @spec debug({module, atom, list}, list | %{__struct__: FunctionClauseError}, integer) :: :ok
  def debug({_module, _function, [context, status, tokens] = _args}, result, _start_timestamp) do
    # credo:disable-for-lines:13 /Credo.Check.Refactor.IoPuts|Credo.Check.Warning.IoInspect/
    IO.puts("\nPARSER..................................\n")
    IO.puts("context")
    IO.inspect(context)
    IO.puts("")
    IO.puts("status")
    IO.inspect(status)
    IO.puts("")
    IO.puts("tokens")
    IO.inspect(tokens)
    IO.puts("")
    IO.puts("result")
    IO.inspect(result)
    IO.puts("\n........................................\n")
  end

  defp add_attribute_value_part(context, type) do
    part = {type, encode_tokens(context.token_buffer)}
    %{context | attribute_value: [part | context.attribute_value]}
  end

  defp add_block_start_tag(context) do
    expression = encode_tokens(context.token_buffer)
    new_tag = {:block_start, {context.block_name, expression}}
    add_processed_tag(context, new_tag)
  end

  defp add_block_end_tag(context, block_name) do
    new_tag = {:block_end, block_name}
    add_processed_tag(context, new_tag)
  end

  defp add_doctype_declaration(%{token_buffer: token_buffer} = context) do
    content =
      token_buffer
      |> encode_tokens()
      |> String.trim()

    new_tag = {:doctype, content}

    add_processed_tag(context, new_tag)
  end

  defp add_end_tag(context) do
    new_tag = {:end_tag, context.tag_name}
    add_processed_tag(context, new_tag)
  end

  defp add_expression_tag(%{token_buffer: token_buffer} = context) do
    new_tag = {:expression, encode_tokens(token_buffer)}
    add_processed_tag(context, new_tag)
  end

  defp add_processed_tag(context, tag, line \\ nil) do
    %{
      context
      | processed_tags: [tag | context.processed_tags],
        tag_lines: [line || context.tag_line | context.tag_lines]
    }
  end

  # Every token the parser consumes passes through here, so this is where lines are counted.
  # Only LF counts, so a CRLF line ending counts once (the tokenizer emits CR and LF separately).
  defp add_processed_token(context, {:whitespace, "\n"} = token) do
    %{context | line: context.line + 1, processed_tokens: [token | context.processed_tokens]}
  end

  defp add_processed_token(%{processed_tokens: processed_tokens} = context, token) do
    %{context | processed_tokens: [token | processed_tokens]}
  end

  defp add_public_comment_end_tag(context) do
    add_processed_tag(context, :public_comment_end)
  end

  defp add_public_comment_start_tag(context) do
    add_processed_tag(context, :public_comment_start)
  end

  defp add_self_closing_tag(context) do
    attributes = Enum.reverse(context.attributes)
    new_tag = {:self_closing_tag, {context.tag_name, attributes}}
    add_processed_tag(context, new_tag)
  end

  defp add_spread_attribute(%{token_buffer: token_buffer} = context) do
    new_attr = {:spread, encode_tokens(token_buffer)}
    %{context | attributes: [new_attr | context.attributes]}
  end

  defp add_start_tag(context) do
    attributes = Enum.reverse(context.attributes)
    new_tag = {:start_tag, {context.tag_name, attributes}}
    add_processed_tag(context, new_tag)
  end

  defp buffer_token(%{token_buffer: token_buffer} = context, token) do
    %{context | token_buffer: [token | token_buffer]}
  end

  defp disable_raw_mode(context) do
    %{context | raw?: false}
  end

  defp disable_script_or_style_mode(context) do
    %{context | script_or_style?: false}
  end

  defp enable_raw_mode(context) do
    %{context | raw?: true}
  end

  defp enable_script_or_style_mode(context) do
    %{context | script_or_style?: true}
  end

  defp encode_tokens(tokens) do
    tokens
    |> Enum.reverse()
    |> join_tokens()
  end

  defp escape_non_printable_chars(str) do
    str
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
    |> String.replace("\t", "\\t")
  end

  defp flush_attribute(context) do
    new_attr = {context.attribute_name, Enum.reverse(context.attribute_value)}

    %{
      context
      | attribute_name: nil,
        attribute_value: [],
        attributes: [new_attr | context.attributes]
    }
  end

  defp join_tokens(tokens) do
    Enum.map_join(tokens, "", fn {_type, value} -> value end)
  end

  # A tag's line is the line its opening token sits on. Attribute values are parsed in the text
  # status too, so an expression symbol inside one doesn't move the line of its tag.
  defp mark_tag_line(%{node_type: :attribute} = context), do: context

  defp mark_tag_line(context) do
    %{context | tag_line: context.line}
  end

  defp maybe_add_text_tag(%{token_buffer: token_buffer} = context) do
    if Enum.any?(token_buffer) do
      text_tag = {:text, encode_tokens(token_buffer)}
      add_processed_tag(context, text_tag, text_line(context))
    else
      context
    end
  end

  defp maybe_disable_script_or_style_mode(context, tag_name) when tag_name in @raw_text_elems do
    disable_script_or_style_mode(context)
  end

  defp maybe_disable_script_or_style_mode(context, _tag_name), do: context

  defp maybe_enable_script_or_style_mode(context, tag_name) when tag_name in @raw_text_elems do
    enable_script_or_style_mode(context)
  end

  defp maybe_enable_script_or_style_mode(context, _tag_name), do: context

  defp parse_attribute_name(context, token, rest) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_tokens(:attribute_name, rest)
  end

  defp parse_block_end(context, block_name, token, rest) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> add_processed_token(token)
    |> set_prev_status(:text)
    |> add_block_end_tag(block_name)
    |> set_prev_status(:block_end)
    |> reset_token_buffer()
    |> parse_tokens(:text, rest)
  end

  defp parse_block_start(context, block_name, token, rest) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> add_processed_token(token)
    |> push_delimiter_stack(:expression)
    |> set_block_parent_node_type()
    |> set_node_type(:block)
    |> set_block_name(block_name)
    |> reset_token_buffer()
    |> buffer_token({:symbol, "{"})
    |> set_prev_status(:block_start)
    |> parse_tokens(:expression, rest)
  end

  defp parse_dynamic_tag_name(context, node_type, token, expression_token, rest) do
    context
    |> mark_tag_line()
    |> maybe_add_text_tag()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> set_prev_status(:text)
    |> set_node_type(node_type)
    |> push_delimiter_stack(:expression)
    |> parse_expression(expression_token, rest)
  end

  defp parse_expression(context, token, rest) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_tokens(:expression, rest)
  end

  defp parse_start_tag_end(context, token, rest, self_closing?) do
    add_tag_fun =
      if self_closing? || void_element?(context.tag_name) do
        &add_self_closing_tag/1
      else
        &add_start_tag/1
      end

    context
    |> add_tag_fun.()
    |> reset_token_buffer()
    |> add_processed_token(token)
    |> set_prev_status(:start_tag)
    |> set_node_type(:text)
    |> parse_tokens(:text, rest)
  end

  defp parse_text(context, token, rest) do
    context
    |> buffer_token(token)
    |> add_processed_token(token)
    |> parse_tokens(:text, rest)
  end

  defp pop_delimiter_stack(%{delimiter_stack: [_head | tail]} = context) do
    %{context | delimiter_stack: tail}
  end

  defp prepend_unescaped_char("#", [{:symbol, "{"} | rest]) do
    [{:symbol, "\#{"} | rest]
  end

  defp prepend_unescaped_char(char, rest) do
    [{:symbol, char} | rest]
  end

  defp push_delimiter_stack(context, delimiter) do
    %{context | delimiter_stack: [delimiter | context.delimiter_stack]}
  end

  defp raise_error(details, %{processed_tokens: processed_tokens} = context, status, token, rest) do
    encoded_tokens = encode_tokens(processed_tokens)
    encoded_tokens_len = String.length(encoded_tokens)

    prev_fragment =
      if encoded_tokens_len > 20 do
        String.slice(encoded_tokens, -20..-1)
      else
        encoded_tokens
      end

    escaped_prev_fragment = escape_non_printable_chars(prev_fragment)
    prev_fragment_len = String.length(escaped_prev_fragment)
    indent = String.duplicate(" ", prev_fragment_len)

    current_fragment =
      token
      |> List.wrap()
      |> encode_tokens()
      |> escape_non_printable_chars()

    next_fragment =
      rest
      |> join_tokens()
      |> String.slice(0, 20)
      |> escape_non_printable_chars()

    message =
      StringUtils.normalize_newlines("""


      #{details}
      #{escaped_prev_fragment}#{current_fragment}#{next_fragment}
      #{indent}^

      status = #{inspect(status)}

      token = #{inspect(token)}

      context = #{inspect(context)}
      """)

    raise TemplateSyntaxError, message: message
  end

  defp reset_attribute_value(context) do
    %{context | attribute_value: []}
  end

  defp reset_attributes(context) do
    %{context | attributes: []}
  end

  defp reset_token_buffer(context) do
    %{context | token_buffer: []}
  end

  defp set_attribute_name(context) do
    %{context | attribute_name: encode_tokens(context.token_buffer)}
  end

  defp set_block_name(context, name) do
    %{context | block_name: name}
  end

  # A block's start is read as a node of its own, so the node it sits in is kept to go back to once
  # the start ends.
  defp set_block_parent_node_type(%{node_type: node_type} = context) do
    %{context | block_parent_node_type: node_type}
  end

  defp set_expression_tag_name(%{token_buffer: token_buffer} = context) do
    set_tag_name(context, {:expression, encode_tokens(token_buffer)})
  end

  defp set_node_type(context, type) do
    %{context | node_type: type}
  end

  defp set_prev_status(context, status) do
    %{context | prev_status: status}
  end

  defp set_tag_name(context, name) do
    %{context | tag_name: name}
  end

  # Dynamic tag names resolve to either kind only at runtime - the element wording is the neutral one.
  defp tag_type({:expression, _source}), do: :element

  defp tag_type(tag_name), do: Helpers.tag_type(tag_name)

  # The buffered text ends on the current line, since the clauses that end a text tag haven't
  # consumed the next token yet. Counting back the newlines from the text's first non-whitespace
  # token (or its first token, when it's whitespace only) gives the line the text starts on.
  defp text_line(%{line: line, token_buffer: token_buffer}) do
    tokens = Enum.reverse(token_buffer)

    counted_tokens =
      case Enum.drop_while(tokens, &whitespace_token?/1) do
        [] -> tokens
        non_whitespace_start -> non_whitespace_start
      end

    line - Enum.count(counted_tokens, &(&1 == {:whitespace, "\n"}))
  end

  # The tokenizer gives a form feed, which HTML counts as whitespace, as a string token.
  defp whitespace_token?({:whitespace, _value}), do: true

  defp whitespace_token?({:string, value}), do: String.trim_leading(value, "\f") == ""

  defp whitespace_token?(_token), do: false

  defp void_element?({:expression, _source}), do: false

  defp void_element?(tag_name), do: Helpers.void_element?(tag_name)
end
