defmodule Hologram.Template do
  @moduledoc """
  Templates: the `~HOLO` sigil for writing a component's or a page's template, and `trust_html/1`,
  which marks HTML for a template to output as markup. Both are imported into every component and
  page. Other modules call `Hologram.Template.trust_html/1`.
  """

  alias Hologram.Compiler.AST
  alias Hologram.Template.DOM
  alias Hologram.Template.Parser
  alias Hologram.Template.PropReads
  alias Hologram.Template.Tokenizer
  alias Hologram.Template.TrustedHTML

  @typedoc false
  @type source :: %{file: String.t(), line: pos_integer, module: module | nil}

  # Builds DOM AST from the given template markup, e.g. dom_ast("<div>content</div>"). The source,
  # when given, names the file and the module the markup is written in and the file line its first
  # line is on, so that an error about a tag can say where the tag is.
  @doc false
  @spec dom_ast(String.t(), source | nil) :: AST.t()
  def dom_ast(markup, source \\ nil) do
    {tags, lines} =
      markup
      |> String.trim()
      |> Tokenizer.tokenize()
      |> Parser.parse()

    first_line = if source, do: source.line, else: 1
    leading_newline_count = count_leading_newlines(markup)
    file_lines = Enum.map(lines, &(&1 + first_line - 1 + leading_newline_count))

    DOM.build_ast(tags, lines: file_lines, source: source)
  end

  @doc ~S'''
  Builds a template from the given markup.

  ## Examples

      ~HOLO"""
      <p>Hello, {@name}!</p>
      """
  '''
  defmacro sigil_HOLO({:<<>>, meta, [markup]}, _modifiers) do
    # A heredoc's content starts on the line after the one its opening delimiter is on.
    first_line = if meta[:indentation], do: __CALLER__.line + 1, else: __CALLER__.line

    build_holo_sigil_ast(markup, caller_source(__CALLER__, first_line), __CALLER__)
  end

  defmacro sigil_HOLO(markup, _modifiers) do
    build_holo_sigil_ast(markup, caller_source(__CALLER__, __CALLER__.line), __CALLER__)
  end

  # Builds the template of a colocated .holo file, the markup read from the file at the given path,
  # relative to the current directory.
  @doc false
  defmacro __colocated_template__(markup, path) do
    source = %{file: path, line: 1, module: __CALLER__.module}

    build_holo_sigil_ast(markup, source, __CALLER__)
  end

  @doc """
  Marks the given HTML, a string or iodata, as trusted, so a template outputs it as markup instead
  of escaping it.

  Interpolated as an element's content, as in `{@body}`, the HTML goes on the page inline among
  its siblings, with no wrapper element. Malformed markup, like an unclosed or a stray tag, is
  fixed first. Interpolating it where markup can't go raises, for example in an attribute, in a
  `<script>`, `<style>`, `<textarea>` or `<title>` element, or inside an HTML comment. If the HTML
  isn't valid where it's placed, like a `<div>` inside a `<p>`, rendering raises a
  `Hologram.MisuseError`, on the server and in the browser. If the browser still moves part of it
  when it loads the page, which takes broken HTML like a link inside another link, the client
  raises.

  `trust_html/1` doesn't sanitize the HTML you give it. If users wrote any of it, sanitize it before
  you mark it. Script elements are removed, so they never run, but that isn't sanitizing. Event
  handler attributes and `javascript:` URLs stay, and only Hologram's default Content Security
  Policy keeps them from running.

  ## Examples

      iex> trust_html("<p>Hello</p>")
      %Hologram.Template.TrustedHTML{html: "<p>Hello</p>"}

      iex> trust_html(["<p>", "Hello", "</p>"])
      %Hologram.Template.TrustedHTML{html: "<p>Hello</p>"}
  """
  @spec trust_html(iodata) :: TrustedHTML.t()
  def trust_html(html) when is_binary(html), do: %TrustedHTML{html: html}

  def trust_html(html) when is_list(html), do: %TrustedHTML{html: IO.iodata_to_binary(html)}

  def trust_html(html) do
    raise ArgumentError, "trust_html/1 takes a string or iodata, got: #{inspect(html)}"
  end

  defp build_holo_sigil_ast(markup, source, env) do
    dom_ast = dom_ast(markup, source)

    validate_no_element_lookup(dom_ast, env)

    recorded_dom_ast = PropReads.record_in_module(dom_ast, env.module)

    quote do
      fn var!(vars) ->
        # Fixes unused var warning
        # credo:disable-for-next-line Credo.Check.Consistency.UnusedVariableNames
        _ = var!(vars)
        unquote(recorded_dom_ast)
      end
    end
  end

  defp caller_source(env, first_line) do
    %{file: Path.relative_to_cwd(env.file), line: first_line, module: env.module}
  end

  # The newlines String.trim/1 removed from the start of the markup, which the parser's lines
  # don't count.
  defp count_leading_newlines(markup) do
    leading_size = byte_size(markup) - byte_size(String.trim_leading(markup))

    markup
    |> binary_part(0, leading_size)
    |> :binary.matches("\n")
    |> length()
  end

  # A template renders on the server too, where JS.element/1 returns a placeholder, and in the
  # browser the element it would look up may not exist until the render that names it is done. Any
  # arity counts, so a pipe into it and a capture of it are caught too, called through an alias or
  # an import alike.
  defp validate_no_element_lookup(dom_ast, env) do
    Macro.prewalk(dom_ast, fn node ->
      if element_lookup?(node, env) do
        raise Hologram.CompileError, message: element_lookup_message(env.module)
      end

      node
    end)
  end

  defp element_lookup?(
         {{:., _dot_meta, [{:__aliases__, _alias_meta, _parts} = alias_ast, :element]}, _meta,
          _args},
         env
       ) do
    Macro.expand(alias_ast, env) == Hologram.JS
  end

  # A capture of an imported function holds its name the way a variable is held, so it's matched
  # with the capture around it, which leaves a variable named element divided by 1 alone.
  defp element_lookup?(
         {:&, _meta, [{:/, _slash_meta, [{:element, _name_meta, context}, 1]}]},
         env
       )
       when is_atom(context) do
    {:function, Hologram.JS} in Macro.Env.lookup_import(env, {:element, 1})
  end

  defp element_lookup?({:element, _meta, args}, env) when is_list(args) do
    {:function, Hologram.JS} in Macro.Env.lookup_import(env, {:element, 1})
  end

  defp element_lookup?(_node, _env), do: false

  defp element_lookup_message(module) do
    template = if module, do: "the template of #{inspect(module)}", else: "a template"

    "JS.element/1 can't be called in #{template} - a template also renders on the server, " <>
      "and in the browser the element it names may not exist yet, so pass the ref itself, " <>
      "like scroll_ref={:feed}, and look the element up in an action"
  end
end
