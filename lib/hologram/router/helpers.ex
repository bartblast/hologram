defmodule Hologram.Router.Helpers do
  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Reflection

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
  Mirrored by `#chunkBundlePath` in `assets/js/hologram.mjs`.
  """
  @spec chunk_bundle_path(String.t()) :: String.t()
  def chunk_bundle_path(chunk_digest) do
    "/hologram/chunk-#{chunk_digest}.js"
  end

  @doc """
  Returns the relative URL of a page's JavaScript bundle, named by the page module and the digest of
  its content. Mirrored by `#pageBundlePath` in `assets/js/hologram.mjs`.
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
  Raises if the page module is an error page, which has no route.
  """
  @spec page_path(module, keyword | map) :: String.t()

  def page_path(page_module, params) when is_map(params) do
    page_path(page_module, Map.to_list(params))
  end

  def page_path(page_module, params) do
    required_params = page_module.__params__()
    initial_acc = {params, route!(page_module)}

    {remaining_params, path} =
      Enum.reduce(required_params, initial_acc, &process_param(&1, &2, page_module, params))

    ensure_no_extra_params!(remaining_params, page_module)

    path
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
  defp collect_route_param_names([":" <> name | segments]) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    [String.to_atom(name) | collect_route_param_names(segments)]
  end

  defp collect_route_param_names([_segment | segments]) do
    collect_route_param_names(segments)
  end

  defp encode_param_value(value) do
    value
    |> to_string()
    |> URI.encode(&URI.char_unreserved?/1)
  end

  defp ensure_no_extra_params!([], _page_module), do: :ok

  defp ensure_no_extra_params!(remaining_params, page_module) do
    {key, _value} = hd(remaining_params)

    raise ArgumentError,
          ~s/page "#{Reflection.module_name(page_module)}" doesn't expect "#{key}" param/
  end

  defp ensure_param_exists!(params, key, page_module) do
    if not Keyword.has_key?(params, key) do
      raise ArgumentError,
            ~s'page "#{Reflection.module_name(page_module)}" expects "#{key}" param'
    end
  end

  defp process_param({key, _type, _opts}, {params_acc, path_acc}, page_module, original_params) do
    ensure_param_exists!(params_acc, key, page_module)

    encoded_value = encode_param_value(original_params[key])
    new_path = String.replace(path_acc, ":#{key}", encoded_value)
    new_params = Keyword.drop(params_acc, [key])

    {new_params, new_path}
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
