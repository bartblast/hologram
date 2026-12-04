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

      `Phoenix.Token` and `Plug.Crypto` write the terms they sign or encrypt without the option, and
      have no way to pass it. Tokens should be signed with
      `Hologram.Commons.CryptographicUtils.sign_token/3`:

          # preferred

          CryptographicUtils.sign_token(key_base, salt, data)

          # NOT preferred

          Phoenix.Token.sign(key_base, salt, data)

      The check only sees these modules under their full names, not aliased ones.
      """
    ]

  @functions [:term_to_binary, :term_to_iovec]
  @token_functions [:encrypt, :sign]
  @token_modules [[:Phoenix, :Token], [:Plug, :Crypto]]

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

  defp pinned?([_term, opts]) when is_list(opts), do: {:minor_version, 2} in opts

  defp pinned?(_args), do: false

  defp token_issue_for(ctx, meta, module, function) do
    call = "#{Enum.join(module, ".")}.#{function}"

    format_issue(ctx,
      message:
        "Use `CryptographicUtils.sign_token/3` instead of #{call}, which can't pin the binary format.",
      trigger: call,
      line_no: meta[:line]
    )
  end

  # A piped term becomes the first argument, so the options are always the second one.
  defp walk(
         {:|>, _pipe_meta, [term, {{:., _dot_meta, [:erlang, function]} = dot, meta, args}]},
         ctx
       )
       when function in @functions do
    walk({dot, meta, [term | args]}, ctx)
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

  defp walk(
         {{:., _dot_meta, [{:__aliases__, _alias_meta, module}, function]}, meta, _args} = ast,
         ctx
       )
       when module in @token_modules and function in @token_functions do
    {ast, put_issue(ctx, token_issue_for(ctx, meta, module, function))}
  end

  defp walk(ast, ctx), do: {ast, ctx}
end
