defmodule Hologram.Compiler.ServerOnlyFunctions do
  @moduledoc false

  # The functions that can only do their work on the server, because they need a socket, a database
  # connection or an HTTP server. A page that reaches one still builds, unlike a page that reaches a
  # function of Hologram.Compiler.CallGraph.server_only_mfas/0.
  #
  # Ecto is not a dependency of Hologram, so its module is reached through ecto_repo/0, since neither the
  # compiler nor Dialyzer can see it in a build without Ecto.
  #
  # WARNING: a change of the modules, the exempt functions or the rules for Ecto repos needs a bump of the
  # call graph's @dump_version (see the warning in Hologram.Compiler.CallGraph), because the entries of a
  # kept module info dump hold the functions that the previous code listed (see
  # Hologram.Reflection.beam_info/1).

  alias Hologram.Commons.PLT
  alias Hologram.Reflection

  @compile {:no_warn_undefined, Ecto.Repo}

  # The callbacks of Ecto.Repo that need no database.
  @ecto_repo_exempt_callbacks [
    __adapter__: 0,
    config: 0,
    default_options: 1,
    get_dynamic_repo: 0,
    init: 2,
    load: 2,
    prepare_query: 3,
    prepare_transaction: 2,
    put_dynamic_repo: 1
  ]

  # What ecto_sql defines in a repo with a SQL adapter. They aren't callbacks of Ecto.Repo.
  @ecto_sql_functions [
    disconnect_all: 1,
    disconnect_all: 2,
    explain: 2,
    explain: 3,
    query: 1,
    query: 2,
    query: 3,
    query!: 1,
    query!: 2,
    query!: 3,
    query_many: 1,
    query_many: 2,
    query_many: 3,
    query_many!: 1,
    query_many!: 2,
    query_many!: 3,
    to_sql: 2,
    to_sql: 3
  ]

  # The functions that every version of ecto_sql defines in a repo with a SQL adapter.
  @ecto_sql_markers [query: 3, query!: 3, to_sql: 2]

  # Postgrex's and DBConnection's struct and error modules are left out, since they reach the browser as
  # data.
  @elixir_modules [
    Bandit,
    DBConnection,
    Postgrex,
    Postgrex.Notifications,
    Postgrex.ReplicationConnection,
    Postgrex.SimpleConnection,
    ThousandIsland
  ]

  @erlang_modules [:cowboy, :gen_sctp, :gen_tcp, :gen_udp, :ranch, :socket, :ssl]

  # The functions that only return a fixed value or turn a value into another one, so they work on the
  # client. :ssl.append_cipher_suites/2 and :ssl.prepend_cipher_suites/2 aren't among them, since with
  # filters they ask the crypto library what it supports.
  @exempt_helpers %{
    :gen_sctp => [error_string: 1],
    :ssl => [format_error: 1, str_to_suite: 1, suite_to_openssl_str: 1, suite_to_str: 1],
    DBConnection => [available_connection_options: 0, available_start_options: 0],
    Postgrex.ReplicationConnection => [decode_lsn: 1, encode_lsn: 1]
  }

  # The functions that the compilers generate. Macros are exempt too (see generated?/1).
  @generated_functions [
    __info__: 1,
    __struct__: 0,
    __struct__: 1,
    behaviour_info: 1,
    module_info: 0,
    module_info: 1
  ]

  @modules @elixir_modules ++ @erlang_modules

  @doc """
  Returns true if a module with the given exports and attributes is an Ecto repo. The attributes have the
  shape that `:beam_lib` gives, with one `:behaviour` entry that holds a list.
  """
  @spec ecto_repo?([{atom, arity}], keyword) :: boolean
  def ecto_repo?(exports, attributes) do
    behaviours = Keyword.get(attributes, :behaviour, [])

    ecto_repo() in behaviours and {:__adapter__, 0} in exports
  end

  @doc """
  Returns every function that only the server can run: the ones of the listed modules and of the Ecto repos
  in the given module info PLT. The functions of `Hologram.Compiler.CallGraph.server_only_mfas/0` are not
  among them.

  The functions of an Elixir module come from its PLT entry, so there are none when the PLT is nil or the
  module has no entry, and the ones of an Erlang module come from its exports (see `list_erlang_mfas/0`).
  A module that isn't installed has none.
  """
  @spec list(PLT.t() | nil) :: MapSet.t(mfa)
  def list(module_info_plt) do
    elixir_mfas =
      for module <- @elixir_modules ++ list_ecto_repos(module_info_plt),
          {function, arity} <- recorded_functions(module, module_info_plt),
          do: {module, function, arity}

    MapSet.new(elixir_mfas ++ list_erlang_mfas())
  end

  @doc """
  Returns the functions of the listed Erlang modules that only the server can run, sorted. They come from
  the exports of the modules, so a module that isn't installed has none.
  """
  @spec list_erlang_mfas() :: [mfa]
  def list_erlang_mfas do
    mfas =
      for module <- @erlang_modules,
          Code.ensure_loaded?(module),
          {function, arity} <- list_module_functions(module, module.module_info(:exports), []),
          do: {module, function, arity}

    Enum.sort(mfas)
  end

  @doc """
  Returns the functions among the given exports of a module that only the server can run, sorted. The
  attributes have the same shape as in `ecto_repo?/2`. Returns an empty list for a module that is neither
  one of the listed modules nor an Ecto repo. A repo named without the `Elixir.` prefix has none either,
  since the module info PLT, where `list/1` finds the repos, holds no module named like that.
  """
  @spec list_module_functions(module, [{atom, arity}], keyword) :: [{atom, arity}]
  def list_module_functions(module, exports, attributes) do
    cond do
      module in @modules ->
        exempt_helpers = Map.get(@exempt_helpers, module, [])

        exports
        |> Enum.reject(&(&1 in exempt_helpers or generated?(&1)))
        |> Enum.sort()

      Reflection.alias?(module) and ecto_repo?(exports, attributes) ->
        database_functions = ecto_repo_database_functions(exports)

        exports
        |> Enum.filter(&(&1 in database_functions))
        |> Enum.sort()

      true ->
        []
    end
  end

  defp ecto_repo, do: Ecto.Repo

  # The last param of most callbacks has a default in the repo, so the function with one param less is
  # there too. Without the full one, as in a read-only repo, which has no insert/2, or for rollback/0,
  # which Ecto never defines, the shorter one can only be the app's own function.
  defp ecto_repo_callbacks(exports) do
    repo_module = ecto_repo()

    if Code.ensure_loaded?(repo_module) do
      callbacks = repo_module.behaviour_info(:callbacks) -- @ecto_repo_exempt_callbacks

      callbacks
      |> Enum.filter(&(&1 in exports))
      |> Enum.flat_map(fn
        {:rollback, 1} -> [rollback: 1]
        {name, arity} -> [{name, arity}, {name, arity - 1}]
      end)
    else
      []
    end
  end

  # An app can define functions with the names of ecto_sql's in a repo without a SQL adapter. Only a repo with
  # all of the markers has a SQL one.
  defp ecto_repo_database_functions(exports) do
    if @ecto_sql_markers -- exports == [],
      do: ecto_repo_callbacks(exports) ++ @ecto_sql_functions,
      else: ecto_repo_callbacks(exports)
  end

  defp generated?({name, _arity} = function) do
    function in @generated_functions or
      name
      |> Atom.to_string()
      |> String.starts_with?("MACRO-")
  end

  defp list_ecto_repos(nil), do: []

  defp list_ecto_repos(module_info_plt), do: PLT.keys(module_info_plt, %{ecto_repo?: true})

  defp recorded_functions(_module, nil), do: []

  defp recorded_functions(module, module_info_plt) do
    case PLT.get(module_info_plt, module) do
      {:ok, %{server_only_functions: functions}} -> functions
      _no_functions -> []
    end
  end
end
