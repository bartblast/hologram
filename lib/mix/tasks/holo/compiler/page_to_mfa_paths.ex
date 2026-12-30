defmodule Mix.Tasks.Holo.Compiler.PageToMfaPaths do
  @moduledoc """
  Prints paths from page entry MFAs to the given destination MFA.

  ## Examples

      $ mix holo.compiler.page_to_mfa_paths MyPageModule "{MyModule, :my_fun, 2}"

  Where `MyPageModule` is the name of the page module and
  `{MyModule, :my_fun, 2}` is the destination MFA.

  Prints nothing when the page's bundle doesn't have the destination MFA. A printed path can go
  through a `:gated_call` vertex, a call that only some option values need, even when the page has
  the function because of another path. The reflection functions of an Ecto schema count as being in
  the bundle even when the page leaves them out because none of its dynamic calls can need them.
  """

  use Mix.Task

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Digraph

  @requirements ["app.config"]

  @doc false
  # Prints the paths from the given page's entry MFAs to the destination MFA, on the graph that
  # Hologram.Compiler.build_bundle_pages_graph!/1 returns.
  @spec print_paths(module, mfa, CallGraph.t()) :: :ok
  def print_paths(page_module, dest_mfa, call_graph) do
    graph = CallGraph.get_graph(call_graph)
    module_info_plt = CallGraph.module_info_plt(call_graph)

    server_only_functions = call_graph.server_only_functions

    page_mfas =
      CallGraph.list_page_mfas(graph, page_module, PLT.start(), module_info_plt,
        server_only_functions: server_only_functions
      )

    if dest_mfa in page_mfas do
      # The page's bundle has nothing because of a function that only the server can run, so no path goes
      # through one.
      client_graph = Digraph.remove_vertices(graph, MapSet.to_list(server_only_functions))

      page_module
      |> CallGraph.list_page_entry_mfas(module_info_plt)
      |> Enum.each(&print_shortest_path(client_graph, &1, dest_mfa))
    end

    :ok
  end

  @doc false
  @impl Mix.Task
  def run([page_module_arg, dest_mfa_arg]) do
    page_module = String.to_existing_atom("Elixir." <> page_module_arg)
    {dest_mfa, _binding} = Code.eval_string(dest_mfa_arg)
    {call_graph, _gate} = Compiler.build_bundle_pages_graph!(PLT.start())

    print_paths(page_module, dest_mfa, call_graph)
  end

  defp print_shortest_path(graph, entry_mfa, dest_mfa) do
    shortest_path = Digraph.shortest_path(graph, entry_mfa, dest_mfa)

    if shortest_path do
      # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
      IO.puts("\n#{inspect(entry_mfa)} -> #{inspect(dest_mfa)}\n#{inspect(shortest_path)}\n")
    end
  end
end
