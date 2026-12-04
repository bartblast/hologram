defmodule Hologram.Credo.PinnedBinaryFormat do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    explanations: [
      check: """
      Terms should be written with a literal `minor_version: 2`.

      Without the option Erlang writes a term in its default binary format, which can change
      between Erlang versions. Digests of the bytes would change with it, and a server on an older
      version may not read what a newer one wrote.

          # preferred

          :erlang.term_to_binary(term, minor_version: 2)

          # NOT preferred

          :erlang.term_to_binary(term)

      The option has to be in a list written in the call itself. The check can't see what
      a variable holds.
      """
    ]

  @functions [:term_to_binary, :term_to_iovec]

  @doc false
  @impl Credo.Check
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    result = Credo.Code.prewalk(source_file, &walk/2, ctx)
    result.issues
  end

  defp issue_for(ctx, meta, function) do
    call = ":erlang.#{function}"

    format_issue(ctx,
      message:
        "Pass `minor_version: 2` to #{call}, so every Erlang version writes the same bytes.",
      trigger: call,
      line_no: meta[:line]
    )
  end

  defp pinned?(args) do
    opts = List.last(args)
    is_list(opts) and {:minor_version, 2} in opts
  end

  # A capture like &:erlang.term_to_binary/1 holds a call with no arguments, so it's reported too.
  defp walk({{:., _dot_meta, [:erlang, function]}, meta, args} = ast, ctx)
       when function in @functions do
    if pinned?(args) do
      {ast, ctx}
    else
      {ast, put_issue(ctx, issue_for(ctx, meta, function))}
    end
  end

  defp walk(ast, ctx), do: {ast, ctx}
end
