defmodule Hologram.Test.Helpers do
  import ExUnit.Assertions
  import Hologram.Commons.Guards, only: [is_regex: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Hologram.Template, only: [sigil_HOLO: 2]

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.ETS
  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.KernelUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.ProcessUtils
  alias Hologram.Commons.StringUtils
  alias Hologram.Commons.TestUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.AST
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Component
  alias Hologram.DatabaseError
  alias Hologram.DB.Codec
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.Protocol
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Realtime
  alias Hologram.Reflection
  alias Hologram.Server
  alias Hologram.Sync.Catchup
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Rules
  alias Hologram.Template.Parser
  alias Hologram.Template.Renderer
  alias Hologram.Template.Renderer.Env
  alias Hologram.Test.Fixtures.Entity.Module53
  alias Hologram.Test.Fixtures.Entity.Module54

  defdelegate ast(code), to: AST, as: :for_code
  defdelegate clean_dir(file_path), to: FileUtils, as: :recreate_dir
  defdelegate ir(code, context \\ %Context{}), to: IR, as: :for_code
  defdelegate normalize_newlines(string), to: StringUtils
  defdelegate parsed_tags(markup), to: Parser, as: :parse_markup

  @doc """
  Asserts that the given module function call raises the given error with the given message, without the
  attempted clauses, which the client doesn't have for a ported function.
  Maps in the args that the message of a FunctionClauseError shows are printed with sorted keys, like in
  TestUtils.build_function_clause_error_msg/3.

  Also asserts that the stacktrace starts with the given frames. Each is a {module, function, arity or args}
  tuple, or :caller for the function that makes the call.
  """
  @spec assert_call_refused(
          {module, atom, list},
          {module, String.t()},
          list({module, atom, arity | list} | :caller)
        ) :: true
  def assert_call_refused(
        {module, function, args},
        {error_module, expected_msg},
        expected_frames \\ []
      ) do
    {error, stacktrace} =
      try do
        apply(module, function, args)
      rescue
        error -> {error, __STACKTRACE__}
      else
        result -> flunk("Expected #{inspect(error_module)} but got #{inspect(result)}")
      end

    assert error.__struct__ == error_module

    {blamed_error, _stacktrace} = Exception.blame(:error, error, stacktrace)

    msg =
      if error_module == FunctionClauseError,
        do: function_clause_error_msg(blamed_error),
        else: Exception.message(blamed_error)

    assert msg == expected_msg

    frames =
      stacktrace
      |> Enum.take(length(expected_frames))
      |> Enum.map(fn
        {__MODULE__, :assert_call_refused, _arity, _location} -> :caller
        {module, function, arity_or_args, _location} -> {module, function, arity_or_args}
      end)

    assert frames == expected_frames
  end

  @doc """
  Asserts that the given function raises the Hologram.DatabaseError of a refused checkout when it runs
  on a pool that turns every checkout away (see run_on_refusing_pool/1).
  """
  @spec assert_checkout_refused((-> any)) :: true
  def assert_checkout_refused(fun) do
    error = assert_raise DatabaseError, fn -> run_on_refusing_pool(fun) end

    assert error.code == nil
    assert error.message =~ "connection not available"
  end

  @doc """
  Asserts that the given call of an Inspect implementation is refused by
  Inspect.Algebra.call_container_fun/3, which gets a function and the given args.

  The function is given as its {module, function, arity}, type and env, since a test can't make a local
  function of another module.
  """
  @spec assert_container_fun_call_refused(
          {module, atom, list},
          {mfa, :external | :local, list},
          list
        ) :: true
  def assert_container_fun_call_refused({module, function, args}, expected_fun, expected_args) do
    fun =
      try do
        apply(module, function, args)
      rescue
        FunctionClauseError ->
          [{Inspect.Algebra, :call_container_fun, [fun | _args], _location} | _frames] =
            __STACKTRACE__

          fun
      else
        result -> flunk("Expected FunctionClauseError but got #{inspect(result)}")
      end

    fun_info = Function.info(fun)
    fun_mfa = {fun_info[:module], fun_info[:name], fun_info[:arity]}

    assert {fun_mfa, fun_info[:type], fun_info[:env]} == expected_fun

    call_args = [fun | expected_args]

    assert_call_refused(
      {module, function, args},
      {FunctionClauseError,
       TestUtils.build_function_clause_error_msg(
         "Inspect.Algebra.call_container_fun/3",
         call_args
       )},
      [{Inspect.Algebra, :call_container_fun, call_args}, {Inspect.Algebra, :container_each, 5}]
    )
  end

  @doc """
  Asserts that the given module function call raises the given error (with the given error message).
  The expected error message must contain the context information that is appended by blame/2.
  """
  defmacro assert_error(error_module, expected_msg, fun_or_mfargs)

  defmacro assert_error(error_module, expected_msg, {:fn, _meta, _data} = fun) do
    quote do
      try do
        unquote(fun).()
        raise "Expected #{inspect(unquote(error_module))} but no error was raised"
      rescue
        error in unquote(error_module) ->
          assert_error_msg(error, unquote(expected_msg))
      end
    end
  end

  defmacro assert_error(error_module, expected_msg, {:{}, _meta, _data} = mfargs) do
    quote do
      {module, fun, args} = unquote(mfargs)

      try do
        apply(module, fun, wrap_term(args))
        raise "Expected #{inspect(unquote(error_module))} but no error was raised"
      rescue
        error in unquote(error_module) ->
          assert_error_msg(error, unquote(expected_msg))
      end
    end
  end

  defmacro assert_error_msg(error, expected_msg) do
    quote do
      error_msg = resolve_error_msg(unquote(error), __STACKTRACE__)

      # is_regex/1 is a guard, so we need to wrap the arg to prevent compilation warnings.
      if is_regex(wrap_term(unquote(expected_msg))) do
        assert error_msg =~ unquote(expected_msg)
      else
        # wrap_term/1 keeps the Elixir 1.20+ type checker from flagging a distinct-type
        # comparison here when expected_msg is a regex literal (this branch is dead in that case).
        assert error_msg == wrap_term(unquote(expected_msg))
      end
    end
  end

  @doc """
  Asserts that the given change of the call graph waits until the graph's agent has applied it, and
  returns the change's result.

  The change runs in a task while the agent is suspended. The check comes once the agent's mailbox holds
  at least `message_count` messages, one for each update the change sends at the same time, so a slow
  start can't pass for waiting. The change must not read the graph, since a read waits too.
  """
  @spec assert_waits_for_agent(CallGraph.t(), (-> result), pos_integer) :: result
        when result: any
  def assert_waits_for_agent(%{pid: pid}, change, message_count \\ 1) do
    :sys.suspend(pid)

    {task, early_result} =
      try do
        task = Task.async(change)

        arrived? = fn ->
          {:message_queue_len, length} = Process.info(pid, :message_queue_len)
          length >= message_count
        end

        wait_until(arrived?, 10_000)

        {task, Task.yield(task, 100)}
      after
        :sys.resume(pid)
      end

    assert early_result == nil

    Task.await(task)
  end

  @doc """
  Builds empty component struct.
  """
  @spec build_component_struct() :: Component.t()
  def build_component_struct do
    %Component{}
  end

  @doc """
  Builds the call graph of every module the given IR PLT holds full IR of from their BEAM files, as a build
  does, with the given module info PLT as its module facts. A build grows its graph only by the
  modules the pages and the runtime reach, and by the Erlang ones among them, which this one lacks.
  """
  @spec build_project_call_graph(PLT.t(), PLT.t()) :: CallGraph.t()
  def build_project_call_graph(ir_plt, module_info_plt) do
    # Library IR is kept under tuples (see CallGraph.beam_module_def/2).
    modules =
      ir_plt
      |> PLT.keys()
      |> Enum.filter(&is_atom/1)

    [
      erlang_info_plt: PLT.start(),
      erlang_js_dir: Path.join([Reflection.root_dir(), "assets", "js", "erlang"]),
      module_info_plt: module_info_plt
    ]
    |> CallGraph.start()
    |> CallGraph.add_non_discoverable_edges()
    |> Compiler.build_graph_modules!(ir_plt, modules)
  end

  @doc """
  Builds empty server struct.
  """
  @spec build_server_struct() :: Server.t()
  def build_server_struct do
    %Server{}
  end

  @doc """
  Returns what the given function logs at info level and above. The test config logs warnings
  and up, so the level is raised while the function runs. It sets the VM-wide Logger level, so
  call it only from async: false modules.
  """
  @spec capture_info_log((-> any)) :: String.t()
  def capture_info_log(fun) do
    level = Logger.level()
    Logger.configure(level: :info)

    try do
      ExUnit.CaptureLog.capture_log([level: :info], fun)
    after
      Logger.configure(level: level)
    end
  end

  @doc """
  Evaluates the given module source code, which must raise Hologram.CompileError while its module
  body runs, and returns the error message with the line of the code the error points at.
  """
  @spec compile_error_at(String.t()) :: {String.t(), pos_integer}
  def compile_error_at(code) do
    file = "compile_error_at.ex"

    try do
      Code.eval_string(code, [], file: file)
    rescue
      error in Hologram.CompileError ->
        line =
          Enum.find_value(__STACKTRACE__, fn {_module, function, _arity, location} ->
            if function == :__MODULE__ and location[:file] == String.to_charlist(file) do
              location[:line]
            end
          end)

        if line == nil do
          reraise ExUnit.AssertionError,
                  [message: "Hologram.CompileError wasn't raised while the module body ran"],
                  __STACKTRACE__
        end

        {error.message, line}
    else
      _result -> raise ExUnit.AssertionError, message: "expected Hologram.CompileError"
    end
  end

  @doc """
  Compiles a migration module with the given version and body in memory, as though its file
  were app/migrations/<version>.ex, and returns the module. The module name is unique, so
  tests can compile the same version concurrently. A module compiled in memory is listed by
  `Hologram.Reflection.list_migrations/0` only once an application spec names it. The version
  "draft" compiles the migration draft, app/migrations/draft.ex, with a module ending in Draft.
  """
  @spec compile_migration(String.t(), String.t()) :: module
  def compile_migration(version, body) do
    last_segment = if version == "draft", do: "Draft", else: "V#{version}"

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat(random_module(), last_segment)

    code = """
    defmodule #{inspect(module)} do
      use Hologram.Migration

    #{body}
    end
    """

    [{^module, _bytecode}] = Code.compile_string(code, "app/migrations/#{version}.ex")

    module
  end

  @doc """
  Returns how many times the given function is called, in any process, while the last argument, a
  function too, runs. Given a list of functions, returns how many times they are called in total.
  """
  @spec count_calls(mfa | [mfa], (-> any)) :: non_neg_integer
  def count_calls(mfa_or_mfas, fun) do
    mfas = List.wrap(mfa_or_mfas)
    Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

    try do
      fun.()

      Enum.sum_by(mfas, fn mfa ->
        {:call_count, count} = :erlang.trace_info(mfa, :call_count)
        count
      end)
    after
      Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
    end
  end

  @doc """
  Returns the oplog entries of the row with the given ID, oldest first, as {op, authority, actor ID}.
  """
  @spec entity_oplog_authorities(String.t()) :: list({String.t(), String.t(), String.t() | nil})
  def entity_oplog_authorities(entity_id) do
    statement =
      ~s|SELECT "op", "authority", "actor_id" FROM "hologram_system"."oplog" | <>
        ~s|WHERE "entity_id" = $1 ORDER BY "seq"|

    {:ok, %Postgrex.Result{rows: rows}} =
      Connection.query(statement, [Codec.encode(entity_id, :id)])

    Enum.map(rows, fn [op, authority, actor_id] ->
      {op, authority, Codec.decode(actor_id, :id)}
    end)
  end

  @doc """
  Evaluates the quoted code on a fresh node with this node's code path, and returns its result.

  It's for code that changes a setting of the whole node, since a change on this one would reach the
  tests that run at the same time. It's also for code that reads what the whole node shares, like the
  report on all its processes, since on this node those tests would affect the result.
  """
  @spec eval_on_peer(Macro.t()) :: any
  def eval_on_peer(quoted) do
    with_peer([args: Enum.flat_map(:code.get_path(), &[~c"-pa", &1])], fn call ->
      {:ok, _apps} = call.(:application, :ensure_all_started, [:elixir])
      {result, _binding} = call.(Code, :eval_quoted, [quoted])

      result
    end)
  end

  @doc """
  Determines whether the given ETS table exists.
  """
  @spec ets_table_exists?(ETS.tid()) :: boolean
  def ets_table_exists?(table_ref_or_name) do
    table_ref_or_name
    |> :ets.info()
    |> is_list()
  end

  @doc """
  Determines whether the given ETS table name has been registered.
  """
  @spec ets_table_name_registered?(atom) :: boolean
  def ets_table_name_registered?(table_name) do
    # Can't use: table_name |> :ets.whereis() |> is_reference()
    # because Dialyzer will warn about breaking the opacity of the term.
    :ets.whereis(table_name) != :undefined
  end

  @doc """
  Returns the given entity, or each of the given entities, with its sequence numbers cleared - a
  row read back holds them, and the struct its write answered with doesn't.
  """
  @spec unnumbered(struct | list(struct) | nil) :: struct | list(struct) | nil
  def unnumbered(nil), do: nil

  def unnumbered(entities) when is_list(entities), do: Enum.map(entities, &unnumbered/1)

  def unnumbered(entity), do: %{entity | server_created_seq: nil, server_updated_seq: nil}

  @doc """
  Formats the given Inspect.Algebra document in 80 columns.
  """
  @spec format_doc(Inspect.Algebra.t()) :: String.t()
  def format_doc(doc) do
    doc
    |> Inspect.Algebra.format(80)
    |> IO.iodata_to_binary()
  end

  # Keep these terms in sync with identifierFixtures in test/javascript/support/helpers.mjs.
  @doc """
  Returns a PID, a port and a reference of the local node.
  """
  @spec identifier_fixtures() :: %{pid: pid, port: port, reference: reference}
  def identifier_fixtures do
    %{
      pid: TestUtils.pid("0.11.222"),
      port: TestUtils.port("0.11"),
      reference: TestUtils.ref("0.1.1.3")
    }
  end

  @doc """
  Writes a global role grant row directly, for tests needing a grant the public surface does not create.
  """
  @spec insert_global_grant(String.t(), atom) :: :ok
  def insert_global_grant(user_id, role) do
    insert_sql =
      ~s|INSERT INTO "hologram_data"."hologram_role_grant" | <>
        ~s|("id", "user_id", "role", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions") | <>
        ~s|VALUES ($1, $2, $3::"hologram_data"."hologram_role_grant_role_$enum", $4, $4, 0, $4, 0, $4, '{}')|

    params = [
      Codec.encode(Entity.generate_id(), :id),
      Codec.encode(user_id, :id),
      Codec.encode(role, :enum),
      DateTime.utc_now()
    ]

    {:ok, _result} = Connection.query(insert_sql, params)

    :ok
  end

  @doc """
  Writes the given number of copies of the given stored entity, each with an id of its own, directly
  and at once, for tests needing more rows than it takes to write one by one.
  """
  @spec insert_copies(struct, pos_integer) :: :ok
  def insert_copies(%entity_type{id: id}, count) do
    table = ~s|"hologram_data"."#{Mapper.table_name(entity_type)}"|

    insert_sql =
      ~s|INSERT INTO #{table} | <>
        ~s|SELECT (jsonb_populate_record(original, jsonb_build_object('id', gen_random_uuid()))).* | <>
        ~s|FROM #{table} AS original, generate_series(1, #{count}) WHERE original."id" = $1|

    {:ok, %Postgrex.Result{num_rows: ^count}} =
      Connection.query(insert_sql, [Codec.encode(id, :id)])

    :ok
  end

  @doc """
  Writes an oplog row directly, for tests needing an entry no write of theirs leaves, and returns
  the entry (see `Hologram.DB.Oplog.place/1`).

  The values are keyed by column, and a column given none, or nil, takes its default: the one below,
  or else the table's. The entity type can be a module or the label the log holds, and the entity ID
  is given as an entity holds it, as is the replica ID, as text. The data model ID is 0 by default,
  which no recorded model has, and both times are now.
  """
  @spec insert_oplog_row(%{optional(atom) => term}) :: Oplog.log_entry()
  def insert_oplog_row(values \\ %{}) do
    now = DateTime.utc_now()

    defaults = %{
      authority: "framework",
      data_model_id: 0,
      entity_id: Entity.generate_id(),
      entity_type: "Hologram.Test.Fixtures.Entity.Module2",
      op: "delete",
      server_written_at: now,
      written_at: now
    }

    overrides = Map.reject(values, fn {_column, value} -> value == nil end)

    {columns, params} =
      defaults
      |> Map.merge(overrides)
      |> Enum.map(fn {column, value} -> {column, encode_oplog_value(column, value)} end)
      |> Enum.unzip()

    column_list = Enum.map_join(columns, ", ", &~s|"#{&1}"|)
    placeholders = Enum.map_join(1..length(columns), ", ", &"$#{&1}")

    insert_sql =
      ~s|INSERT INTO "hologram_system"."oplog" (#{column_list}) VALUES (#{placeholders}) | <>
        ~s|RETURNING "seq", "transaction_id", "server_written_at"|

    {:ok, %Postgrex.Result{rows: [[seq, transaction_id, server_written_at]]}} =
      Connection.query(insert_sql, params)

    %{seq: seq, server_written_at: server_written_at, transaction_id: transaction_id}
  end

  @doc """
  Leaves the given modules as the only pages and broadcast callers in the given module info PLT, so
  that a walk of a call graph over it starts from their entries and the runtime's, not from every
  page of the test build. The other pages count as plain modules everywhere the graph asks, so a link
  to one doesn't bring its route and params functions. Changes the PLT in place and returns it, so
  clone a shared one first.
  """
  @spec keep_walk_entries(PLT.t(), [module]) :: PLT.t()
  def keep_walk_entries(module_info_plt, modules) do
    pages = PLT.keys(module_info_plt, %{page?: true})
    broadcast_callers = PLT.keys(module_info_plt, %{broadcast_caller?: true})

    for module <- Enum.uniq(pages ++ broadcast_callers) -- modules do
      info = PLT.get!(module_info_plt, module)
      PLT.put(module_info_plt, module, %{info | broadcast_caller?: false, page?: false})
    end

    module_info_plt
  end

  @doc """
  Returns a new entity of the Module53 or Module54 key fixture, with every field that sets one of
  its keys apart filled with a value of its own unless the given values name it. Nil counts as a
  value in a key, so two rows leaving those fields out would repeat every key they don't otherwise
  tell apart - with them filled, two rows repeat only the keys a test means them to.
  """
  @spec keyed(module, keyword) :: struct
  def keyed(Module53, values) do
    unique = "k#{System.unique_integer([:positive])}"
    held_at = DateTime.add(~U[2026-01-01 00:00:00.000000Z], System.unique_integer([:positive]))

    [a: unique, b: unique, c: unique, d: unique, e: unique, held_at: held_at, slug: unique]
    |> Keyword.merge(values)
    |> Module53.new()
  end

  def keyed(Module54, values) do
    unique = "k#{System.unique_integer([:positive])}"

    [name: unique, s1: unique, s5: unique]
    |> Keyword.merge(values)
    |> Module54.new()
  end

  @doc """
  Returns the modules whose IR the given IR PLT holds, full or library, sorted. A module it holds both
  of is listed twice.
  """
  @spec list_ir_modules(PLT.t()) :: [module]
  def list_ir_modules(ir_plt) do
    ir_plt
    |> PLT.keys()
    |> Enum.map(fn
      {:library_ir, module} -> module
      module -> module
    end)
    |> Enum.sort()
  end

  @doc """
  Monitors the given process and returns the monitor's reference once the monitor is in place. Use it
  when the test then stops the process through another one and asserts on the exit reason.

  Signals are ordered only between two processes, so after a plain Process.monitor/1 the process can
  stop on the other one's message before the monitor reaches it, and the reason is then :noproc. The
  info request goes the same way as the monitor, so its answer comes only after the monitor arrived.
  Process.alive?/1 gives no such guarantee.
  """
  @spec monitor_delivered(pid) :: reference
  def monitor_delivered(pid) do
    ref = Process.monitor(pid)
    Process.info(pid, :monitored_by)

    ref
  end

  @doc """
  Returns the given query with the given relationship included, its sub-term narrowed by the given
  function - a sub-term built directly, as an executor may receive one, which an include written in
  a query never builds.
  """
  @spec narrowed_include(module | Query.t(), atom, (Query.t() -> Query.t())) :: Query.t()
  def narrowed_include(query, name, narrow) do
    term = Stage.include(query, name)

    %{term | include: Map.update!(term.include, name, narrow)}
  end

  @doc """
  Determines whether a persistent term with the given key exists.
  """
  @spec persistent_term_exists?(any) :: boolean
  def persistent_term_exists?(key) do
    key in Enum.map(:persistent_term.get(), fn {name, _value} -> name end)
  end

  @doc """
  Determines whether the given process name has been registered.
  """
  @spec process_name_registered?(atom) :: boolean
  def process_name_registered?(name) do
    name in Process.registered()
  end

  @doc """
  Sets the given `:hologram` options for the length of the test and puts back what was there.

  Merged into whatever is already configured rather than replacing it, since one key holds the
  options of a whole area and a test means to change one of them. Restored on the way out to
  exactly what it was, which includes deleting it when nothing was configured to begin with -
  `Application.delete_env/2` alone would take a configured value with it.
  """
  @spec put_app_env(atom, keyword) :: :ok
  def put_app_env(key, options) do
    previous = Application.fetch_env(:hologram, key)

    merged =
      :hologram
      |> Application.get_env(key, [])
      |> Keyword.merge(options)

    Application.put_env(:hologram, key, merged)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:hologram, key, value)
        :error -> Application.delete_env(:hologram, key)
      end
    end)
  end

  @doc """
  Resolves every derived field of the given entity types and puts the definitions where
  Hologram.Entity.Derived.definition/2 reads them - what the Hologram compile does for an app's
  entity types, done for test fixtures, which no Hologram compile resolves.
  """
  @spec put_derived_definitions(list(module)) :: :ok
  def put_derived_definitions(entity_types) do
    entity_types
    |> Enum.flat_map(fn entity_type ->
      Enum.map(entity_type.__derived__(), fn {name, _type, _opts} ->
        {{entity_type, name}, Derived.resolve(entity_type, name)}
      end)
    end)
    |> Map.new()
    |> Derived.put_definitions()
  end

  @doc """
  Puts the given data into the given oplog effect the way the log reads it back: in `:old_data` when
  the effect's op takes something away, and in `:new_data` otherwise, beside an update's old
  references when it has any.
  """
  @spec put_effect_data(map, map | nil, map | nil) :: map
  def put_effect_data(effect, data, old_references \\ nil)

  def put_effect_data(%{op: op} = effect, data, nil) when op in [:delete, :delete_relationship] do
    Map.merge(effect, %{new_data: nil, old_data: data})
  end

  def put_effect_data(effect, data, old_references) do
    Map.merge(effect, %{new_data: data, old_data: old_references})
  end

  @doc """
  Puts the given value under the given key of the :hologram application env for the rest of the
  test, putting back what the key held before, set or not, when the test exits.
  """
  @spec put_hologram_config(atom, any) :: :ok
  def put_hologram_config(key, value) do
    original_value = Application.fetch_env(:hologram, key)

    ExUnit.Callbacks.on_exit(fn ->
      case original_value do
        {:ok, value} -> Application.put_env(:hologram, key, value)
        :error -> Application.delete_env(:hologram, key)
      end
    end)

    Application.put_env(:hologram, key, value)
  end

  @doc """
  Makes the load of the system's CA certificates fail with `:enoent` for the rest of the test, and
  puts back the configured path when the test exits.

  `:public_key` caches the certificates once for the whole VM, so only a test in an `async: false`
  module may call it.
  """
  @spec put_missing_system_cacerts() :: :ok
  def put_missing_system_cacerts do
    original_path = Application.fetch_env(:public_key, :cacerts_path)

    ExUnit.Callbacks.on_exit(fn ->
      case original_path do
        {:ok, path} -> Application.put_env(:public_key, :cacerts_path, path)
        :error -> Application.delete_env(:public_key, :cacerts_path)
      end

      :public_key.cacerts_clear()
    end)

    missing_path = Path.join(System.tmp_dir!(), "hologram_no_such_cacerts.pem")
    Application.put_env(:public_key, :cacerts_path, missing_path)
    :public_key.cacerts_clear()

    :ok
  end

  @doc """
  Sets the given sync limits for the length of the test and goes back to the fixed ones after it.

  The limits are one value for the whole node, so a test that sets them cannot be async.
  """
  @spec put_sync_limits(keyword) :: :ok
  def put_sync_limits(limits) do
    :ok = Catchup.put_limits(limits)

    ExUnit.Callbacks.on_exit(fn -> Catchup.put_limits([]) end)
  end

  @doc """
  Generates a unique random atom.
  """
  @spec random_atom() :: atom
  def random_atom do
    make_ref()
    |> inspect()
    |> String.replace(["#", "<", ".", ">"], "")
    |> String.replace("Reference", "a")
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    |> String.to_atom()
  end

  @doc """
  Generates a unique random module alias.
  """
  @spec random_module() :: module
  def random_module do
    make_ref()
    |> inspect()
    |> String.replace(["#", "<", ".", ">"], "")
    |> String.replace("Reference", "M")
    |> StringUtils.prepend("Elixir.")
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    |> String.to_atom()
  end

  @doc """
  Generates a unique random string.
  """
  @spec random_string() :: String.t()
  def random_string do
    make_ref()
    |> inspect()
    |> String.replace(["#", "<", ".", ">"], "")
    |> String.replace("Reference", "s")
  end

  @doc """
  Has every later `pg_notify` on the given channel in the test's sandbox transaction raise
  "announcement refused". One on another channel does nothing.

  A function of the same name stands in for it, found before PostgreSQL's own. It's in a schema of its
  own, so that tests running at once don't wait for each other to create it, and it goes with the
  sandbox transaction.
  """
  @spec refuse_announcements(String.t()) :: :ok
  def refuse_announcements(channel) do
    schema = "refuse_announcements_#{System.unique_integer([:positive])}"

    Connection.query!("CREATE SCHEMA #{schema}")

    Connection.query!(
      "CREATE FUNCTION #{schema}.pg_notify(text, text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF $1 = '#{channel}' THEN RAISE EXCEPTION 'announcement refused'; END IF; END $$"
    )

    Connection.query!("SET LOCAL search_path = #{schema}, pg_catalog")

    :ok
  end

  @doc """
  Returns the lock modes the calling session holds on the given entity type's table, or on the
  given table of the data schema.

  A locking read - FOR UPDATE or FOR SHARE - holds RowShareLock on the relation, a plain read only
  AccessShareLock. Row locks themselves show here only when contended, so inside one session this
  tells a locking read from a plain one, never one lock mode from another.
  """
  @spec relation_lock_modes(module | String.t()) :: list(String.t())
  def relation_lock_modes(table) when is_binary(table) do
    statement =
      "SELECT mode FROM pg_locks WHERE relation = $1::text::regclass AND pid = pg_backend_pid()"

    relation = ~s|"hologram_data"."#{table}"|

    {:ok, %Postgrex.Result{rows: rows}} = Connection.query(statement, [relation])

    Enum.map(rows, fn [mode] -> mode end)
  end

  def relation_lock_modes(entity_type) do
    entity_type
    |> Mapper.table_name()
    |> relation_lock_modes()
  end

  @doc """
  Erases every cache built from the data model, the same ones the app's boot erases, so that no
  cache built from a model a test swapped in with Model.put_facts/3 is left behind: the next read
  derives from the project's model again.
  """
  @spec reset_model_caches() :: :ok
  def reset_model_caches do
    RoleGrant.reset_resolution_cache()
    Model.reset_caches()
    Policy.reset_model_facts_cache()
    Edges.reset_index_cache()
    Rules.reset_cache()
    Inverses.reset_cache()
  end

  @doc """
  Returns the HTML for the given component.
  """
  @spec render_component(module, %{atom => any}, %{(atom | {any, atom}) => any}) :: String.t()
  def render_component(module, props, context) do
    props_dom = Enum.map(props, fn {name, value} -> {to_string(name), [expression: {value}]} end)

    node = {:component, module, props_dom, []}

    {html, _component_structs, _server_struct} =
      Renderer.render_dom(node, %Renderer.Env{context: context}, %Server{})

    html
  end

  @doc """
  Renders the given markup.
  """
  @spec render_markup(fun, %{atom => any}, Env.t()) :: String.t()
  def render_markup(template, vars \\ %{}, env \\ %Env{}) do
    vars
    |> template.()
    |> Renderer.render_dom(env, %Server{})
    |> elem(0)
  end

  defmacro resolve_error_msg(error, stacktrace) do
    quote do
      {error_with_blame, _stacktrace} =
        Exception.blame(:error, unquote(error), unquote(stacktrace))

      Exception.message(error_with_blame)
    end
  end

  @doc """
  Runs the given function with the calling process's queries routed to a pool that turns every
  checkout away, and returns what it returns.

  The pool has one connection, held by another process for as long as the function runs, and gives
  up on a checkout after a millisecond, so each query answers
  `{:error, %DBConnection.ConnectionError{reason: :queue_timeout}}`, the way an overloaded pool
  does. The routing leaves the test's sandbox for the function's duration.
  """
  @spec run_on_refusing_pool((-> result)) :: result when result: any
  def run_on_refusing_pool(fun) do
    opts = Config.connection_opts(pool_size: 1, queue_interval: 1, queue_target: 1)
    {:ok, pool} = Protocol.start_link(opts)

    # A checkout made before the connection is up waits in the queue, so it could be turned away
    # for that alone. Once one succeeds, the only reason left is the holder.
    wait_until(fn -> match?({:ok, _result}, Postgrex.query(pool, "SELECT 1", [])) end)

    test_pid = self()

    holder =
      spawn_link(fn ->
        DBConnection.run(pool, fn _connection ->
          send(test_pid, {:refusing_pool_held, self()})

          receive do
            :release -> :ok
          end
        end)
      end)

    receive do
      {:refusing_pool_held, ^holder} -> :ok
    end

    try do
      Connection.with_connection(pool, fun)
    after
      # Stopped only once the holder has checked its connection back in and gone.
      ref = Process.monitor(holder)
      send(holder, :release)

      receive do
        {:DOWN, ^ref, :process, ^holder, _reason} -> :ok
      end

      GenServer.stop(pool)
    end
  end

  @doc """
  Gives the job of the given type with the given id the given due time, and returns :ok.

  Written straight to the row, since the due time is the framework's own to set and a test of the
  queue's order or of a wait needs a time no clock would give it.
  """
  @spec set_scheduled_at(module, String.t(), DateTime.t()) :: :ok
  def set_scheduled_at(job_type, id, scheduled_at) do
    statement =
      ~s|UPDATE "hologram_data"."#{Mapper.table_name(job_type)}" | <>
        ~s|SET "scheduled_at" = $1 WHERE "id" = $2|

    {:ok, _result} =
      Connection.query(statement, [
        Codec.encode(scheduled_at, :datetime),
        Codec.encode(id, :id)
      ])

    :ok
  end

  @doc """
  Gives the row of the given type with the given id the given creation time, and returns :ok.

  The spelling for a test whose subject is an ORDER: two rows created a moment apart carry the same
  created_at wherever the system clock ticks coarsely - about every 16 ms on Windows - which leaves
  the order they are read in undefined rather than merely unasserted.
  """
  @spec set_created_at(module, String.t(), DateTime.t()) :: :ok
  def set_created_at(entity_type, id, created_at) do
    statement =
      ~s|UPDATE "hologram_data"."#{Mapper.table_name(entity_type)}" | <>
        ~s|SET "created_at" = $1 WHERE "id" = $2|

    {:ok, _result} =
      Connection.query(statement, [
        Codec.encode(created_at, :datetime),
        Codec.encode(id, :id)
      ])

    :ok
  end

  @doc """
  Writes the given per-column revisions onto a row directly, for a test that needs a revision
  standing in a row before a write would stamp one.

  The revisions go as a MAP - a JSON string parameter would be encoded as a jsonb string scalar
  rather than an object, and would read back as the binary it was written from.
  """
  @spec set_revisions(module, String.t(), map) :: :ok
  def set_revisions(entity_type, id, revisions) do
    statement =
      ~s|UPDATE "hologram_data"."#{Mapper.table_name(entity_type)}" | <>
        ~s|SET "$revisions" = $1 WHERE "id" = $2|

    {:ok, _result} = Connection.query(statement, [revisions, Codec.encode(id, :id)])

    :ok
  end

  @doc """
  Generates a fresh session id, subscribes the calling process to its
  framework-private announce topic, and returns the id so the caller can build
  matching `%Server{session_id: id}` fixtures.
  """
  @spec setup_session_announce_subscription() :: String.t()
  def setup_session_announce_subscription do
    id = "test-session-#{:erlang.unique_integer([:positive])}"
    announce_topic = Realtime.session_announce_topic(id)
    Phoenix.PubSub.subscribe(Hologram.PubSub, announce_topic)

    id
  end

  @doc """
  Returns the field types of the given entity type's t/0, as a map of field name to the type's source form.

  The type is read back from the module's BEAM file, so the entity type must be one compiled to
  disk - a module defined inside a test function carries no readable type chunk.
  """
  @spec struct_field_types(module) :: %{atom => String.t()}
  def struct_field_types(entity_type) do
    {:ok, [type: type]} = Code.Typespec.fetch_types(entity_type)

    {:"::", _meta, [_name, {:%, _struct_meta, [_module, {:%{}, _map_meta, fields}]}]} =
      Code.Typespec.type_to_quoted(type)

    Map.new(fields, fn {name, field_type} -> {name, Macro.to_string(field_type)} end)
  end

  @doc """
  Subscribes the calling process to a Hologram identity-channel PubSub topic
  with a unique generated id. Returns the generated id so the caller can build
  matching channel tuples (e.g. `{:instance, id}`).

  `kind` must be one of `:instance`, `:session`, or `:user`.
  """
  @spec subscribe_to_identity_channel(:instance | :session | :user) :: String.t()
  def subscribe_to_identity_channel(kind) when kind in [:instance, :session, :user] do
    id = "test-#{kind}-#{:erlang.unique_integer([:positive])}"
    topic = Realtime.identity_topic(kind, id)
    Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

    id
  end

  @doc """
  Returns the template for the given markup.
  """
  defmacro template(markup) do
    quote do
      sigil_HOLO(unquote(markup), [])
    end
  end

  @doc """
  Returns unnormalized (pre-normalization) AST of the given module.
  """
  @spec unnormalized_ast(module) :: AST.t()
  def unnormalized_ast(module) do
    BeamFile.elixir_quoted!(module)
  end

  @doc """
  Waits until the mailbox of the current process holds at least `count` messages, then returns `:ok`.
  The messages stay in the mailbox, so a test can check their order. Fails the test after about 5 seconds.

  ## Examples

      iex> wait_for_message_count(2)
      :ok
  """
  @spec wait_for_message_count(non_neg_integer, non_neg_integer) :: :ok
  def wait_for_message_count(count, attempts \\ 500) do
    {:message_queue_len, length} = Process.info(self(), :message_queue_len)

    cond do
      length >= count ->
        :ok

      attempts == 0 ->
        flunk("expected #{count} messages, got #{length}")

      true ->
        Process.sleep(10)
        wait_for_message_count(count, attempts - 1)
    end
  end

  @doc """
  Waits until the specified process is no longer running.

  ## Examples

      iex> wait_for_process_cleanup(:my_process)
      :ok
  """
  @spec wait_for_process_cleanup(atom) :: :ok
  def wait_for_process_cleanup(name) do
    if ProcessUtils.running?(name) do
      :timer.sleep(1)
      wait_for_process_cleanup(name)
    else
      :ok
    end
  end

  @doc """
  Polls `fun` (sleeping ~1 ms between attempts) until it returns a truthy
  value, then returns `:ok`. Fails the test via `flunk/1` once roughly
  `timeout_ms` has elapsed without the condition holding, so a never-met
  condition fails fast with a clear message instead of stalling until the
  global ExUnit timeout.

  ## Examples

      iex> wait_until(fn -> :ets.lookup(table, key) == [expected] end)
      :ok
  """
  @spec wait_until((-> as_boolean(term)), non_neg_integer) :: :ok
  def wait_until(fun, timeout_ms \\ 2_000) do
    cond do
      fun.() ->
        :ok

      timeout_ms <= 0 ->
        flunk("wait_until/2: condition was not met within the timeout")

      true ->
        :timer.sleep(1)
        wait_until(fun, timeout_ms - 1)
    end
  end

  @doc """
  Starts a fresh node with the given options of `:peer.start_link/1`, like `:args` and `:env`, calls
  `fun` with a function that calls the node, stops the node, and returns what `fun` returned.

  The node gets 45 seconds to boot and 30 seconds per call, since the defaults of `:peer`, 15 and 5
  seconds, run out on a busy Windows CI runner. Together they pass the default 60 seconds a test has,
  so a test that uses this needs a `@tag timeout` above the sum: 45 seconds plus 30 per call. A test
  that runs on Windows CI also belongs in an `async: false` module, since even 45 seconds ran out
  while other tests loaded the machine.

  ## Examples

      iex> with_peer([args: [~c"+T", ~c"9"]], fn call -> call.(:erlang, :abs, [-1]) end)
      1
  """
  @spec with_peer(keyword, ((module, atom, [any] -> any) -> result)) :: result when result: any
  def with_peer(opts, fun) do
    start_opts = Map.merge(%{connection: :standard_io, wait_boot: 45_000}, Map.new(opts))
    {:ok, peer, _node} = :peer.start_link(start_opts)

    try do
      fun.(&:peer.call(peer, &1, &2, &3, 30_000))
    after
      :peer.stop(peer)
    end
  end

  defp encode_oplog_value(column, id) when column in [:actor_id, :entity_id] do
    Codec.encode(id, :id)
  end

  defp encode_oplog_value(:entity_type, entity_type) when is_atom(entity_type) do
    Codec.encode_enum_value(entity_type)
  end

  defp encode_oplog_value(:replica_id, replica_id), do: Codec.encode(replica_id, :uuid)

  defp encode_oplog_value(_column, value), do: value

  # The message FunctionClauseError.message/1 gives for a blamed error, without the attempted clauses and
  # with sorted map keys.
  defp function_clause_error_msg(error) do
    args_info =
      FunctionClauseError.blame(
        %{error | clauses: nil},
        &KernelUtils.inspect/1,
        &Macro.to_string/1
      )

    Exception.message(%{error | args: nil}) <> args_info
  end
end
