defmodule Hologram.Router.Helpers do
  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Reflection
  alias Hologram.Router.PathSegment

  @doc """
  Retrieves the asset path, including the digest, for the specified static file within the static directory.
  If there's no corresponding entry for the provided static file, the static file path itself will be returned.
  """
  @spec asset_path(String.t()) :: String.t()
  def asset_path(static_path) do
    case AssetPathRegistry.lookup(static_path) do
      {:ok, asset_path} ->
        asset_path

      :error ->
        raise Hologram.AssetNotFoundError, "there is no such asset: \"#{static_path}\""
    end
  end

  @doc """
  Returns the relative URL of a chunk's JavaScript bundle, named by the digest of its content.
  Mirrored by `PageCode.chunkBundlePath` in `assets/js/page_code.mjs`.
  """
  @spec chunk_bundle_path(String.t()) :: String.t()
  def chunk_bundle_path(chunk_digest) do
    "/hologram/chunk-#{chunk_digest}.js"
  end

  @doc """
  Returns the relative URL of a page's JavaScript bundle, named by the page module and the digest of
  its content. Mirrored by `PageCode.pageBundlePath` in `assets/js/page_code.mjs`.
  """
  @spec page_bundle_path(module, String.t()) :: String.t()
  def page_bundle_path(page_module, page_digest) do
    "/hologram/page-#{Reflection.module_name(page_module)}-#{page_digest}.js"
  end

  @doc """
  Builds relative URL for the given page module or a tuple of a page module and params.
  """
  @spec page_path(module | tuple) :: String.t()

  def page_path({module, params}) do
    page_path(module, params)
  end

  def page_path(module) do
    page_path(module, [])
  end

  @doc """
  Builds relative URL for the given page module and params.

  Params the route names go into the path. The page's other params go into the query string, sorted
  by name. A query param that isn't given, is nil or "", or equals its default is left out, so the
  page takes its default.

  A route param of "." or ".." is written with a "~" in front, because browsers drop such path
  segments, and the page gets the value itself.

  Raises if the page module is an error page, which has no route, if a route param or a query param
  without a default isn't given or is nil or "", if a param isn't declared by the page, or if a
  given value isn't an atom, float, integer or string.
  """
  @spec page_path(module, keyword | map) :: String.t()

  def page_path(page_module, params) when is_map(params) do
    page_path(page_module, Map.to_list(params))
  end

  def page_path(page_module, params) do
    declared_params = page_module.__params__()
    route = route!(page_module)
    route_param_names = route_param_names(route)
    initial_acc = {params, route, []}

    {remaining_params, path, query_params} =
      Enum.reduce(
        declared_params,
        initial_acc,
        &process_param(&1, &2, page_module, params, route_param_names)
      )

    ensure_no_extra_params!(remaining_params, page_module)

    path <> build_query_string(query_params)
  end

  @doc """
  Returns the names of the params the given route names, in the order they appear in it.

  ## Examples

      iex> route_param_names("/posts/:id/comments/:comment_id")
      [:id, :comment_id]
  """
  @spec route_param_names(String.t()) :: list(atom)
  def route_param_names(route) do
    route
    |> :binary.split("/", [:global])
    |> collect_route_param_names()
  end

  defp collect_route_param_names([]), do: []

  # A route is a string written in the page's source, so its param names are a fixed set and don't
  # grow the atom table at runtime. A route segment that names no declared param has no atom yet.
  # sobelow_skip ["DOS.StringToAtom"]
  defp collect_route_param_names([":" <> name | segments]) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    [String.to_atom(name) | collect_route_param_names(segments)]
  end

  defp collect_route_param_names([_segment | segments]) do
    collect_route_param_names(segments)
  end

  # The values whose text is empty, which the server takes as missing.
  defp blank?(value), do: value == nil or value == ""

  defp build_query_string([]), do: ""

  defp build_query_string(query_params) do
    "?" <> encode_query_params(:lists.sort(query_params))
  end

  # -0.0 == 0.0 and -0.0 == 0, but -0.0 casts back with its sign, so a zero is the default only when
  # the signs match. An integer 0 counts as positive.
  defp default?(value, default)
       when is_number(value) and is_number(default) and value == 0 and default == 0 do
    negative_zero?(value) == negative_zero?(default)
  end

  defp default?(value, default) do
    # page_path/2 doesn't cast, so page: "1" is the default 1 too.
    value == default or
      ((is_binary(default) or is_number(default) or is_atom(default)) and
         to_string(value) == to_string(default))
  end

  defp encode_param_value(value) do
    value
    |> to_string()
    |> URI.encode(&URI.char_unreserved?/1)
  end

  defp encode_query_params([{key, value}]), do: encode_query_param(key, value)

  defp encode_query_params([{key, value} | query_params]) do
    encode_query_param(key, value) <> "&" <> encode_query_params(query_params)
  end

  defp encode_query_param(key, value) do
    encode_param_value(key) <> "=" <> encode_param_value(value)
  end

  defp ensure_no_extra_params!([], _page_module), do: :ok

  defp ensure_no_extra_params!(remaining_params, page_module) do
    {key, _value} = hd(remaining_params)

    raise ArgumentError,
          ~s/page "#{Reflection.module_name(page_module)}" doesn't expect "#{key}" param/
  end

  # So that a link with such a value fails when it's built, rather than having whatever text
  # to_string/1 makes of the value in its URL.
  defp ensure_param_value_type!(value) do
    if not (is_atom(value) or is_float(value) or is_integer(value) or is_binary(value)) do
      raise ArgumentError,
            "invalid param value type (only atom, float, integer and string types are allowed), got: " <>
              inspect(value)
    end

    :ok
  end

  defp ensure_query_param_not_blank!(value, key, page_module) do
    case value do
      nil -> raise_missing_param!(key, page_module, ", got nil")
      "" -> raise_missing_param!(key, page_module, ~s(, got ""))
      _value -> :ok
    end
  end

  # Checks the text rather than value === -0.0, since this runs on the client too, where the
  # transpiled === doesn't tell the two zeros apart.
  defp negative_zero?(value) do
    is_float(value) and :erlang.float_to_binary(value, [:short]) == "-0.0"
  end

  defp process_param(
         {key, _type, opts},
         {params_acc, path_acc, query_acc},
         page_module,
         original_params,
         route_param_names
       ) do
    new_params = Keyword.drop(params_acc, [key])

    if :lists.member(key, route_param_names) do
      {new_params, put_route_param(path_acc, key, original_params, page_module), query_acc}
    else
      {new_params, path_acc, put_query_param(query_acc, key, opts, original_params, page_module)}
    end
  end

  defp put_query_param(query_acc, key, opts, params, page_module) do
    case {:lists.keyfind(key, 1, params), :lists.keyfind(:default, 1, opts)} do
      {{_key, value}, {:default, default}} ->
        put_query_param_with_default(query_acc, key, value, default)

      {{_key, value}, false} ->
        ensure_query_param_not_blank!(value, key, page_module)
        ensure_param_value_type!(value)
        [{key, value} | query_acc]

      {false, {:default, _default}} ->
        query_acc

      {false, false} ->
        raise_missing_param!(key, page_module, "")
    end
  end

  defp put_query_param_with_default(query_acc, key, value, default) do
    if blank?(value) do
      query_acc
    else
      ensure_param_value_type!(value)

      if default?(value, default) do
        query_acc
      else
        [{key, value} | query_acc]
      end
    end
  end

  defp put_route_param(path, key, params, page_module) do
    value =
      case :lists.keyfind(key, 1, params) do
        {_key, value} -> value
        false -> nil
      end

    if blank?(value) do
      raise_missing_param!(key, page_module, "")
    end

    ensure_param_value_type!(value)

    param_segment = ":#{key}"
    encoded_value = PathSegment.encode(value)

    path
    |> :binary.split("/", [:global])
    |> Enum.map_join("/", fn segment ->
      if segment == param_segment, do: encoded_value, else: segment
    end)
  end

  defp raise_missing_param!(key, page_module, suffix) do
    raise ArgumentError,
          ~s'page "#{Reflection.module_name(page_module)}" expects "#{key}" param#{suffix}'
  end

  # A loaded page with no route is an error page. The route is called rather than looked for with
  # function_exported?/3, because a live reload can unload a page at any moment, and a call loads it
  # again. A page that can't be loaded, because a recompile removed its beam, keeps its own error. Nor
  # can __error_statuses__/0 be looked for, because the client doesn't have it on the pages that only
  # link to the error page.
  defp route!(page_module) do
    page_module.__route__()
  rescue
    error in UndefinedFunctionError ->
      if match?(%{module: ^page_module, function: :__route__, arity: 0}, error) and
           Code.ensure_loaded?(page_module) do
        message = ~s/error page "#{Reflection.module_name(page_module)}" has no route/
        reraise ArgumentError, [message: message], __STACKTRACE__
      else
        reraise error, __STACKTRACE__
      end
  end
end
