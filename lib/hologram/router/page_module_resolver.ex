defmodule Hologram.Router.PageModuleResolver do
  @moduledoc false

  use GenServer

  alias Hologram.Commons.PLT
  alias Hologram.Reflection
  alias Hologram.Router.SearchTree

  @doc """
  Returns the path of the dump file the page module resolver reads the pages, their routes and the
  error pages' statuses from.
  """
  @callback dump_path() :: String.t()

  @doc """
  Returns the key of the persistent term used by the page module resolver registered process.
  """
  @callback persistent_term_key() :: any

  @doc """
  Starts page module resolver process.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link([]) do
    GenServer.start_link(__MODULE__, nil)
  end

  @impl GenServer
  def init(nil) do
    populate_persistent_term()
    {:ok, nil}
  end

  @doc """
  Returns the implementation of the page module resolver's dump path: the module info PLT dump the
  compiler writes at the end of every compile, which records every page and its route, or its statuses
  when it is an error page.
  """
  @spec dump_path() :: String.t()
  def dump_path do
    Path.join([Reflection.build_dir(), Reflection.module_info_plt_dump_file_name()])
  end

  @doc """
  Returns the implementation of the page module resolver's persistent term key.
  """
  @spec persistent_term_key() :: any
  def persistent_term_key do
    __MODULE__
  end

  @doc """
  Reloads the persistent term that stores the search tree and the error pages used for page module
  resolving.
  """
  @spec reload :: :ok
  def reload do
    populate_persistent_term()
  end

  @doc """
  Given a request path it returns the page module that handles it.
  """
  @spec resolve(String.t()) :: module
  def resolve(request_path) do
    {search_tree, _error_pages} = :persistent_term.get(impl().persistent_term_key())

    SearchTree.match_route(search_tree, request_path)
  end

  @doc """
  Given the status of an error response it returns the error page module that is shown for it: the one
  that names the status, or else the one that names `:any`. Returns nil when there is no such error page.
  """
  @spec resolve_error_page(pos_integer) :: module | nil
  def resolve_error_page(status) do
    {_search_tree, error_pages} = :persistent_term.get(impl().persistent_term_key())

    error_pages[status] || error_pages[:any]
  end

  defp add_error_page(error_pages, error_statuses, page_module) do
    error_statuses
    |> List.wrap()
    |> Enum.reduce(error_pages, &Map.put(&2, &1, page_module))
  end

  defp add_page(page_module, info, {search_tree, error_pages}) do
    if error_statuses = error_statuses(page_module, info) do
      {search_tree, add_error_page(error_pages, error_statuses, page_module)}
    else
      route = info[:route] || page_module.__route__()
      {SearchTree.add_route(search_tree, route, page_module), error_pages}
    end
  end

  # The pages, their routes and the error pages' statuses come from the compiler's dump, so no module
  # is asked whether it is a page, which would read the BEAM of every module that is not loaded, at
  # boot and on every reload. Each page is loaded, as the route calls this replaces did: requests turn
  # names from the browser into existing atoms only, and a page's names exist once its module is
  # loaded. A page whose module cannot be loaded (its BEAM gone since the dump) is left out. What the
  # dump does not hold (a route built at runtime, with interpolation say) is asked from the loaded page.
  defp build_lookup_data do
    plt = PLT.start()

    try do
      plt
      |> PLT.load(impl().dump_path())
      |> PLT.get_all()
      |> Enum.reduce({%SearchTree.Node{}, %{}}, fn
        {page_module, %{page?: true} = info}, acc ->
          if Code.ensure_loaded?(page_module) do
            add_page(page_module, info, acc)
          else
            acc
          end

        _other, acc ->
          acc
      end)
    after
      PLT.stop(plt)
    end
  end

  # The statuses of an error page, nil for a page with a route. A page whose entry holds neither is
  # asked.
  defp error_statuses(page_module, info) do
    cond do
      info[:error_statuses] -> info[:error_statuses]
      info[:route] -> nil
      function_exported?(page_module, :__error_statuses__, 0) -> page_module.__error_statuses__()
      true -> nil
    end
  end

  defp impl do
    Application.get_env(:hologram, :page_module_resolver_impl, __MODULE__)
  end

  defp populate_persistent_term do
    lookup_data = build_lookup_data()
    persistent_term_key = impl().persistent_term_key()

    :persistent_term.put(persistent_term_key, lookup_data)
  end
end
