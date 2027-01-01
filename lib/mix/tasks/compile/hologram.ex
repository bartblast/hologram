defmodule Mix.Tasks.Compile.Hologram do
  @moduledoc """
  Builds Hologram project JavaScript bundles, the call graph of the code,
  PLTs needed by the runtime and PLTs needed to speed up future compilation.

  ## Compiler order

  The task builds from the modules and the `.app` file that Mix's own compilers write, so in the
  project's `:compilers` it must come after all of them, like `Mix.compilers() ++ [:hologram]`.
  Another order fails the build. Compilers that aren't Mix's own can go on either side of it.

  ## Batches

  The pages whose bundles a compile rebuilds are bundled in batches, which a caller that wants some
  pages before others (live reload, for the pages open in the browser) orders with two options:

    * `:next_batch` - called with the pages still to build (a `MapSet`) and the page links (a map
      from each page to the `MapSet` of pages it links to, as the last compile that built the page
      found them, or as this compile finds them for a page no compile has built), returns the
      pages to build now, a non-empty list of some of them, or `:stop` to leave the rest pending
      for the next compile. The runtime bundle with the error bundle and the chunk bundles, when they
      are rebuilt, and the data model bundle, when it is written anew, are built with the first batch,
      or alone when the first answer is `:stop`. With the `:share_page_code` config on, any answer but
      `:stop` builds every page left, since the files with the code that pages share depend on all
      of their pages. Defaults to every page in one batch.

    * `:bundles_built` - called after each batch is on disk and named by the page digest PLT dump,
      with the page modules built, preceded by `:runtime` when the runtime bundle and the error
      bundle were built, which are always built together, by `:data_model` when the data model
      bundles on disk changed and by `:chunks` when chunk bundles were built or the app no longer
      has one, the files with the code that pages share included, in that order. With the first
      batch, the pages that no longer exist since the last compile come after the ones built. Called
      too when a compile builds nothing but has one of these to tell, and not at all when it has
      none. Defaults to doing nothing.

  ## Data model

  A compile validates the data model once its module info PLT is in line with the beams, before it
  derives or builds anything from the data model. A caller that has work of its own to do on a
  valid data model before the bundles are built (live reload, to bring the database schema in
  line), or that wants to hear of an invalid one, does it with two options:

    * `:data_model_failed` - called when the data model step fails, the validation or the
      `:data_model_ready` call, with the kind and the reason as a `catch` binds them (`:error` and
      the exception for a raise), before the failure is raised again. Defaults to doing nothing.

    * `:data_model_ready` - called once per compile, right after the validation, with the entity
      types and the roles. A compile that raises here builds nothing. Defaults to doing nothing.

    * `:index_needs_ready` - called once per compile, with no arguments, once the data layer is
      derived or kept, so its index needs dump is the one the queries give (live reload, to build
      the indexes they need). A compile that raises here builds nothing, and the next one keeps the
      data layer it derived and calls it again. Defaults to doing nothing.

  An invocation that never compiles (Hologram off in dev and test) validates the data model from
  the beams instead, and only when the Elixir compile manifest of a loaded application moved since
  the last validation that passed in the same build dir, which leaves the data model inputs dump
  there (see `Hologram.Compiler.DataModelInputs`). A language server's build validates nothing.

  In dev, each validation that passes also folds the finalized migrations and the migration draft
  (see `Hologram.Migration.Loader`), with no database, and prints a warning when they don't produce
  the data model, or when the draft holds unanswered questions, saying to run
  `mix holo.db.migrate`. A warning, not a failure: the build doesn't stop on a data model change
  in progress. Live reload compiles through here, so the dev server prints it too.

  ## Unicode

  The first run in a VM, when it compiles, prints a warning if Erlang/OTP or Elixir has a newer
  Unicode version than the one this version of Hologram knows for it (see
  `Hologram.Compiler.UnicodeDifferences`). A run with nothing to compile prints none, and neither do
  the compiles after it in the same VM.

    * `:unicode_versions` - called with no arguments, returns the Unicode versions to check. Defaults
      to the ones of the running VM.

  ## Build dir

  A compile leaves eleven files in the build dir, so that the first compile in the next VM (the next
  `mix` command, say) reuses what this one built, and the running app reads what it derived:

    * the call graph dump and the module info dump - the before picture: the graph of what the
      pages reach, with what it holds of each Erlang module, and the module infos it was brought
      in line with, which the next compile diffs the beams against.

    * the compile state dump - the after picture: what each page, the runtime bundle, the error
      bundle and the chunk bundles were built from, the files with shared code each page loads, the
      pages still to build, the removed pages still to report, what the compile derived for the
      bundles and what the data layer was derived from. The next compile keeps the bundles the diff
      does not reach.

    * the page digest dump - the digest of each page's bundle, which the router serves.

    * the chunk registry dump - the chunks each struct type and each exception callback needs and
      the chunks each page preloads, the files with the code it shares with other pages among them,
      which the server reads when it renders a page or encodes a value. Also the digest of the
      build's chunks and the digest of all its bundles, which the server sends with every page.

    * the compile inputs dump - what a compile with nothing to do is decided by, as the last compile
      that built every page saw it (see `Hologram.Compiler.CompileInputs`).

    * the page types dump - the synced types a sync session on each page fills first when a
      client connects.

    * the queries dump - the derived fields' definitions, the synced types and whether a page checks
      permissions on the client, which the renderer and the sync layer read.

    * the index needs dump - the access needs of the statements the server runs, which the database
      converges its indexes to (see `Hologram.DB.IndexPlan.plan/2`).

    * the write batch limit file - the write batch limit the runtime bundle carries, which the app
      checks at boot against the one the server reads.

    * the build env file - the name of the Mix env the app was built in, which `Hologram.env/0`
      reads where Mix can't tell it, like in a release. Every invocation but a language server's
      writes it, one that compiles nothing too.

  The bundles go to the build dir too, to its static dir (see `Hologram.Reflection.bundles_dir/0`),
  which `Hologram.Router` serves them from. Each build env has a build dir of its own, so a compile
  in one env leaves the bundles another env serves alone.

  `mix clean` empties the build dir of every env, also with `--only`, so the next compile in each of
  them is a full one. With `MIX_BUILD_PATH` set, it empties only the one in that path. The esbuild
  binary, which is beside the build dir, stays: it isn't built from the app's code.
  `mix clean --deps` removes it.

  ## Telemetry

  Emits the following events around each compilation run, i.e. the critical
  section guarded by the compiler lock:

    * `[:hologram, :compiler, :start]` - dispatched when a compilation begins,
      with measurement `%{system_time: System.system_time()}`.

    * `[:hologram, :compiler, :stop]` - dispatched when a compilation ends,
      whether it succeeds or raises, with measurement `%{duration: native_time}`
      in `System.monotonic_time/0` native units.
  """

  use Mix.Task.Compiler

  require Logger

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.Cache
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompileInputs
  alias Hologram.Compiler.DataModelInputs
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Compiler.ServerOnlyFunctions
  alias Hologram.Compiler.SharedPageCode
  alias Hologram.Compiler.Tracer
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Derived.Validator, as: DerivedValidator
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator, as: EntityValidator
  alias Hologram.Migration.History
  alias Hologram.Migration.Loader
  alias Hologram.Migrator
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Policy.Validator, as: PolicyValidator
  alias Hologram.Reflection
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Lens
  alias Hologram.Sync.Rules

  # How long an empty lock file is respected before it is presumed abandoned
  # (see the empty-content clause of validate_lock_file_and_proceed_accordingly/2).
  # The floor has two parts: the create-to-write gap the file may legitimately sit
  # empty for (microseconds normally, milliseconds under a preempting scheduler),
  # and the mtime granularity of the filesystem the age is measured against (a full
  # second on some filesystems). Anything above roughly 2 seconds is policy, and the
  # asymmetry picks the value: waiting a few extra seconds in the vanishingly rare
  # abandoned case costs nothing, while removing a live lock reintroduces the very
  # race this handling exists to close.
  # TODO: Consider lowering this towards the 2-second floor. The only cost of a lower
  # value is that abandoned empty locks are cleared sooner, and reaching that state
  # takes a kill signal landing inside the microsecond create-to-write window, so the
  # margin here mostly buys peace of mind. Once the fix has run in CI long enough to
  # show no lock file has ever been removed while its owner was still alive, the
  # margin can shrink.
  @abandoned_empty_lock_grace_period_s 5

  # What a batch after the first is given of what every page shares: nothing, since the first one
  # built it, and nothing removed, since the first one reported it (see build_page_batches/4).
  @later_batch_shared %{
    chunks_dropped?: false,
    entry_files_info: [],
    first_batch?: false,
    removed_pages: []
  }

  # The size in bytes, before the minifying, from which a group of functions that the same pages reach
  # becomes a file of its own (see Hologram.Compiler.SharedPageCode.share/3).
  @min_shared_size 20_000

  @ls_build_dirs [".elixir_ls", ".elixir-tools", ".expert", ".lexical"]

  @doc """
  Removes what the compiler built, in every env.
  """
  @impl Mix.Task.Compiler
  # Mix.Tasks.Clean passes no arguments, so --only can't be seen here, and a plain mix clean has to
  # clean every env. So with --only test the other envs' Hologram builds go too: each of them needs
  # one full build, and a server running in such an env has no bundles until its next compile.
  def clean do
    # One VM lock over it all: a live reload's compile between the two steps would build on what the
    # last compile kept, with its files gone, and a reset during a compile would take that state away
    # from it.
    with_vm_lock(fn ->
      Enum.each(list_build_dirs(), &clean_build_dir/1)

      # Not Cache.reset/0: the modules of this VM's last compile are still loaded, and the next one
      # has to know that (see unload_replaced_modules/3).
      Cache.reset_kept_state()
    end)
  end

  @impl Mix.Task.Compiler
  # If the options are strings, it means that the task was executed directly by the Elixir compiler.
  def run([hd | _tail]) when is_binary(hd) do
    run([])
  end

  @doc """
  Benchmarks: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/mix/tasks/compile.hologram/README.md
  """
  @impl Mix.Task.Compiler
  def run(opts) do
    # Before the default opts, which can't be built when the app isn't on the code path. The order goes
    # first: the first build of an app with a wrong order fails both checks.
    validate_compilers_order!(Mix.Project.config()[:compilers])
    validate_otp_app_on_code_path!()

    opts = Keyword.merge(build_default_opts(), opts)

    # Every build, a release's included - the elixirc_paths are the current environment's. A migration
    # beam the build reuses from another environment never had its compile refuse a draft or a
    # resolve! op.
    if not language_server_build?(opts) do
      Loader.validate_migrations_compiled!(opts[:app_dir])
      # credo:disable-for-next-line Credo.Check.Warning.MixEnv
      Loader.validate_project_no_draft!(Mix.env())
      # credo:disable-for-next-line Credo.Check.Warning.MixEnv
      Loader.validate_project_resolved!(Mix.env())

      write_build_env_file(opts[:build_dir])
    end

    result =
      cond do
        opts[:force?] ->
          opts
          |> put_first_compile()
          |> compile_with_lock()

        # A language server builds in a build root of its own, for its diagnostics: the data model
        # is validated by the developer's own mix invocations, not here.
        language_server_build?(opts) ->
          :noop

        # This invocation never compiles, so the data model is validated here, from the beams, when
        # a module may have changed since the last validation.
        not compiler_enabled?() ->
          validate_uncompiled_data_model!(opts)
          :noop

        true ->
          opts = put_first_compile(opts)

          # No module changed since the compile that validated the data model.
          if nothing_changed?(opts) do
            see_module_info_dump(opts)
            :noop
          else
            compile_with_lock(opts)
          end
      end

    # TODO: Remove this block together with refresh_umbrella_app_manifests/0
    # (see the removal note there), and inline the cond above back into the
    # function body - the result binding exists only to run this afterwards.
    if not language_server_build?(opts) do
      refresh_umbrella_app_manifests()
    end

    result
  end

  @doc false
  # The warning a dev build prints when the given finalized migrations and migration draft (nil for
  # none) don't cover the given data model, or nil when they do (see the moduledoc). A fold that
  # raises doesn't cover it: mix holo.db.migrate reports what raised.
  @spec uncovered_data_model_warning(
          list(%{atom => any}),
          %{atom => any} | nil,
          %{atom => any}
        ) :: String.t() | nil
  def uncovered_data_model_warning(migrations, draft, model) do
    questions = if draft, do: Loader.unresolved(draft.ops), else: []

    cond do
      questions != [] ->
        "warning: the migration draft has questions at #{draft.path}:#{hd(questions).line} - " <>
          "answer them and run mix holo.db.migrate"

      covered?(migrations ++ List.wrap(draft), model) ->
        nil

      true ->
        "warning: the data model has changes the migrations and the draft don't cover - " <>
          "run mix holo.db.migrate"
    end
  end

  @doc false
  # Raises Hologram.CompileError when one of Mix's own compilers comes after :hologram in the given
  # :compilers list of a project (nil for none). Only the first entry of a compiler counts, since Mix
  # runs a task once. A list without :hologram passes: live reload and the tests call the task on
  # their own.
  @spec validate_compilers_order!(list(atom) | nil) :: :ok
  def validate_compilers_order!(compilers) do
    late_compilers =
      compilers
      |> List.wrap()
      |> Enum.uniq()
      |> Enum.drop_while(&(&1 != :hologram))
      |> Enum.filter(&(&1 in Mix.compilers()))

    if late_compilers != [] do
      raise Hologram.CompileError,
        message:
          "mix.exs runs the :hologram compiler before #{inspect(late_compilers)}, but it builds " <>
            "from what they compile - put :hologram after them, like " <>
            "compilers: Mix.compilers() ++ [:hologram]"
    end

    :ok
  end

  defp beam_dir(beam_path) do
    beam_path
    |> to_string()
    |> Path.dirname()
    |> Path.expand()
  end

  defp build_default_opts do
    build_dir = Reflection.build_dir()

    [
      app_dir: Reflection.otp_app_dir(),
      build_dir: build_dir,
      build_lib_dir: Path.join(Mix.Project.build_path(), "lib"),
      bundles_built: fn _built -> :ok end,
      data_model_failed: fn _kind, _reason -> :ok end,
      data_model_ready: fn _entity_types, _role_modules -> :ok end,
      # credo:disable-for-next-line Credo.Check.Warning.MixEnv
      env: Mix.env(),
      esbuild_dir: Reflection.esbuild_dir(),
      # The modules the build takes no notice of. Here so this project's own test suite can leave
      # modules out, like with :component_modules and :page_modules.
      ignored_modules: MapSet.new(),
      index_needs_ready: fn -> :ok end,
      js_dir: Path.join([Reflection.hologram_dep_dir(), "assets", "js"]),
      # TODO: Remove together with the removal in compile/1.
      legacy_bundles_dir: Path.join(Reflection.otp_app_static_dir(), "hologram"),
      next_batch: fn remaining_pages, _links -> MapSet.to_list(remaining_pages) end,
      static_dir: Reflection.bundles_dir(),
      tmp_dir: Path.join(build_dir, "tmp"),
      unicode_versions: &UnicodeDifferences.server_versions/0
    ]
  end

  defp compile(opts) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    start_time = System.monotonic_time()
    :telemetry.execute([:hologram, :compiler, :start], %{system_time: System.system_time()}, %{})

    try do
      Logger.info("Hologram: compiler started")

      maybe_warn_outdated_unicode(opts)

      build_dir = opts[:build_dir]

      File.mkdir_p!(build_dir)
      File.mkdir_p!(opts[:static_dir])
      File.mkdir_p!(opts[:tmp_dir])

      # The dir in the app's static dir that the bundles went to before they moved to the build dir.
      # Removed so that `mix phx.digest` stops digesting the old bundles and releases stop shipping
      # them.
      # TODO: Remove once apps have had a release to upgrade through.
      File.rm_rf(opts[:legacy_bundles_dir])

      # Under the compiler lock, because two installs must not run at once. Each build env has an
      # esbuild dir of its own, like the lock.
      opts =
        Keyword.put_new_lazy(opts, :esbuild_bin_path, fn ->
          Esbuild.install!(opts[:esbuild_dir])
        end)

      module_info_plt_dump_path =
        Path.join(build_dir, Reflection.module_info_plt_dump_file_name())

      call_graph_dump_path = Path.join(build_dir, Reflection.call_graph_dump_file_name())

      compile_inputs_dump_path =
        Path.join(build_dir, Reflection.compile_inputs_dump_file_name())

      # Gone until this compile finishes with every page built, so that a compile that fails, having
      # replaced some bundles, leaves the next one nothing to skip on.
      File.rm(compile_inputs_dump_path)

      compile_state_dump_path =
        Path.join(build_dir, Reflection.compile_state_dump_file_name())

      before_picture_pending_path =
        Path.join(build_dir, Reflection.before_picture_pending_file_name())

      data_layer_pending_path = data_layer_pending_path(opts)

      # A marker is left by a compile that stopped while the dumps on disk were out of step (see
      # where they are written and removed below). Read once, before anything loads or writes them.
      before_picture_pending? = File.exists?(before_picture_pending_path)
      data_layer_pending? = File.exists?(data_layer_pending_path)

      # While a marker is there, the dumps on disk count as not this compile's own, so that it
      # writes the compile state and the before picture whatever its own state says: a stopped
      # compile in another VM may have written them since this VM's last compile.
      dumps_pending? = before_picture_pending? or data_layer_pending?

      # The IR PLT and the call graph are kept between compiles (see Hologram.Compiler.Cache), and
      # the module infos they were last brought in line with, with the modules whose beams a save
      # can rewrite, are the before picture. The IR PLT holds the IR this compile reads, no more:
      # the modules the graph patch rebuilds first, then the ones the walk reaches, then the rest
      # once the graph says what is reachable. The dump stamp is the module info dump's the before
      # picture came from: the one this VM kept, or the one the first compile in a VM loaded. Its
      # mtime is the dump time.
      {cache, old_module_info_plt, before_dump_stamp} =
        load_before_state(
          build_dir,
          %{
            before_picture_pending?: before_picture_pending?,
            call_graph_dump_path: call_graph_dump_path,
            compile_state_dump_path: compile_state_dump_path,
            module_info_plt_dump_path: module_info_plt_dump_path
          },
          sup
        )

      before_dumped_at = stamp_mtime(before_dump_stamp)

      # Listed with the scan, so that the modules kept as editable and the module infos kept with
      # them describe the same moment.
      ignored_modules = opts[:ignored_modules]
      editable_beams = list_editable_beams(ignored_modules)
      editable_modules = MapSet.new(editable_beams, fn {module, _beam_path} -> module end)

      # Read on a cold compile too, so that the modules its full scan covers are forgotten.
      {compiled_modules, compiled_records} =
        editable_beams
        |> Map.new()
        |> Tracer.peek()

      {new_module_info_plt, module_digests_diff, infos_changed?, previous_infos} =
        build_module_info_plt(
          cache,
          old_module_info_plt,
          before_dumped_at,
          editable_beams,
          compiled_modules,
          ignored_modules,
          sup
        )

      # Before anything below calls into the changed modules.
      unload_replaced_modules(module_digests_diff, compiled_modules, %{
        before_dump_stamp: before_dump_stamp,
        cache: cache,
        editable_modules: editable_modules,
        first_compile?: opts[:first_compile?]
      })

      # Seen: a later cold compile that finds this dump needs no check of every loaded module.
      Cache.put_seen_dump_stamp(before_dump_stamp)

      # What a compile that fails on the data model goes back to. The snapshot was taken before the
      # kept state was marked as not to be trusted.
      before = %{
        dump_stamp: before_dump_stamp,
        editable_modules: cache.editable_modules,
        previous_infos: previous_infos
      }

      # Before anything is derived or built from the data model.
      load_data_model!(new_module_info_plt, before, opts)

      # Only now: a compile that fails on the data model leaves the records, so the next one reads
      # the same modules again.
      Tracer.forget(compiled_records)

      # Everything a bundle depends on besides its modules. Kept bundles built with other inputs
      # (another Hologram build, another esbuild, another PCRE2, a setting changed, an Erlang package
      # whose functions only the server can run added or removed) are forgotten before anything reads
      # them, so every page and the runtime are built again (see
      # Hologram.Compiler.Cache.forget_bundles/0).
      bundle_inputs = Compiler.build_bundle_inputs(new_module_info_plt, opts)

      # Taken before anything kept is forgotten below: the IR PLT stays then, their IR included.
      kept_read_modules = derived_read_modules(cache.data_layer)

      cache = keep_bundle_inputs(cache, bundle_inputs)

      # A compile that stopped after writing the data layer dumps and before its before picture was
      # whole left the marker: the kept data layer state, the one an older compile put on disk or
      # this VM's own while another VM's stopped compile wrote the dumps, may not describe them, and
      # after an undo of the edit no diff says so. So nothing of it is kept, and the data layer is
      # derived in full.
      cache = if data_layer_pending?, do: %{cache | data_layer: nil}, else: cache

      # The files esbuild read for the kept bundles, beyond Hologram's own (see
      # Hologram.Compiler.bundle/4): a bundle inlines them, and no beam moves when one is edited.
      # Fingerprinted once, and each kept bundle compared on its own record, so that a bundle that
      # read an older content of a file than another is rebuilt too.
      js_fingerprints =
        cache.js_input_paths
        |> MapSet.to_list()
        |> Compiler.fingerprint_js_inputs(nil)

      # The graph answers module questions from the module info PLT of the compile at hand. Its Erlang
      # info PLT is the cache's, kept and dumped with it. The server-only functions come from the module
      # info PLT, since a module can become or stop being an Ecto repo.
      call_graph = %{
        cache.call_graph
        | module_info_plt: new_module_info_plt,
          erlang_js_dir: Path.join(opts[:js_dir], "erlang"),
          server_only_functions: ServerOnlyFunctions.list(new_module_info_plt)
      }

      changed_modules =
        module_digests_diff.added_modules ++
          module_digests_diff.removed_modules ++ module_digests_diff.edited_modules

      changed_entity_types =
        list_changed_entity_types(
          changed_modules,
          new_module_info_plt,
          old_module_info_plt,
          previous_infos
        )

      # The modules whose own beams are unchanged but whose IR a change of an entity type can change
      # (see CallGraph.list_struct_dependents/4). Read before the patch, like the pages below, and
      # while the IR of the last compile is kept.
      struct_dependents =
        CallGraph.list_struct_dependents(
          call_graph,
          cache.ir_plt,
          changed_entity_types,
          changed_modules
        )

      # What the IR and the graph are brought in line with. Everything read from the beams alone
      # goes by the diff of the beams.
      ir_diff = put_struct_dependents(module_digests_diff, struct_dependents)

      # The Erlang modules of the graph whose digests changed since it was built: with their BEAM files,
      # their hand ports or what compiles them (see Hologram.Compiler.CompiledErlang.digest/4). The
      # module infos hold no Erlang module, so the diff of the beams has none of these.
      changed_erlang_modules = Compiler.check_erlang_modules(call_graph)

      # The graph holds the modules the pages, the runtime and the broadcast callers reach and the
      # struct types, no more (see Hologram.Compiler.build_reach!/2 and
      # CallGraph.build_chunk_reach/4), so only the modules of the diff it holds or must come to
      # hold are patched. On a build into an empty build dir those are the pages and the broadcast
      # callers, from which the walk grows the graph, and the struct types. Narrowed before the patch,
      # since it reads the vertices that code calling an added module already has, and before the walk
      # below, since it reads what the last compile's walk reached. A module that lost a server-only
      # function can be one the graph doesn't hold though client code calls it.
      unlisted_modules =
        list_unlisted_modules(
          module_digests_diff.edited_modules,
          new_module_info_plt,
          old_module_info_plt,
          previous_infos
        )

      graph_diff = CallGraph.narrow_diff(call_graph, ir_diff, unlisted_modules)

      # Before the patch, while the removed and edited modules still have their vertices and their
      # callers: every way a page's bundle depends on a module is a path to that module, so the
      # pages whose bundles can change are the ones these modules reach back to. The exception is
      # what changes through a protocol, where the walk stops: the functions that wait for a task
      # and the waiting copies are checked apart from it (see async_changed_modules/3 and
      # build_changed_waiting_graph/4). The modules include the added ones the graph keeps, since
      # code that isn't added can already call one, like a module removed and then restored. An
      # added module nothing names needs no walk, since it is only reachable through an edited one.
      # The entity types do need one: a module that names one before it exists is rebuilt without an
      # edit. The modules that depend on a changed entity type's struct need none, since each has an
      # edge to the type, its derived Inspect implementation included.
      reaching_modules =
        CallGraph.list_modules_reaching(
          call_graph,
          module_digests_diff.removed_modules ++
            module_digests_diff.edited_modules ++
            graph_diff.added_modules ++
            changed_entity_types ++
            changed_erlang_modules
        )

      # The walk below starts from the pages and reads each page's layout.
      page_modules = list_page_modules(new_module_info_plt, opts)
      Compiler.validate_page_modules(page_modules, new_module_info_plt)

      component_modules = list_component_modules(new_module_info_plt, opts)

      # The IR of every removed and edited module is dropped, the modules that depend on a changed
      # entity type's struct among them, whether or not the graph holds the module: the IR PLT keeps
      # the templatables' IR between compiles, and an edited component no page reaches is read again
      # by the prop usage validation. So is the IR of the modules the derived definitions were
      # resolved from when an entity type changed: it can spell the type's struct, and the struct
      # dependents are found in the graph, which doesn't hold a query builder no page reaches. The IR
      # this compile reads is built as it is asked for: the modules the patch rebuilds first, once
      # their BEAM files are read, since that is what reports a module without debug info, then the
      # ones the walk reaches, then the templatables and what the entry files read.
      ir_plt =
        Compiler.delete_module_ir(
          cache.ir_plt,
          ir_diff.removed_modules ++
            ir_diff.edited_modules ++
            stale_read_modules(kept_read_modules, changed_entity_types)
        )

      # The edited and added modules, which the patch doesn't build. Built before the walk, which
      # reads the edges of a broadcast caller to know where to start. An edited one can be missing
      # from the changed Erlang modules: the graph holds nothing of a module that only now became a
      # broadcast caller.
      patched_modules = graph_diff.edited_modules ++ graph_diff.added_modules

      call_graph
      |> CallGraph.patch(graph_diff)
      |> Compiler.patch_erlang_modules!(
        ir_plt,
        Enum.uniq(changed_erlang_modules ++ patched_modules)
      )
      |> CallGraph.add_non_discoverable_edges()

      # A changed Erlang module counts as edited whatever happened to its BEAM file, since its callers
      # still call it. Only here: the steps above read IR, which an Erlang module has none of. An
      # Elixir module can be in both lists.
      walk_diff = %{
        graph_diff
        | edited_modules: Enum.uniq(graph_diff.edited_modules ++ changed_erlang_modules)
      }

      # Nothing patched and nothing walked: the graph is the one the last finished compile ended with,
      # so what that compile derived from the graph alone still holds.
      graph_unchanged? =
        walk_diff == %{added_modules: [], edited_modules: [], removed_modules: []}

      # Walks the graph from its entries, whatever the last compile reached, and grows it by the
      # modules the patched functions start reaching, their IR included. A compile that left the graph
      # as it was would reach the same again and does not walk.
      if not graph_unchanged?, do: Compiler.build_reach!(call_graph, ir_plt)

      # What the chunks hold is derived from the graph alone, since the graph holds every struct
      # type, which the narrowed diff keeps when one is added or edited, so a compile that left the
      # graph as it was keeps it. With no chunk state kept (after a change of the bundle inputs, or
      # when the compile started from a build dir with no compile state it can use) it is derived
      # again.
      chunk_analysis_kept? = graph_unchanged? and cache.chunks != nil

      # Grows it further by what the chunks hold and no page reaches: the struct functions and
      # exception callbacks of the struct types no page's code names, which the graph holds from the
      # first compile on, their implementations, and what only those call. Before the async MFAs and
      # the app versions are taken, which read the whole graph.
      chunk_reach =
        build_chunk_reach(
          call_graph,
          ir_plt,
          page_modules,
          component_modules,
          chunk_analysis_kept?
        )

      # What neither walk reached is dropped before anything reads the graph as a whole, so that the
      # graph is the one a build into an empty build dir makes. The IR of the dropped modules goes with
      # the IR prune before the bundling.
      prune_call_graph(call_graph, chunk_reach, graph_unchanged?)

      # What the data layer kept of each page's reach that still holds, and the pages whose reach it
      # lists again, if it derives at all (see partition_kept_page_reach/4).
      impl_seeds = impl_seeds(cache.data_layer, call_graph, graph_unchanged?)

      new_impls =
        list_new_impls(
          module_digests_diff,
          new_module_info_plt,
          old_module_info_plt,
          previous_infos
        )

      impl_reaching_modules =
        impl_reaching_modules(reaching_modules, new_impls, new_module_info_plt)

      {kept_page_reach, pages_to_list} =
        partition_kept_page_reach(
          cache.data_layer,
          page_modules,
          impl_seeds,
          impl_reaching_modules
        )

      # The walks of the implementations of the types each kept page holds through rows that still
      # hold (see keep_held_impl_walks/3).
      kept_held_impl_walks =
        keep_held_impl_walks(cache.data_layer, kept_page_reach, impl_reaching_modules)

      # Whether the vocabulary the queries and the operation asks are judged against can have moved
      # (see data_model_changed?/4).
      data_model_changed? =
        data_model_changed?(
          module_digests_diff,
          new_module_info_plt,
          old_module_info_plt,
          previous_infos
        )

      # Listed once, from the module info PLT this compile brought in line with the beams: no beam
      # is read and no module is asked.
      entity_types = Reflection.list_entities(new_module_info_plt)

      # The derived definitions this compile goes by, as far as they are known before the data layer
      # is derived (see check_derived/2). Before the IR prune, which keeps the IR this builds.
      derived_check =
        check_derived(cache.data_layer, %{
          changed_modules: changed_modules,
          data_model_changed?: data_model_changed?,
          entity_types: entity_types,
          ir_plt: ir_plt
        })

      # The shapes of the queries the code writes, which the index needs are derived from (see
      # list_query_shapes/4). Before the IR prune, which drops the IR this builds for a module no
      # page reaches.
      query_shapes =
        list_query_shapes(cache.data_layer, new_module_info_plt, ir_plt, module_digests_diff)

      # Code that waits runs in the scheduler's blocks, so no function is compiled as an async one and
      # none gets a waiting copy.
      # Made with Enum.into/2, because Dialyzer reports the MapSet calls on a set it knows is empty.
      # TODO: in #2996, remove the two sets, with all that reads them.
      async_mfas = Enum.into([], MapSet.new())
      async_copy_mfas = Enum.into([], MapSet.new())

      mfa_sets = %{
        async_mfas: async_mfas,
        copy_mfas: async_copy_mfas,
        pausable_mfas: list_pausable_mfas(call_graph.erlang_info_plt, async_mfas),
        server_only_mfas: CallGraph.server_only_mfas(call_graph)
      }

      copy_changed_modules = copy_changed_modules(cache.encoding_inputs, async_copy_mfas)

      # Read from the same graph as the async MFAs, which still has every function that calls one.
      async_changed_modules =
        async_changed_modules(cache.encoding_inputs, call_graph, async_mfas)

      # The modules whose JavaScript can differ from what the kept bundles hold, which the bundle
      # keep checks below read. The edit's reach stops at protocol functions, so it misses the
      # functions that enter or leave the async set through a protocol, and the ones that call them
      # (see async_changed_modules/3). The set is empty, so that happens only in the first build after
      # one that had functions in it.
      bundle_reaching_modules =
        reaching_modules
        |> MapSet.union(async_changed_modules)
        |> MapSet.union(copy_changed_modules)
        |> MapSet.union(built_in_impl_protocols(new_impls, new_module_info_plt))

      runtime_kept? = runtime_kept?(cache.runtime, graph_unchanged?, module_digests_diff)

      # What the data layer derives from the build (see derive_data_layer!/1) is kept whole while
      # the edit touches nothing it reads (see data_layer_kept?/3): its dumps are on disk from the
      # compile that derived it, and the data layer state holds the statement it rendered for the
      # data model bundle.
      data_layer_kept? =
        data_layer_kept?(
          cache.data_layer,
          %{
            data_model_changed?: data_model_changed?,
            derived_stale?: not match?({:kept, _derived}, derived_check),
            held_impls_changed?:
              held_impls_changed?(
                cache.data_layer,
                Map.keys(kept_page_reach),
                kept_held_impl_walks,
                new_impls
              ),
            kept_page_reach: kept_page_reach,
            migrations_changed?:
              migrations_changed?(
                module_digests_diff,
                new_module_info_plt,
                old_module_info_plt,
                previous_infos
              ),
            own_dumps?: own_dumps?(before_dump_stamp, module_info_plt_dump_path),
            pages_to_list: pages_to_list,
            query_shapes: query_shapes
          },
          opts
        )

      # The chunks' MFAs are listed on the runtime's copy too, and so is the data layer's reach of
      # every page it lists again, and of every page it walks for the types it holds through rows.
      runtime_graph_kept? =
        Enum.all?([runtime_kept?, chunk_analysis_kept?, pages_to_list == [], data_layer_kept?])

      call_graph_for_runtime = build_runtime_graph(call_graph, runtime_graph_kept?, sup)

      templatable_modules = page_modules ++ component_modules

      {template_modules, template_refs, ref_names_by_page} =
        validate_templates(
          templatable_modules,
          page_modules,
          module_digests_diff,
          cache,
          ir_plt,
          new_module_info_plt
        )

      # Before the IR prune, which drops the IR this builds for a module no page reaches.
      maybe_validate_operations!(entity_types, new_module_info_plt, ir_plt, %{
        data_model_changed?: data_model_changed?,
        kept_data_layer: cache.data_layer,
        module_digests_diff: module_digests_diff,
        new_operation_askers:
          list_new_operation_askers(new_module_info_plt, old_module_info_plt, previous_infos)
      })

      # The statement the data model bundle sets the client's data layer constants with, the struct
      # types a synced row can hold and the derived definitions: from the derivation, or kept with
      # the data layer it was derived with.
      %{derived: derived, js: sync_constants_js, row_types: row_types} =
        data_layer_output(data_layer_kept?, %{
          call_graph: call_graph,
          call_graph_for_runtime: call_graph_for_runtime,
          derived_check: derived_check,
          entity_types: entity_types,
          impl_seeds: impl_seeds,
          ir_plt: ir_plt,
          kept_data_layer: cache.data_layer,
          kept_held_impl_walks: kept_held_impl_walks,
          kept_page_reach: kept_page_reach,
          module_info_plt: new_module_info_plt,
          opts: opts,
          pages_to_list: pages_to_list,
          query_shapes: query_shapes,
          supervisor: sup
        })

      # The struct types any page can hold whatever its own code names, through a broadcast, the
      # runtime or a synced row. Cut to the ones with an implementation to follow, so that the value
      # doesn't change with every other struct type broadcasting code starts to name. The chunks'
      # reflection functions are listed for them (see list_chunk_mfas_by_signature/4).
      gate_held_types =
        impl_seeds.types
        |> MapSet.union(row_types)
        |> Compiler.list_types_with_impl(new_module_info_plt)

      # The types the app's own code can pass to a function that broadcasts whatever it is given. The
      # chunks' reflection functions are listed for them too. They are a set of their own because they
      # come from something else: the gate_held_types are found in the call graph and the synced rows,
      # whichever app defines them, and these are all the ones the app itself defines, whether or not
      # the graph or a row leads to them.
      own_types = list_own_types(editable_beams, editable_modules, new_module_info_plt, opts)

      # The types whose implementations every page preloads, in one chunk. They can move on an
      # unchanged graph, since a role module edit derives the data layer again without touching it,
      # and then the chunks are grouped again, on a runtime graph made for that if none was. So can
      # the gate_held_types and the app's own types, which the chunks' reflection functions are
      # listed for.
      held_types = MapSet.intersection(row_types, impl_types(cache.chunks, chunk_reach))

      chunk_analysis_kept? =
        chunk_analysis_kept?(chunk_analysis_kept?, cache.chunks, %{
          gate_held_types: gate_held_types,
          held_types: held_types,
          own_types: own_types
        })

      {chunk_reach, call_graph_for_runtime} =
        ensure_chunk_reach(chunk_reach, call_graph_for_runtime, chunk_analysis_kept?, %{
          call_graph: call_graph,
          component_modules: component_modules,
          ir_plt: ir_plt,
          page_modules: page_modules,
          supervisor: sup
        })

      # Taken again, since that walk can have found a type the kept chunks don't know of. What it
      # built has to reach the graph dump too.
      impl_types = impl_types(cache.chunks, chunk_reach)
      held_types = MapSet.intersection(row_types, impl_types)
      ported_mfas = ported_mfas(cache.chunks, chunk_reach, call_graph)
      graph_unchanged? = graph_still_unchanged?(graph_unchanged?, chunk_reach)

      runtime_analysis = runtime_analysis(cache.runtime, call_graph_for_runtime, runtime_kept?)
      runtime_mfas = runtime_analysis.mfas

      # The types only the runtime's error code names whose implementations every page preloads: the
      # browser makes these exceptions itself, so no server reply names their chunks.
      error_impl_types = MapSet.intersection(runtime_analysis.error_types, impl_types)

      # The MFAs of each chunk, by its signature, listed while the runtime graph still holds the
      # runtime's MFAs (build_pages_graph/3 below takes them out), and kept when the analysis is.
      #
      # They come with the option rules that are off (see
      # Hologram.Compiler.CallGraph.list_chunk_mfas_with_off_rules/5), which the pages are listed with.
      {chunk_mfas_by_signature, off_rules} =
        list_chunk_mfas_by_signature(cache.chunks, chunk_reach, call_graph_for_runtime, %{
          gate_held_types: gate_held_types,
          held_types: held_types,
          impl_seeds: impl_seeds,
          own_types: own_types,
          page_modules: page_modules,
          runtime_analysis: runtime_analysis
        })

      # What the runtime's dynamic calls open for every page, taken while the runtime graph still
      # holds the runtime's MFAs (build_pages_graph/3 below takes them out), and kept when they are.
      runtime_dynamic_calls =
        list_runtime_dynamic_calls(
          cache.runtime,
          call_graph_for_runtime,
          runtime_analysis,
          ir_plt,
          runtime_kept?
        )

      # Which reflection functions each page can call (see Hologram.Compiler.DynamicCallGate): given
      # to every listing of pages, the kept pages' relisting included.
      gate = %{
        ir_plt: ir_plt,
        pausable_execution?: call_graph.pausable_execution?,
        runtime: runtime_dynamic_calls
      }

      # Derived before the graph is split into runtime and page parts, so that the
      # applications reached from pages are named as well. Kept whenever the runtime's MFAs are: the
      # graph is the same then, and no dependency was edited.
      app_versions =
        build_app_versions(
          cache.app_versions,
          call_graph_for_runtime,
          module_digests_diff,
          graph_unchanged?
        )

      call_graph_for_pages =
        build_pages_graph(call_graph_for_runtime, runtime_analysis.shared_mfas, off_rules)

      # Every page loads the runtime script, so the JS bindings it registers are available
      # app-wide. A page bundle registering them again would only bundle a second copy of the
      # imported JavaScript module, which the two would then take turns overwriting.
      runtime_js_binding_modules =
        runtime_analysis.eager_mfas
        |> Compiler.list_js_import_modules(ir_plt, new_module_info_plt)
        |> MapSet.new()

      # The optional runtime subsystems this build ships (see runtime_subsystems/1), rendered into
      # the runtime entry file and kept with its bundle as one of its inputs.
      subsystems = runtime_subsystems(entity_types)

      # The runtime bundle is kept like a page's: rebuilt when its inputs differ from the ones it
      # was built from, when a module it carries was edited or had its waiting functions or copies
      # changed, or when its file is gone. The client config it sets is one of its inputs (see
      # Hologram.Compiler.client_config/0): the pages carry none of it. The error bundle holds the
      # functions of the runtime that only error reporting needs, and is kept or rebuilt with it.
      client_config = Compiler.client_config()

      runtime_bundle_kept? =
        keep_runtime_bundle?(cache.runtime, bundle_reaching_modules,
          app_versions: app_versions,
          client_config: client_config,
          js_binding_modules: runtime_js_binding_modules,
          js_fingerprints: js_fingerprints,
          ported_mfas: ported_mfas,
          runtime_analysis: runtime_analysis,
          static_dir: opts[:static_dir],
          subsystems: subsystems
        )

      # Whether every page's bundle lists its atoms: every page loads the runtime, and can load any
      # chunk later.
      list_atoms? =
        Compiler.looks_up_atoms?(runtime_mfas) or
          Enum.any?(chunk_mfas_by_signature, fn {_signature, mfas} ->
            Compiler.looks_up_atoms?(mfas)
          end)

      # A page's waiting copies can change through a protocol, where the edit's reach stops, so the
      # kept pages' copies are checked when the graph they were listed on can have changed.
      checked_waiting_graph =
        build_changed_waiting_graph(graph_unchanged?, call_graph, mfa_sets, %{
          kept_inputs: cache.encoding_inputs,
          page_modules: page_modules,
          pages_plt: cache.pages_plt,
          walk_diff: walk_diff
        })

      {pages_to_rebuild, kept_pages} =
        Compiler.partition_pages_to_rebuild(page_modules, call_graph_for_pages,
          gate: gate,
          js_fingerprints: js_fingerprints,
          list_atoms?: list_atoms?,
          mfa_sets: mfa_sets,
          page_mfas_plt: cache.page_mfas_plt,
          pages_plt: cache.pages_plt,
          pending_pages: cache.pending_pages,
          reaching_modules: bundle_reaching_modules,
          static_dir: opts[:static_dir],
          rebuild_all?: runtime_js_bindings_changed?(cache.runtime, runtime_js_binding_modules),
          relist_all?:
            relist_all_pages?(cache, %{
              off_rules: off_rules,
              runtime_dynamic_calls: runtime_dynamic_calls,
              shared_mfas: runtime_analysis.shared_mfas
            }),
          waiting_graph: checked_waiting_graph
        )

      removed_pages = list_removed_pages(cache, page_modules)

      {pages_to_rebuild, kept_pages} =
        rebuild_sharing_pages(pages_to_rebuild, kept_pages, page_modules, removed_pages)

      # A compile that kept the runtime's MFAs has no pages graph yet: it lists no kept page, so it
      # needs one only for pages to rebuild, and one that rebuilds none makes none.
      call_graph_for_pages =
        ensure_pages_graph(call_graph_for_pages, call_graph, pages_to_rebuild, %{
          off_rules: off_rules,
          shared_mfas: runtime_analysis.shared_mfas,
          supervisor: sup
        })

      # Pending until their bundles are built, so that the pages this compile does not get to are
      # rebuilt by the next one, whether or not its own edit reaches them. The removed ones are
      # pending until the first batch reports them (see finish_batch/5), so that the next compile
      # does when this one fails before that: a page no compile has built has no state to tell of it.
      Cache.put_pending_pages(pages_to_rebuild ++ removed_pages)

      old_page_states = list_old_page_states(pages_to_rebuild, cache.pages_plt)
      removed_page_states = list_old_page_states(removed_pages, cache.pages_plt)

      recorded_pages =
        MapSet.new(old_page_states, fn {page_module, _page_state} -> page_module end)

      # A page to rebuild that no compile has built has no state to take its modules from, which is
      # every page on a build into an empty build dir or on the first compile in a VM, so it is
      # listed here, before the prune, and what it reaches stands in for one; its batch reuses the
      # list. The pages with a state, every page a live-reload save rebuilds, are listed with their
      # batches.
      unrecorded_reach_by_page =
        pages_to_rebuild
        |> Enum.reject(&MapSet.member?(recorded_pages, &1))
        |> Compiler.list_bundle_reach_by_page(call_graph_for_pages, gate: gate)

      # The modules each page reaches: as its last built state recorded them, or as this compile
      # lists them for a page that has no state.
      modules_by_page =
        Enum.map(kept_pages ++ old_page_states, fn {page_module, page_state} ->
          {page_module, page_state.modules}
        end) ++
          Enum.map(unrecorded_reach_by_page, fn {page_module, reach} ->
            {page_module, page_state_modules(reach.mfas)}
          end)

      # The IR an earlier compile kept that no page or the runtime reaches any more is dropped in
      # two steps. The modules neither this compile's listings nor any page's last built state
      # names go here, before the bundling. What only the old state of a page to rebuild names
      # goes once the batches have listed the page again (see drop_unreached_modules/2). A
      # component no page reaches keeps no IR: the prop usage validation builds it when it checks
      # the component (see validate_prop_usages/4). A page rebuilt reads mostly what its old state
      # names, and the IR it reads for the first time is built with its batch. The IR of a page
      # with no state is kept too: on a build into an empty build dir the diff has just built the
      # IR of every module, which pruning it would only have the pages build again. A kept page
      # renders no entry file this time, but this prune leaves its IR, so that a later compile that
      # does rebuild it finds the IR it reads. Only the IR deleted above can be missing, like that of
      # a module the derived definitions were resolved from after an entity type changed, and it's
      # built again when something reads it. The chunks' modules are kept like the runtime's: their
      # entry files read the same IR. So are the modules the derived definitions were resolved from,
      # which the next compile resolves them from again (see check_derived/2).
      #
      # A module only an old state names goes here if the graph doesn't hold it. The dependents of a
      # changed struct are looked up in the graph, so what is kept of such a module would miss the
      # change, and be used if a later compile's page reaches the module again. Its IR can be back
      # since the graph dropped it: the validations build the IR of what they check. The manually ported
      # modules keep their IR even when the graph doesn't hold them: none of them names an entity type
      # that hides a value, so their IR can't go stale with a secret in it.
      graph_modules = CallGraph.modules(call_graph)

      graph_modules_by_page =
        Enum.map(modules_by_page, fn {page_module, modules} ->
          {page_module, MapSet.intersection(modules, graph_modules)}
        end)

      kept_modules =
        list_kept_modules(
          runtime_mfas ++ chunk_mfas(chunk_mfas_by_signature),
          graph_modules_by_page,
          derived.read_modules,
          new_module_info_plt
        )

      Compiler.prune_ir_plt(ir_plt, kept_modules)

      # What the functions' JavaScript depends on besides their modules, kept between compiles (see
      # Hologram.Compiler.Cache): the next compile compares its own with these to tell whose
      # JavaScript changed without an edit.
      encoding_inputs = %{
        async_copy_mfas: async_copy_mfas,
        async_mfas: async_mfas,
        client_stacktraces?: Hologram.client_stacktraces?()
      }

      # The stack trace metadata of every module, which the bundles look up instead of asking the
      # VM about each module once per bundle. Built only when client stack traces are on, since the
      # bundles register no metadata otherwise. Kept between compiles and patched with the diff.
      module_metadata =
        build_module_metadata(cache.module_metadata, module_digests_diff, new_module_info_plt)

      # The data model bundle this build serves, none without the data layer: written or kept with
      # the first batch (see write_data_model_bundle/2). Asked for here, before any bundling, so
      # that a bundle over the size limit fails the compile before any bundle is written.
      data_model_bundle =
        Compiler.data_model_bundle(sync_constants_js, subsystems, opts[:static_dir])

      entry_file_opts =
        Keyword.merge(opts,
          compiled_erlang_plt: PLT.start(supervisor: sup),
          erlang_info_plt: call_graph.erlang_info_plt,
          module_info_plt: new_module_info_plt,
          module_metadata: module_metadata,
          ported_mfas: ported_mfas,
          ref_names_by_page: ref_names_by_page,
          subsystems: subsystems
        )

      # The entry files of the runtime and the error bundle, none when they are kept, and the names of
      # their atoms, which a chunk of their own registers (see
      # Hologram.Compiler.build_runtime_atoms_js/1).
      {runtime_entry_files_info, runtime_body_atoms} =
        if runtime_bundle_kept? do
          {[], cache.runtime.body_atoms}
        else
          # The runtime entry file is rendered before the batches, so the IR it reads is built here,
          # and only here: a kept runtime reads none. Each batch builds its pages' before rendering
          # theirs.
          runtime_mfas
          |> Compiler.list_ir_modules(new_module_info_plt)
          |> then(&Compiler.build_missing_module_defs!(ir_plt, &1, new_module_info_plt))

          error_mfas = runtime_analysis.error_mfas

          error_entry_file_path =
            Compiler.create_error_bundle_entry_file(
              error_mfas,
              ir_plt,
              mfa_sets,
              Keyword.put(
                entry_file_opts,
                :runtime_js_binding_modules,
                runtime_js_binding_modules
              )
            )

          runtime_entry_file_path =
            Compiler.create_runtime_entry_file(
              runtime_analysis.eager_mfas,
              ir_plt,
              mfa_sets,
              app_versions,
              Keyword.put(entry_file_opts, :error_bundle, %{
                js: File.read!(error_entry_file_path),
                mfas: error_mfas
              })
            )

          runtime_body_atoms =
            Compiler.list_runtime_body_atoms(
              runtime_entry_file_path,
              error_entry_file_path,
              opts[:js_dir]
            )

          {[
             {nil, runtime_entry_file_path, "runtime"},
             {nil, error_entry_file_path, "runtime-errors"}
           ], runtime_body_atoms}
        end

      # Listed on the full graph: the pages' graph has lost the runtime's MFAs.
      pattern_makers = CallGraph.list_pattern_makers(call_graph)

      used_regex_properties =
        used_regex_properties(chunk_analysis_kept?, cache.chunks, pattern_makers, entity_types)

      chunk_entry_file_opts =
        Keyword.merge(entry_file_opts,
          runtime_body_atoms: runtime_body_atoms,
          runtime_js_binding_modules: runtime_js_binding_modules,
          used_regex_properties: used_regex_properties
        )

      # The chunks as bundled, by signature, with their sizes: the kept state's when the analysis is
      # kept, else folded from the listing (see Hologram.Compiler.fold_chunks/4).
      %{chunks: chunks, sizes: chunk_sizes} =
        fold_chunks(
          chunk_analysis_kept?,
          cache.chunks,
          chunk_mfas_by_signature,
          ir_plt,
          mfa_sets,
          Keyword.merge(chunk_entry_file_opts,
            held_types: held_types,
            pattern_makers: pattern_makers,
            sizes:
              reusable_chunk_sizes(
                cache.chunks,
                bundle_reaching_modules,
                encoding_inputs_kept?(cache.encoding_inputs, encoding_inputs)
              )
          )
        )

      chunks =
        chunks
        |> Compiler.put_regex_chunks(used_regex_properties)
        |> Compiler.put_runtime_atoms_chunk(runtime_mfas)
        |> Compiler.put_code_chunks()
        |> Compiler.put_file_system_chunk()

      kept_chunk_bundles_info =
        keep_chunk_bundles(cache.chunks, chunks, bundle_reaching_modules,
          js_bindings_changed?:
            runtime_js_bindings_changed?(cache.runtime, runtime_js_binding_modules),
          js_fingerprints: js_fingerprints,
          runtime_atoms_changed?: runtime_atoms_changed?(cache.runtime, runtime_body_atoms),
          static_dir: opts[:static_dir],
          used_regex_properties_changed?:
            used_regex_properties_changed?(cache.chunks, used_regex_properties)
        )

      chunks_to_build = Map.drop(chunks, Map.keys(kept_chunk_bundles_info))

      # The entry files are rendered before the batches like the runtime's, from IR built here: a
      # kept chunk reads none, and a chunk rebuilt on a kept analysis may read IR a new VM lacks.
      chunk_entry_files_info =
        create_chunk_entry_files(
          chunks_to_build,
          ir_plt,
          mfa_sets,
          chunk_entry_file_opts
        )

      Cache.put_app_versions(app_versions)
      Cache.put_encoding_inputs(encoding_inputs)
      Cache.put_module_metadata(module_metadata)
      Cache.put_template_modules(template_modules)
      Cache.put_template_refs(template_refs)

      chunk_analysis = %{
        gate_held_types: gate_held_types,
        held_types: held_types,
        impl_types: impl_types,
        off_rules: off_rules,
        own_types: own_types,
        ported_mfas: ported_mfas,
        used_regex_properties: used_regex_properties
      }

      keep_chunk_state(
        cache.chunks,
        kept_chunk_bundles_info,
        chunks,
        chunk_sizes,
        chunk_analysis
      )

      keep_runtime_state(
        cache.runtime,
        runtime_entry_files_info,
        runtime_analysis,
        runtime_dynamic_calls
      )

      # The after picture, for the first compile in the next VM: the bundles on disk, what they were
      # built from, and the pages this compile is about to build or report as removed, pending.
      # Written before the before picture, so that a compile that dies between the two leaves the
      # pending pages next to the infos they were computed from, or an older picture; either way the
      # next compile rebuilds or reports them. Written again once the batches are done.
      #
      # The before picture marker says, until both are written, that the call graph dump and the
      # module info dump may not be one picture: a compile that stops between the two leaves the
      # edit's graph next to the infos from before it, which a later compile must not load (see
      # load_before_state/3).
      File.write!(before_picture_pending_path, "")

      dump_compile_state(
        before_dump_stamp,
        compile_state_dump_path,
        module_info_plt_dump_path,
        dumps_pending?
      )

      dump_before_picture(before_dump_stamp, call_graph, new_module_info_plt,
        call_graph_dump_path: call_graph_dump_path,
        changed_erlang_modules: changed_erlang_modules,
        dumps_pending?: dumps_pending?,
        graph_unchanged?: graph_unchanged?,
        infos_changed?: infos_changed?,
        module_info_plt_dump_path: module_info_plt_dump_path
      )

      # The compile state dump holds the data layer state derived or kept now, and the module info
      # and call graph dumps the infos and graph it was derived against, so the dumps, the state and
      # the before picture agree. Until here a compile that stops, killed or raising, after the data
      # layer dumps were written (see derive_data_layer_with!/2) leaves them next to a state and a
      # before picture that don't describe them, and after an undo of the edit no diff would say so.
      remove_pending_marker!(before_picture_pending_path)

      remove_pending_marker!(data_layer_pending_path)

      # The dump stamp is kept with the infos, since the reuse guard compares them against its mtime
      # (see Hologram.Compiler.Cache), and the next compile tells this dump from another VM's by it.
      # After everything that patches the IR PLT and the call graph, so that a compile that fails
      # there leaves the before picture of the last finished one, against which the partly patched
      # IR PLT and call graph are patched again. Before the bundling, so that a compile that fails
      # there leaves this picture, and the next compile rebuilds the pages it left pending.
      module_info_dump_stamp = Compiler.module_info_dump_stamp(module_info_plt_dump_path)

      Cache.put_module_infos(module_info_dump_stamp, editable_modules)

      # Once the data layer is derived or kept and this compile's before picture is written, so that
      # a compile failing here leaves the picture the data layer was derived against: the next one
      # keeps that data layer and calls this again. Before the bundling, like the data model hook.
      opts[:index_needs_ready].()

      old_build_static_artifacts =
        opts[:static_dir]
        |> File.ls!()
        |> Enum.map(fn file_name -> Path.join(opts[:static_dir], file_name) end)

      # A kept bundle is the file an earlier compile wrote, with the digest it recorded, so it
      # belongs in the page digest PLT and among the artifacts the cleanup below keeps. So does the
      # bundle a page still to rebuild had: it is served until its new one replaces it, which is
      # never when the compile stops before the page's batch. The chunk bundles the kept state
      # names are served too until the first batch replaces the ones to rebuild. With them, the
      # struct types the client code of each page names, as its last built state recorded them,
      # which decide the chunks the page preloads, and the files it loads the code it shares with
      # other pages from.
      kept_runtime = if(runtime_bundle_kept?, do: cache.runtime)

      served_page_states =
        kept_pages ++ list_served_page_states(old_page_states, opts[:static_dir])

      bundles =
        %{
          chunks:
            initial_chunk_bundles_info(
              cache.chunks,
              kept_chunk_bundles_info,
              chunks_to_build,
              opts[:static_dir]
            ),
          error: kept_runtime[:error_bundle_info],
          page_chunk_types:
            Map.new(kept_pages ++ old_page_states, fn {page_module, page_state} ->
              {page_module, page_state.chunk_types}
            end),
          pages:
            Map.new(served_page_states, fn {page_module, page_state} ->
              {page_module, page_state.bundle_info}
            end),
          runtime: kept_runtime[:bundle_info],
          shared_by_page:
            Map.new(served_page_states, fn {page_module, page_state} ->
              {page_module, page_state.shared_bundle_infos}
            end)
        }

      # The links a page's last built state found, or its own listing found for a page with no
      # state. The scheduler reads the open pages' links only, and an open page's links move only
      # by the edit at hand.
      links = Compiler.list_page_links(modules_by_page, page_modules)

      batch_context = %{
        # The server callback analyses the batches compute, each templatable's once, whichever
        # batch reaches it first. Stopped with the supervisor.
        analyses: PLT.start(supervisor: sup),
        app_versions: app_versions,
        atom_lookup_types: Compiler.list_atom_lookup_types(chunks),
        call_graph: call_graph_for_pages,
        chunk_entry_files_info: chunk_entry_files_info,
        chunk_sizes: chunk_sizes,
        chunk_analysis: chunk_analysis,
        chunks: chunks,
        client_config: client_config,
        code_script_types: Compiler.list_code_script_types(chunks),
        data_model_bundle: data_model_bundle,
        entry_file_opts: entry_file_opts,
        error_impl_types: error_impl_types,
        file_system_types: Compiler.list_file_system_types(chunks),
        gate: gate,
        held_types: held_types,
        ir_plt: ir_plt,
        kept_chunk_bundles_info: kept_chunk_bundles_info,
        links: links,
        list_atoms?: list_atoms?,
        listed_reach_by_page: Map.new(unrecorded_reach_by_page),
        mfa_sets: mfa_sets,
        module_info_plt: new_module_info_plt,
        # The removed pages' too: a file only they loaded goes with them.
        old_shared_digests_by_page:
          Map.new(old_page_states ++ removed_page_states, fn {page_module, page_state} ->
            {page_module, shared_digests(page_state.shared_bundle_infos)}
          end),
        opts: opts,
        pattern_makers: pattern_makers,
        pattern_making_types: Compiler.list_pattern_making_types(chunks, pattern_makers),
        ported_function_names:
          Compiler.list_runtime_ported_function_names(subsystems, ported_mfas),
        read_graph: nil,
        runtime_analysis: runtime_analysis,
        runtime_body_atoms: runtime_body_atoms,
        runtime_file_scripts: file_scripts(runtime_mfas),
        runtime_js_binding_modules: runtime_js_binding_modules,
        shared_regex_scripts:
          Compiler.list_shared_regex_scripts(runtime_mfas, pattern_makers, entity_types),
        subsystems: subsystems,
        supervisor: sup,
        waiting_graph:
          ensure_waiting_graph(checked_waiting_graph, pages_to_rebuild, call_graph, mfa_sets)
      }

      # The chunk registry names the chunks the kept state names until the first batch replaces
      # them, so a page served meanwhile is given chunks that are on disk.
      # What needs the file system's script goes by the code of those chunks too, and by the code of
      # the old runtime, which is served until then as well. So the ported functions the registry names
      # are the old runtime's, or none when they aren't known (see initial_ported_function_names/1).
      initial_file_system_types =
        initial_file_system_types(cache.chunks, chunks, chunks_to_build)

      initial_file_scripts = initial_file_scripts(cache.runtime)

      initial_ported_function_names = initial_ported_function_names(cache.runtime)

      dump_chunk_registry_plt(bundles, %{
        batch_context
        | file_system_types: initial_file_system_types,
          ported_function_names: initial_ported_function_names,
          runtime_file_scripts: initial_file_scripts
      })

      dump_page_digest_plt(bundles, batch_context)

      remaining_pages = MapSet.new(pages_to_rebuild)

      # What every page shares is bundled with the first batch.
      shared_entry_files_info =
        runtime_entry_files_info ++
          Enum.map(chunk_entry_files_info, fn {_signature, signature_digest, entry_file_path} ->
            {signature_digest, entry_file_path, "chunk"}
          end)

      bundles =
        build_batches(
          remaining_pages,
          %{
            chunks_dropped?: chunks_dropped?(cache.chunks, chunks),
            entry_files_info: shared_entry_files_info,
            first_batch?: true,
            removed_pages: removed_pages
          },
          bundles,
          batch_context
        )

      # After the batches, so that no page they build waits for it.
      reach = %{
        chunk_mfas_by_signature: chunk_mfas_by_signature,
        ir_plt: ir_plt,
        module_info_plt: new_module_info_plt,
        modules_by_page: modules_by_page,
        pages_plt: cache.pages_plt,
        read_modules: derived.read_modules,
        runtime_mfas: runtime_mfas
      }

      drop_unreached_modules(old_page_states, reach)

      # The pages built are in their states now, and no longer pending. The module info dump on disk
      # is the one this compile wrote or kept, so only a change of the state writes it.
      dump_compile_state(
        module_info_dump_stamp,
        compile_state_dump_path,
        module_info_plt_dump_path,
        dumps_pending?
      )

      # Whatever ended the batches, the static dir keeps the bundles the page digest PLT names, the
      # runtime bundle, the error bundle, the data model bundle, the chunk bundles and the files with
      # the code that those pages share.
      served_bundles_info = list_served_bundles_info(bundles)

      named_build_static_artifacts =
        served_bundles_info
        |> Enum.flat_map(&bundle_file_paths/1)
        |> Enum.concat(data_model_bundle_artifacts(data_model_bundle))

      Enum.each(old_build_static_artifacts -- named_build_static_artifacts, &File.rm/1)

      # Before the compile inputs: CompileInputs doesn't track this record, so a compile that
      # recorded its inputs and then failed to write the record would let the next one skip and
      # leave a stale limit behind.
      maybe_write_max_write_batch_size_file(bundles.runtime, build_dir)

      # The world as this compile leaves it, for the first compile in the next VM to compare with (see
      # Hologram.Compiler.CompileInputs). None while a page is pending: the next compile must run to
      # build it, whatever changed.
      maybe_record_compile_inputs(served_bundles_info, compile_inputs_dump_path, opts)

      Logger.info("Hologram: compiler finished")

      :ok
    after
      duration = System.monotonic_time() - start_time
      :telemetry.execute([:hologram, :compiler, :stop], %{duration: duration}, %{})
      DynamicSupervisor.stop(sup)
    end
  end

  # The versions of the applications the graph reaches, kept between compiles: they are a fact of the
  # graph, so a compile that left it as it was keeps them, unless a dependency outside the graph was
  # edited, which can move a version (see Hologram.Compiler.app_versions_changed?/2). Any change of
  # the graph can move the set: an edited function can start calling an application the graph didn't
  # reach, or stop calling one nothing else reaches, whether or not a module was built or dropped.
  defp build_app_versions(nil, call_graph, _module_digests_diff, _graph_unchanged?) do
    Compiler.build_app_versions(call_graph)
  end

  defp build_app_versions(kept_app_versions, call_graph, module_digests_diff, graph_unchanged?) do
    if graph_unchanged? and
         not Compiler.app_versions_changed?(module_digests_diff, Reflection.otp_app()) do
      kept_app_versions
    else
      Compiler.build_app_versions(call_graph)
    end
  end

  # The files of the data model bundle the build serves, which the cleanup at the end keeps.
  defp data_model_bundle_artifacts(nil), do: []

  defp data_model_bundle_artifacts(data_model_bundle) do
    [
      data_model_bundle.static_bundle_path,
      Compiler.gzip_path(data_model_bundle.static_bundle_path)
    ]
  end

  # The pages graph is shared with the batches once, and only when a page is left to list: the
  # runtime and the chunks alone read no page's reach, and a page listed before the batches has its
  # reach already. So a compile with no page to list neither waits for the pages graph nor copies it.
  defp build_batches(remaining_pages, shared, bundles, context) do
    if Enum.all?(remaining_pages, &Map.has_key?(context.listed_reach_by_page, &1)) do
      build_page_batches(remaining_pages, shared, bundles, context)
    else
      CallGraph.with_shared_graph(context.call_graph, fn read_graph ->
        build_page_batches(
          remaining_pages,
          shared,
          bundles,
          %{context | read_graph: read_graph}
        )
      end)
    end
  end

  # Returns the module info PLT of this compile, which is the cache's, the module digests diff,
  # whether any entry changed, and the entries a warm compile replaced or removed (none for a cold
  # one, which has nothing to go back to). A cold compile reads every module against the dump, diffs the two
  # PLTs, copies the result into the cache's PLT, once, and compares the two PLTs' entries. A warm
  # one brings the cache's PLT in line in place, reading the modules the compiler reported and the
  # beams whose mtime or size moved among the beams a save can rewrite, and takes the diff from that
  # scan (see Hologram.Compiler.patch_module_info_plt!/5). The cache holds the editable modules only
  # between two finished compiles, so nil means cold.
  defp build_module_info_plt(
         %{editable_modules: nil} = cache,
         old_plt,
         dumped_at,
         _editable_beams,
         _compiled_modules,
         ignored_modules,
         sup
       ) do
    new_plt =
      Compiler.build_module_info_plt!(old_plt, dumped_at,
        ignored_modules: ignored_modules,
        supervisor: sup
      )

    module_digests_diff = Compiler.diff_module_info_plts(old_plt, new_plt)
    new_infos = PLT.get_all(new_plt)

    PLT.put(cache.module_info_plt, Map.to_list(new_infos))

    # An entry whose mtime moved but whose digest did not is a change the diff does not show, but
    # the dump must record it, or the next scan reads that beam again.
    {cache.module_info_plt, module_digests_diff, new_infos != PLT.get_all(old_plt), %{}}
  end

  # The editable beams come without the ignored modules (see list_editable_beams/1).
  defp build_module_info_plt(
         cache,
         _old_plt,
         dumped_at,
         editable_beams,
         compiled_modules,
         _ignored_modules,
         _sup
       ) do
    {module_digests_diff, infos_changed?, previous_infos} =
      Compiler.patch_module_info_plt!(
        cache.module_info_plt,
        dumped_at,
        cache.editable_modules,
        editable_beams,
        compiled_modules
      )

    {cache.module_info_plt, module_digests_diff, infos_changed?, previous_infos}
  end

  # Built once per VM when client stack traces are on, then patched with each compile's diff. Nothing
  # kept, or stack traces just turned on: built in full.
  defp build_module_metadata(kept_metadata, module_digests_diff, module_info_plt) do
    cond do
      not Hologram.client_stacktraces?() ->
        nil

      kept_metadata == nil ->
        Compiler.build_module_metadata(module_info_plt)

      true ->
        Compiler.patch_module_metadata(kept_metadata, module_digests_diff)
    end
  end

  # Builds the pages still to rebuild in the batches the :next_batch option asks for, and with the
  # first one what every page shares - the runtime, the data model bundle and the chunks - given as
  # %{entry_files_info: ..., first_batch?: true}, along with what the compile finds removed, and
  # returns the bundles the page digest PLT names once the batches stop: the ones built, and for the
  # pages the batches did not get to, the ones they had. What every page shares is built even when the
  # first answer is :stop, since the pages kept and the pages built both load it. The removed pages
  # and chunks are reported then too. When pages share code, any other answer builds every page left:
  # the files with that code are made from the lists of all of them.
  defp build_page_batches(remaining_pages, shared, bundles, context) do
    case next_batch(remaining_pages, context) do
      :stop ->
        bundle_batch([], shared, bundles, context)

      asked_pages ->
        page_modules = put_sharing_pages(asked_pages, remaining_pages)
        new_bundles = bundle_batch(page_modules, shared, bundles, context)
        new_remaining_pages = MapSet.difference(remaining_pages, MapSet.new(page_modules))

        build_page_batches(new_remaining_pages, @later_batch_shared, new_bundles, context)
    end
  end

  # What the kept pages' copies are checked on (see
  # Hologram.Compiler.partition_pages_to_rebuild/3). None when it can't differ from the graph they
  # were listed on (see waiting_graph_changed?/3), or when no page has waiting code: there's nothing
  # to check then.
  defp build_changed_waiting_graph(true, _call_graph, _mfa_sets, _context), do: nil

  defp build_changed_waiting_graph(false, call_graph, mfa_sets, context) do
    if waiting_graph_changed?(context.kept_inputs, mfa_sets, context.walk_diff) and
         waiting_page?(context.page_modules, context.pages_plt) do
      CallGraph.build_waiting_graph(call_graph, mfa_sets)
    end
  end

  # What each page's copies are listed on (see Hologram.Compiler.list_page_copy_mfas/3): the graph the
  # kept pages were checked on, when there is one (see build_changed_waiting_graph/4). None when no
  # page is rebuilt either: nothing reads it then.
  defp ensure_waiting_graph(nil, [], _call_graph, _mfa_sets), do: nil

  defp ensure_waiting_graph(nil, _pages_to_rebuild, call_graph, mfa_sets) do
    CallGraph.build_waiting_graph(call_graph, mfa_sets)
  end

  defp ensure_waiting_graph(waiting_graph, _pages_to_rebuild, _call_graph, _mfa_sets),
    do: waiting_graph

  # The graph the pages are listed on: the runtime's copy without the runtime's MFAs, since every page
  # leaves out what the runtime bundle carries, with the option rules that are off for the pages. None
  # while there is no runtime copy (see build_runtime_graph/3 and ensure_pages_graph/4).
  defp build_pages_graph(nil, _shared_mfas, _off_rules), do: nil

  defp build_pages_graph(call_graph_for_runtime, shared_mfas, off_rules) do
    call_graph_for_runtime
    |> CallGraph.remove_runtime_mfas!(shared_mfas)
    |> CallGraph.turn_off_option_rules(off_rules.pages)
  end

  # Grows the graph to hold the chunks' code (see Hologram.Compiler.build_chunk_reach!/4) and returns
  # the chunks' entry vertices by type and by exception callback with the modules built. None on a
  # compile that keeps the chunk analysis: the graph holds the chunks' code since the compile that
  # last changed it.
  defp build_chunk_reach(_call_graph, _ir_plt, _page_modules, _component_modules, true), do: nil

  defp build_chunk_reach(call_graph, ir_plt, page_modules, component_modules, false) do
    Compiler.build_chunk_reach!(call_graph, ir_plt, page_modules, component_modules)
  end

  # The copy of the graph the runtime's MFAs and the chunks' are listed on, and the data layer's
  # reach of every page it lists again or walks for the types it holds through rows, without the
  # manually ported MFAs. None when the runtime, the chunk analysis and the data layer are all kept
  # and no page is listed again: nothing reads it then.
  defp build_runtime_graph(_call_graph, true, _sup), do: nil

  defp build_runtime_graph(call_graph, false, sup) do
    call_graph
    |> CallGraph.clone(supervisor: sup)
    |> CallGraph.remove_manually_ported_mfas()
  end

  # Whether the chunk analysis a compile could keep by its graph is still good: the kept chunks were
  # grouped with these held types, and their reflection functions listed for these gate_held_types and
  # these types of the app's own.
  defp chunk_analysis_kept?(false, _kept_chunks, _types), do: false

  defp chunk_analysis_kept?(true, kept_chunks, types) do
    Map.take(kept_chunks, [:gate_held_types, :held_types, :own_types]) == types
  end

  # The expanded ebin dirs of the given apps, without the apps that have no lib dir.
  defp ebin_dirs(apps) do
    for app <- apps,
        lib_dir = :code.lib_dir(app),
        is_list(lib_dir),
        into: MapSet.new(),
        do: Path.expand("ebin", lib_dir)
  end

  # The chunk reach and the runtime graph of a compile that found it must group the chunks again
  # after all. The runtime graph is copied again when the walk grew the graph, since the chunks are
  # listed on it, and a copy taken before the walk lacks what it built.
  defp ensure_chunk_reach(nil, runtime_graph, false, context) do
    chunk_reach =
      build_chunk_reach(
        context.call_graph,
        context.ir_plt,
        context.page_modules,
        context.component_modules,
        false
      )

    {chunk_reach, late_runtime_graph(runtime_graph, chunk_reach.built_modules, context)}
  end

  defp ensure_chunk_reach(chunk_reach, runtime_graph, _chunk_analysis_kept?, _context) do
    {chunk_reach, runtime_graph}
  end

  defp late_runtime_graph(runtime_graph, [], _context) when runtime_graph != nil do
    runtime_graph
  end

  defp late_runtime_graph(_runtime_graph, _built_modules, context) do
    build_runtime_graph(context.call_graph, false, context.supervisor)
  end

  # Whether the graph is still the one the last finished compile ended with, after the chunks' walk.
  defp graph_still_unchanged?(false, _chunk_reach), do: false

  defp graph_still_unchanged?(true, chunk_reach), do: chunk_built_modules(chunk_reach) == []

  # The struct types with an implementation of a client protocol: a fact of the graph, so a compile
  # that kept the chunk analysis finds it in the kept chunks.
  defp impl_types(kept_chunks, nil), do: kept_chunks.impl_types

  defp impl_types(_kept_chunks, chunk_reach) do
    Compiler.list_impl_types(chunk_reach.entries_by_type)
  end

  # The manually ported functions the app's client code can call (see
  # Hologram.Compiler.CallGraph.list_reached_ported_mfas/2): a fact of the graph too, kept the same way.
  # It's read from the graph that is kept between compiles, since the runtime's has no ported functions.
  defp ported_mfas(kept_chunks, nil, _call_graph), do: kept_chunks.ported_mfas

  defp ported_mfas(_kept_chunks, chunk_reach, call_graph) do
    CallGraph.list_reached_ported_mfas(call_graph, chunk_reach)
  end

  # The chunk bundles among the given built ones, by the signature each was built for: a chunk's
  # entry is named by its signature's digest. The files with the code that pages share are left out
  # (see built_shared_bundles_info/2).
  defp built_chunk_bundles_info(built_bundles_info, context) do
    signatures_by_digest =
      Map.new(context.chunk_entry_files_info, fn {signature, signature_digest, _entry_file_path} ->
        {signature_digest, signature}
      end)

    for %{bundle_name: "chunk", entry_name: entry_name} = bundle_info <- built_bundles_info,
        is_map_key(signatures_by_digest, entry_name),
        into: %{} do
      {signatures_by_digest[entry_name], bundle_info}
    end
  end

  # The bundles of the files with the code that pages share among the given built ones, by the files'
  # keys.
  defp built_shared_bundles_info(built_bundles_info, shared_files_by_key) do
    keys_by_entry_name =
      Map.new(shared_files_by_key, fn {key, _shared_file} -> {shared_entry_name(key), key} end)

    for %{bundle_name: "chunk", entry_name: entry_name} = bundle_info <- built_bundles_info,
        is_map_key(keys_by_entry_name, entry_name),
        into: %{} do
      {keys_by_entry_name[entry_name], bundle_info}
    end
  end

  # What the :bundles_built option is told of what every page shares: the runtime first, then the
  # data model bundle when the batch changed it, then the chunks when it built any or
  # the app no longer has one, the files with the code that pages share included.
  defp built_shared_entries(shared, data_model_changed?, shared_page_code_changed?) do
    bundle_names =
      MapSet.new(shared.entry_files_info, fn {_entry_name, _entry_file_path, bundle_name} ->
        bundle_name
      end)

    for {entry, built?} <- [
          runtime: MapSet.member?(bundle_names, "runtime"),
          data_model: data_model_changed?,
          chunks:
            shared.chunks_dropped? or shared_page_code_changed? or
              MapSet.member?(bundle_names, "chunk")
        ],
        built? do
      entry
    end
  end

  # Builds the given pages, and the runtime and the chunks when their entry files are given, and
  # records them: their states in the cache, the chunk registry PLT and the page digest PLT that
  # name them, and the pages no longer pending. The first batch writes or keeps the data model
  # bundle once esbuild is done (see write_data_model_bundle/2). The runtime and data model bundles
  # the batch replaces go once its dumps are written, since the asset path registry names them until
  # the :bundles_built option is told what was built (see finish_batch/5).
  defp bundle_batch([], %{entry_files_info: []} = shared, bundles, context) do
    data_model_written? = write_data_model_bundle(shared, context)
    finish_batch([], shared, data_model_written?, bundles, context)

    bundles
  end

  defp bundle_batch(page_modules, shared, bundles, context) do
    batch_reach_by_page = list_batch_reach(page_modules, context)

    mfas_by_page =
      Map.new(batch_reach_by_page, fn {page_module, reach} -> {page_module, reach.mfas} end)

    shared_files_by_key = share_page_code(mfas_by_page, context)
    shared_files = Map.values(shared_files_by_key)

    shared_page_entry_files_info =
      shared_files_by_key
      |> Compiler.create_shared_page_entry_files(
        context.ir_plt,
        context.mfa_sets,
        shared_page_code_opts(context)
      )
      |> Enum.map(fn {key, entry_file_path} ->
        {shared_entry_name(key), entry_file_path, "chunk"}
      end)

    # The whole reach goes along, since a page's dispatchers name implementations that a shared file
    # can hold.
    page_entry_files_info =
      batch_reach_by_page
      |> Enum.map(fn {page_module, reach} ->
        {page_module, SharedPageCode.page_mfas(page_module, reach.mfas, shared_files)}
      end)
      |> Compiler.create_page_entry_files(
        context.ir_plt,
        context.mfa_sets,
        context.runtime_js_binding_modules,
        Keyword.merge(context.entry_file_opts,
          list_atoms?: context.list_atoms?,
          reach_mfas_by_page: mfas_by_page,
          waiting_graph: context.waiting_graph
        )
      )
      |> Enum.map(fn {page_module, entry_file_path} -> {page_module, entry_file_path, "page"} end)

    built_bundles_info =
      Compiler.bundle(
        shared.entry_files_info ++ shared_page_entry_files_info ++ page_entry_files_info,
        context.opts
      )

    data_model_written? = write_data_model_bundle(shared, context)

    built_chunk_bundles_info = built_chunk_bundles_info(built_bundles_info, context)

    shared_bundles_info = built_shared_bundles_info(built_bundles_info, shared_files_by_key)

    batch = %{
      chunk_types_by_page: list_batch_chunk_types(batch_reach_by_page, context),
      component_modules_by_page:
        Map.new(batch_reach_by_page, fn {page_module, reach} ->
          {page_module, reach.component_modules}
        end),
      mfas_by_page: mfas_by_page,
      shared_by_page:
        Map.new(page_modules, fn page_module ->
          keys =
            for {key, %{pages: pages}} <- shared_files_by_key,
                MapSet.member?(pages, page_module),
                do: key

          {page_module, Map.take(shared_bundles_info, keys)}
        end)
    }

    new_bundles =
      bundles
      |> put_built_bundles_info(built_bundles_info)
      |> put_built_chunk_bundles_info(built_chunk_bundles_info, context)
      |> Map.update!(:page_chunk_types, &Map.merge(&1, batch.chunk_types_by_page))
      |> Map.update!(:shared_by_page, &Map.merge(&1, batch.shared_by_page))

    dump_chunk_registry_plt(new_bundles, context)
    dump_page_digest_plt(new_bundles, context)

    remove_replaced_runtime_bundles(built_bundles_info, context.opts[:static_dir])

    # Recorded only now, so that a compile failing on anything above leaves nothing kept of this
    # batch: the next one builds it again, and removes what it replaces.
    keep_built_bundles(built_bundles_info, batch, context)
    keep_built_chunk_bundles(built_chunk_bundles_info, context)
    Cache.delete_pending_pages(page_modules)

    finish_batch(page_modules, shared, data_model_written?, new_bundles, context)

    new_bundles
  end

  # The files of a bundle in the static dir: the bundle, its gzip copy and its source map.
  defp bundle_file_paths(bundle_info) do
    [
      bundle_info.static_bundle_path,
      Compiler.gzip_path(bundle_info.static_bundle_path),
      bundle_info.static_source_map_path
    ]
  end

  # Builds the IR the given chunks' entry files read.
  defp build_chunk_ir!(chunks, ir_plt, module_info_plt) do
    chunks
    |> chunk_mfas()
    |> Compiler.list_ir_modules(module_info_plt)
    |> then(&Compiler.build_missing_module_defs!(ir_plt, &1, module_info_plt))
  end

  defp chunk_built_modules(nil), do: []
  defp chunk_built_modules(chunk_reach), do: chunk_reach.built_modules

  # Whether the app no longer has a chunk that the kept state names a bundle for: one this compile
  # drops, or one an earlier compile dropped and failed before reporting (see keep_chunk_state/5). Told
  # from the state, since a compile in another OS process can have deleted the files already, while the
  # tabs of this one still hold the chunk.
  defp chunks_dropped?(kept_chunks, chunks) do
    dropped_chunk_bundles_info(kept_chunks, chunks) != %{}
  end

  # Every chunk's MFAs.
  defp chunk_mfas(chunk_mfas_by_signature) do
    chunk_mfas_by_signature
    |> Map.values()
    |> Enum.concat()
  end

  # Under the lock file, since a dev server's live reload can be compiling into the build dir, and it
  # doesn't take Mix's build lock. The caller holds the VM lock (see with_vm_lock/1). The compile
  # inputs dump goes first, so that a clean that stops halfway leaves no record for the next compile
  # to skip on. The markers of a stopped compile go last, so that such a clean doesn't leave the dumps
  # they say not to trust without them (see compile/1). The lock file is left for with_file_lock/2 to
  # remove: without it a compile in another VM could take the lock, and the release here would then
  # remove that one's file.
  defp clean_build_dir(build_dir) do
    lock_file_name = Reflection.compiler_lock_file_name()

    build_dir
    |> Path.join(lock_file_name)
    |> with_file_lock(fn ->
      build_dir
      |> Path.join(Reflection.compile_inputs_dump_file_name())
      |> File.rm_rf!()

      marker_file_names = [
        Reflection.before_picture_pending_file_name(),
        Reflection.data_layer_pending_file_name()
      ]

      other_file_names = File.ls!(build_dir) -- [lock_file_name | marker_file_names]

      Enum.each(other_file_names ++ marker_file_names, fn file_name ->
        build_dir
        |> Path.join(file_name)
        |> File.rm_rf!()
      end)
    end)
  end

  defp compile_with_lock(opts) do
    lock_path = Path.join(opts[:build_dir], Reflection.compiler_lock_file_name())

    # The whole compile reads through a hold (see Hologram.Entity.Model.hold/0), not only its data
    # model step: it is what validates the code the hold is about, and a hold put during its later
    # steps doesn't stop those steps, which still read the model.
    with_lock(lock_path, fn ->
      # Again, since run/1 wrote it before the lock, and a mix clean that held the lock may have
      # removed it.
      if not language_server_build?(opts) do
        write_build_env_file(opts[:build_dir])
      end

      Model.compiling(fn -> compile(opts) end)
    end)
  end

  # The entry files of the given chunks (see Hologram.Compiler.create_chunk_entry_files/4), the IR
  # they read built first. None for no chunk.
  defp create_chunk_entry_files(chunks, _ir_plt, _mfa_sets, _opts)
       when chunks == %{},
       do: []

  defp create_chunk_entry_files(chunks, ir_plt, mfa_sets, opts) do
    build_chunk_ir!(chunks, ir_plt, opts[:module_info_plt])
    Compiler.create_chunk_entry_files(chunks, ir_plt, mfa_sets, opts)
  end

  # Drops the IR of the modules that only the old states of the pages this compile rebuilt name, which
  # the prune before the batches had to keep. An ordinary save moves no module out of a page's reach,
  # and stops at the comparison. A page the batches did not get to still has its old state, or its own
  # listing when it has none, so what it reaches stays.
  defp drop_unreached_modules(old_page_states, reach) do
    new_modules_by_page =
      Map.new(old_page_states, fn {page_module, _old_page_state} ->
        {page_module, PLT.get!(reach.pages_plt, page_module).modules}
      end)

    modules_left? =
      Enum.any?(old_page_states, fn {page_module, old_page_state} ->
        not MapSet.subset?(old_page_state.modules, new_modules_by_page[page_module])
      end)

    if modules_left? do
      modules_by_page =
        Enum.map(reach.modules_by_page, fn {page_module, modules} ->
          {page_module, Map.get(new_modules_by_page, page_module, modules)}
        end)

      kept_modules =
        list_kept_modules(
          reach.runtime_mfas ++ chunk_mfas(reach.chunk_mfas_by_signature),
          modules_by_page,
          reach.read_modules,
          reach.module_info_plt
        )

      Compiler.prune_ir_plt(reach.ir_plt, kept_modules)
    end

    :ok
  end

  # The call graph and the module infos are the before picture of the next VM's first compile (see
  # load_before_state/3). While both dumps on disk are the ones this VM wrote or loaded (the module
  # info dump's stamp is the given one), the graph dump describes this graph when the graph is
  # unchanged, and the module info dump these infos when the scan changed no entry; each is written
  # only when it would say something else. Only the stamps of the Erlang modules' BEAM files can be
  # newer than the graph dump's (see Hologram.Compiler.check_erlang_modules/1), and another VM then
  # reads those files once more. The graph changes only with the infos or with an Erlang
  # module, which the infos hold none of. A changed Erlang module counts as a change of the infos, so
  # a graph dump is never written without the module info dump, whose stamp tells another VM that the
  # dumps aren't its own any more. Another VM's dump written meanwhile (the stamp moved), or a
  # deleted graph dump, is written over. The first compile in a VM loaded both under
  # the compiler lock, so they are its own too; a build dir with no module info dump has none to
  # own, and one with a module info dump but no graph dump loaded neither, so both are written then.
  # So are both while a stopped compile's marker was there when this compile started.
  defp dump_before_picture(dump_stamp, call_graph, module_info_plt, opts) do
    own_dumps? =
      not opts[:dumps_pending?] and own_dumps?(dump_stamp, opts[:module_info_plt_dump_path])

    if not (opts[:graph_unchanged?] and own_dumps? and File.exists?(opts[:call_graph_dump_path])) do
      CallGraph.dump(call_graph, opts[:call_graph_dump_path])
    end

    if opts[:infos_changed?] or opts[:changed_erlang_modules] != [] or not own_dumps? do
      Compiler.dump_module_info_plt(module_info_plt, opts[:module_info_plt_dump_path])
    end
  end

  # The compile state is written when it moved since this VM last wrote or loaded it, and whenever
  # the dumps on disk are not the given stamp's: another VM's compile state may be there (see
  # own_dumps?/2), or a stopped compile's marker was there when this compile started.
  defp dump_compile_state(
         dump_stamp,
         compile_state_dump_path,
         module_info_plt_dump_path,
         dumps_pending?
       ) do
    Cache.dump_compile_state(
      compile_state_dump_path,
      dumps_pending? or not own_dumps?(dump_stamp, module_info_plt_dump_path)
    )
  end

  # The marker a derivation that writes the data layer dumps leaves until the compile's before
  # picture is written (see compile/1).
  defp data_layer_pending_path(opts) do
    Path.join(opts[:build_dir], Reflection.data_layer_pending_file_name())
  end

  # The chunk registry PLT is dumped with the page digest PLT (see dump_page_digest_plt/2): the
  # chunks each struct type and each exception callback needs, and the chunks each page a compile has
  # built preloads, the ones the types its client code names need, the ones the types the runtime's
  # eager code names need, the ones of the types only its error code names that have an
  # implementation, the one with the implementations of the types synced rows can hold, the regex
  # engine's and the regex compiler's when the page or every page needs them, with the one that holds
  # the Unicode data they read, the one with the runtime's atoms when the page looks up atoms, and the
  # code table's, the code loader's and the file system's when the page or every page needs them, and
  # the files with the code the page shares with other pages. It also holds the digest of all the
  # bundles the given ones name and the data model bundle, so in the middle of a compile the digest
  # covers the old bundles of the pages still to build, which are served until then. And it names the
  # manually ported functions that the served runtime defines, with the digest that runtime has of them,
  # or none when they aren't known (see initial_ported_function_names/1).
  defp dump_chunk_registry_plt(bundles, context) do
    shared_types =
      Enum.concat([
        context.runtime_analysis.types,
        context.error_impl_types,
        context.held_types,
        context.shared_regex_scripts,
        context.runtime_file_scripts,
        Compiler.list_code_scripts(context.runtime_analysis.mfas)
      ])

    {chunk_registry_plt, chunk_registry_plt_dump_path} =
      Compiler.build_chunk_registry_plt(
        bundles.chunks,
        bundles.page_chunk_types,
        shared_types,
        Keyword.merge(context.opts,
          atom_lookup_types: context.atom_lookup_types,
          code_script_types: context.code_script_types,
          file_system_types: context.file_system_types,
          pattern_making_types: context.pattern_making_types,
          shared_digests_by_page:
            Map.new(bundles.shared_by_page, fn {page_module, bundle_infos} ->
              {page_module, shared_digests(bundle_infos)}
            end),
          supervisor: context.supervisor
        )
      )

    build_digest =
      bundles
      |> list_served_bundles_info()
      |> Enum.concat(List.wrap(context.data_model_bundle))
      |> Compiler.build_digest()

    ported_functions_digest = Compiler.ported_functions_digest(context.ported_function_names)

    chunk_registry_plt
    |> PLT.put(:build_digest, build_digest)
    |> PLT.put(:ported_functions, context.ported_function_names)
    |> PLT.put(:ported_functions_digest, ported_functions_digest)

    PLT.dump(chunk_registry_plt, chunk_registry_plt_dump_path)
    PLT.stop(chunk_registry_plt)
  end

  # Whether the files the app's boot reads are in the build dir. The call graph dump and the compile
  # state dump are not among them: only a compile reads those.
  defp boot_dumps_exist?(opts) do
    file_names = [
      Reflection.chunk_registry_plt_dump_file_name(),
      Reflection.max_write_batch_size_file_name(),
      Reflection.module_info_plt_dump_file_name(),
      Reflection.page_digest_plt_dump_file_name()
    ]

    build_files_exist?(file_names, opts) and data_layer_dumps_exist?(opts)
  end

  defp build_files_exist?(file_names, opts) do
    Enum.all?(file_names, fn file_name ->
      opts[:build_dir]
      |> Path.join(file_name)
      |> File.exists?()
    end)
  end

  # Whether the dumps the data layer derivation writes are in the build dir.
  defp data_layer_dumps_exist?(opts) do
    build_files_exist?(
      [
        Reflection.index_needs_plt_dump_file_name(),
        Reflection.page_types_plt_dump_file_name(),
        Reflection.queries_plt_dump_file_name()
      ],
      opts
    )
  end

  # The modules whose edit can move what the data layer reads of a page through the implementations it
  # can enter: the ones reaching the edit, and the protocols of the new implementations (see
  # list_new_impls/4), since a page dispatching one of those can enter the implementation, and no
  # page's read holds it yet.
  defp impl_reaching_modules(reaching_modules, new_impls, module_info_plt) do
    new_impls
    |> MapSet.new(&CallGraph.implemented_protocol(&1, module_info_plt))
    |> MapSet.union(reaching_modules)
  end

  # The protocols of the new implementations for built-in types (see list_new_impls/4). The walk
  # reaching the changed modules stops at protocol functions, so it finds no page for a new
  # implementation, and with unconsolidated protocols no beam of the protocol moves either. A page's
  # bundle holds the implementations for built-in types of the protocols it calls, so the pages that
  # call the protocol are rebuilt. The ones for struct types are in the chunks, which are compared
  # by their functions.
  defp built_in_impl_protocols(new_impls, module_info_plt) do
    built_in_types = CallGraph.built_in_protocol_types()

    new_impls
    |> Enum.filter(&(CallGraph.implementation_for(&1, module_info_plt) in built_in_types))
    |> MapSet.new(&CallGraph.implemented_protocol(&1, module_info_plt))
  end

  # The data layer is kept whole when the edit touches nothing it reads: no page's reach to list
  # again, no page gone, the data model, the migrations and the derived definitions unchanged (see
  # migrations_changed?/4), the shapes of the queries the code writes the ones it was derived with,
  # and its dumps on disk from the compile that derived it, which put the state only once they were
  # written - so no other VM's compile wrote the module info dump since this VM's last one (see
  # own_dumps?/2): one that did derived against other module infos, and its data layer dumps may be
  # the ones there. A page is gone when the kept reach holds a page the build no longer has. A
  # component or a protocol implementation is read through the pages reaching it, so an edit of one
  # lists those pages again, or through the walks of the types a page holds through rows, which an
  # edit makes stale without listing the page (see held_impls_changed?/4). After a compile that
  # stopped between writing the data layer dumps and its before picture, nothing is kept: the
  # compile after it finds the marker and starts with no kept data layer state (see compile/1).
  defp data_layer_kept?(nil, _parts, _opts), do: false

  defp data_layer_kept?(kept_data_layer, parts, opts) do
    nothing_read_moved? =
      not Enum.any?([
        parts.pages_to_list != [],
        parts.data_model_changed?,
        parts.migrations_changed?,
        parts.derived_stale?,
        parts.held_impls_changed?
      ])

    nothing_read_moved? and kept_data_layer[:query_shapes] == parts.query_shapes and
      map_size(parts.kept_page_reach) == map_size(kept_data_layer.pages) and
      parts.own_dumps? and data_layer_dumps_exist?(opts)
  end

  # What the data layer derives from the build, validated and dumped for the running app: the synced
  # types each page fills first, what the renderer and the sync layer read, and the statement the
  # data model bundle sets the client's data layer constants with, which is returned. What it was
  # derived from is kept with the statement (see Hologram.Compiler.Cache.put_data_layer/1). A
  # derivation that raises writes no dump and keeps nothing. One that writes the dumps leaves a
  # marker until the compile's before picture is on disk (see compile/1), so that the compile after
  # one that stopped in between derives in full.
  #
  # A page's reach is listed again only when the edit can have moved it (see
  # partition_kept_page_reach/4); every other page keeps what the last derivation listed. It is
  # listed on the runtime's copy of the graph: without the manually ported MFAs, which is what the
  # bundles are derived from, and with the runtime's MFAs still in it (see build_pages_graph/3), so
  # that a component reached through a runtime MFA is still one the page can reach.
  #
  # The derived definitions are put where the build reads them before anything is derived, since the
  # types read what the derived fields they name are defined as. The table is the running app's in
  # a dev server's VM, so a derivation that raises puts the kept ones back, which the dumps it
  # leaves in place were derived with.
  defp derive_data_layer!(context) do
    derived = settle_derived!(context)
    Derived.put_definitions(derived.definitions)

    try do
      derive_data_layer_with!(context, derived)
    catch
      kind, reason ->
        restore_derived_definitions(context.kept_data_layer)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp derive_data_layer_with!(context, derived) do
    %{
      call_graph: call_graph,
      call_graph_for_runtime: call_graph_for_runtime,
      entity_types: entity_types,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      opts: opts,
      pages_to_list: pages_to_list
    } = context

    listed_reach =
      Compiler.list_reach_by_page(pages_to_list, call_graph_for_runtime, impls?: true)

    # Only the pages listed again: every other page keeps the reach the last derivation listed, and
    # passed this check then.
    Compiler.validate_server_only_mfas!(listed_reach)

    # The reach doesn't name the permission functions, which are manually ported, so the UNSPLIT
    # graph says which of the listed functions call one.
    permission_checking_pages = Compiler.pages_checking_permissions(listed_reach, call_graph)

    base_reach_by_page =
      listed_reach
      |> Compiler.build_kept_page_reach(permission_checking_pages, module_info_plt, ir_plt)
      |> then(&Map.merge(context.kept_page_reach, &1))

    # Everything below counts the implementations of the types a page holds through rows. What's
    # kept is the reach from before that, so that one removed takes what it named with it.
    {reach_by_page, held_impl_walks} =
      Compiler.fold_held_impls(
        base_reach_by_page,
        context.kept_held_impl_walks,
        call_graph_for_runtime,
        call_graph,
        ir_plt
      )

    # Checked on every derivation, the kept pages' queries too: a model change can make one that
    # was valid refused.
    Compiler.validate_query_chains!(reach_by_page, module_info_plt)

    # The migrations listed as the running build lists them, so the bundle's client digest names
    # the point the server places the build at.
    sync_constants =
      Compiler.build_sync_constants(reach_by_page, module_info_plt, History.release_versions())

    # Derived from every page's reach rather than from the bundles, so the dumps are whole before
    # the first batch, whatever batch the batches stop at.
    {page_types_plt, page_types_plt_dump_path} =
      Compiler.build_page_types_plt(
        sync_constants.page_types,
        Keyword.put(opts, :supervisor, context.supervisor)
      )

    # The access needs of what the server runs, dumped so that a boot builds the indexes they need
    # without deriving anything. Selected here once, so that two indexes deriving one name fail the
    # build rather than the boot.
    mapping = Mapper.derive!(entity_types, Model.roles())

    query_shapes =
      context.query_shapes
      |> Map.values()
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.sort()

    index_needs = Compiler.build_index_needs(sync_constants.synced_types, query_shapes, mapping)

    IndexPlan.select(IndexPlan.framework_needs(mapping) ++ index_needs, mapping)

    {index_needs_plt, index_needs_plt_dump_path} =
      Compiler.build_index_needs_plt(
        index_needs,
        Keyword.put(opts, :supervisor, context.supervisor)
      )

    # What the renderer and the sync layer read at boot: the derived fields' definitions, the entity
    # types sync sends rows of and those of them it sends only the rows queries read, and whether a
    # page checks permissions on the client - which makes the rows carry the server's verdicts and
    # syncs the rows the rules read.
    {queries_plt, queries_plt_dump_path} =
      Compiler.build_queries_plt(
        %{
          derived: derived.definitions,
          lazy_types: sync_constants.lazy_types,
          permission_checking?: Compiler.permission_checking?(reach_by_page),
          synced_types: sync_constants.synced_types
        },
        Keyword.put(opts, :supervisor, context.supervisor)
      )

    # The data model bundle sets the client's data layer constants, so it is built from what they
    # render to: the model they render reads what the entity types declare now, so the two are
    # built together (see Hologram.Compiler.build_sync_constants_js/1).
    sync_constants_js = Compiler.build_sync_constants_js(sync_constants)

    # Not narrowed to the types a session may read, unlike what the data layer folds: a deploy that
    # adds a read rule can hand an open tab rows of such a type, and code that never runs is harmless.
    row_types = Compiler.list_row_types(sync_constants.synced_types)

    # The dumps once everything above passed, so that a derivation that raises leaves the dumps of
    # the last one that did not, which the kept data layer state describes. The marker goes first:
    # from here until the compile's before picture is written, the dumps on disk may be ones the
    # compile state and the before picture on disk don't describe (see compile/1).
    opts
    |> data_layer_pending_path()
    |> File.write!("")

    dump_index_needs_plt(index_needs_plt, index_needs_plt_dump_path)
    dump_page_types_plt(page_types_plt, page_types_plt_dump_path)
    dump_queries_plt(queries_plt, queries_plt_dump_path)

    Cache.put_data_layer(%{
      derived: derived,
      held_impl_walks: held_impl_walks,
      impl_seeds: context.impl_seeds,
      pages: base_reach_by_page,
      query_shapes: context.query_shapes,
      row_types: row_types,
      sync_constants_js: sync_constants_js
    })

    %{derived: derived, js: sync_constants_js, row_types: row_types}
  end

  # The index needs PLT is dumped once, after the data layer is validated and before the batches,
  # like the page types PLT.
  defp dump_index_needs_plt(index_needs_plt, index_needs_plt_dump_path) do
    PLT.dump(index_needs_plt, index_needs_plt_dump_path)
  end

  # The page types PLT is dumped once, after the data layer is validated and before the batches:
  # the types are derived from every page's reach rather than from the bundles.
  defp dump_page_types_plt(page_types_plt, page_types_plt_dump_path) do
    PLT.dump(page_types_plt, page_types_plt_dump_path)
  end

  # The queries PLT is dumped once, after the data layer is validated and before the batches, like
  # the page types PLT.
  defp dump_queries_plt(queries_plt, queries_plt_dump_path) do
    PLT.dump(queries_plt, queries_plt_dump_path)
  end

  # The page digest PLT is dumped after every batch, so that the build dir names the bundles on disk
  # whenever the batches stop.
  defp dump_page_digest_plt(bundles, context) do
    {page_digest_plt, page_digest_plt_dump_path} =
      bundles.pages
      |> Map.values()
      |> Compiler.build_page_digest_plt(
        Keyword.put(context.opts, :supervisor, context.supervisor)
      )

    PLT.dump(page_digest_plt, page_digest_plt_dump_path)
    PLT.stop(page_digest_plt)
  end

  # The pages graph of a compile that kept the runtime's MFAs, made once a page is left to rebuild.
  defp ensure_pages_graph(nil, _call_graph, [], _context), do: nil

  defp ensure_pages_graph(nil, call_graph, _pages_to_rebuild, context) do
    call_graph
    |> build_runtime_graph(false, context.supervisor)
    |> build_pages_graph(context.shared_mfas, context.off_rules)
  end

  defp ensure_pages_graph(call_graph_for_pages, _call_graph, _pages_to_rebuild, _context) do
    call_graph_for_pages
  end

  # The kept bundles of the chunks the app no longer has, by signature. None without a state.
  defp dropped_chunk_bundles_info(nil, _chunks), do: %{}

  defp dropped_chunk_bundles_info(kept_chunks, chunks) do
    kept_chunks.bundle_infos
    |> Map.drop(Map.keys(chunks))
    |> mark_file_system_use(kept_chunks)
  end

  # The file system's script (see Hologram.Compiler.put_file_system_chunk/1) when the given MFAs use
  # the client's file system, and none otherwise.
  defp file_scripts(mfas) do
    if Compiler.uses_file_system?(mfas), do: [:file_system], else: []
  end

  # Removes the data model bundles the first batch replaces, forgets the pages and the chunks that no
  # longer exist, and tells the :bundles_built option of that and of what the batch built, or nothing
  # when there's nothing to tell.
  #
  # Runs once the batch's state is kept, since no state brings the removal of the data model bundles
  # back: a retry runs it whatever is kept, and the old bundle it then finds is what tells it to report
  # the change. What is kept of a removed page (its state and its place among the pending pages) and of
  # a dropped chunk (its bundle info) is what tells that it's gone, so it goes only here, or with the
  # state of the chunks the batch built: a compile that fails while bundling leaves it for the next one
  # to report.
  defp finish_batch(page_modules, shared, data_model_written?, bundles, context) do
    data_model_removed? = remove_replaced_data_model_bundles(shared, context)

    Enum.each(shared.removed_pages, &Cache.delete_page/1)
    Cache.delete_pending_pages(shared.removed_pages)
    forget_dropped_chunks(shared, bundles, context)

    built_entries =
      built_shared_entries(
        shared,
        data_model_written? or data_model_removed?,
        shared_page_code_changed?(page_modules, shared.removed_pages, bundles, context)
      ) ++ page_modules

    entries = built_entries ++ shared.removed_pages

    if entries != [], do: context.opts[:bundles_built].(entries)
  end

  # The chunks as bundled, by signature, with their sizes (see Hologram.Compiler.fold_chunks/4). A
  # compile that kept the chunk analysis has both in the kept state. One that lists the chunks
  # again folds them with the kept sizes it can reuse (see reusable_chunk_sizes/3), so that a
  # chunk whose functions and modules are untouched is not rendered again, nor its IR built in a new
  # VM.
  defp fold_chunks(true, kept_chunks, _listed, _ir_plt, _mfa_sets, _opts) do
    %{chunks: kept_chunks.mfas_by_signature, sizes: kept_chunks.sizes}
  end

  defp fold_chunks(false, _kept_chunks, listed, ir_plt, mfa_sets, opts) do
    Compiler.fold_chunks(listed, ir_plt, mfa_sets, opts)
  end

  # Keeps the chunk state without the bundles of the chunks the app no longer has. A batch that built a
  # chunk has kept it so already (see keep_built_chunk_bundles/2), but one can drop a chunk and build
  # none.
  defp forget_dropped_chunks(%{chunks_dropped?: false}, _bundles, _context), do: :ok

  defp forget_dropped_chunks(%{chunks_dropped?: true}, bundles, context) do
    put_chunk_state(
      bundles.chunks,
      context.chunks,
      context.chunk_sizes,
      context.chunk_analysis
    )
  end

  # Whether the module's source is in Hologram's lib dir, given with a trailing slash.
  defp hologram_lib_module?(module, hologram_lib_prefix) do
    module
    |> Reflection.source_path()
    |> String.starts_with?(hologram_lib_prefix)
  end

  # The bundle of each chunk the kept state names, served until the first batch replaces the ones
  # to rebuild. With no chunk to build no batch replaces any, so only the kept ones: a signature
  # the app no longer has goes with the cleanup. One that can't be served (see
  # Hologram.Compiler.usable_bundle?/2) is left out, since the state can name a chunk whose file a
  # compile in another OS process deleted. None without a state.
  defp initial_chunk_bundles_info(nil, _kept_chunk_bundles_info, _chunks_to_build, _static_dir),
    do: %{}

  defp initial_chunk_bundles_info(
         _kept_chunks,
         kept_chunk_bundles_info,
         chunks_to_build,
         _static_dir
       )
       when chunks_to_build == %{},
       do: kept_chunk_bundles_info

  defp initial_chunk_bundles_info(
         kept_chunks,
         _kept_chunk_bundles_info,
         _chunks_to_build,
         static_dir
       ) do
    Map.filter(kept_chunks.bundle_infos, fn {_signature, bundle_info} ->
      Compiler.usable_bundle?(bundle_info, static_dir)
    end)
  end

  # The file system's script when the runtime served until the first batch replaces it uses the
  # client's file system. No runtime is kept after a compile that failed while rebuilding it (see
  # keep_runtime_state/4), and what the old one uses isn't known then, so it's taken as using it.
  defp initial_file_scripts(nil), do: [:file_system]

  defp initial_file_scripts(kept_runtime), do: file_scripts(kept_runtime.mfas)

  # The types and exception callbacks whose chunks use the client's file system, by the code of the
  # bundles served until the first batch (see initial_chunk_bundles_info/4).
  defp initial_file_system_types(nil, _chunks, _chunks_to_build), do: []

  defp initial_file_system_types(_kept_chunks, chunks, chunks_to_build)
       when chunks_to_build == %{},
       do: Compiler.list_file_system_types(chunks)

  defp initial_file_system_types(kept_chunks, _chunks, _chunks_to_build) do
    for {signature, bundle_info} <- mark_file_system_use(kept_chunks.bundle_infos, kept_chunks),
        bundle_info.file_system?,
        key <- signature,
        uniq: true,
        do: key
  end

  # The names of the ported functions that the runtime served until the first batch defines. No runtime
  # is kept after a compile that failed while rebuilding it (see keep_runtime_state/4), and what the old
  # one defines isn't known then. So none are named: a tab that lacks a named one loads every page as a
  # new document, which would get the same old runtime.
  defp initial_ported_function_names(nil), do: []

  defp initial_ported_function_names(kept_runtime) do
    Compiler.list_runtime_ported_function_names(kept_runtime.subsystems, kept_runtime.ported_mfas)
  end

  # Records what a batch built, so that the next compile can reuse the bundles of the pages an edit
  # does not reach: a state per page bundle it wrote, and the runtime's inputs with its bundle and the
  # error bundle. The chunk bundles are recorded together (see keep_built_chunk_bundles/2), and the
  # files with the code that pages share in the states of those pages.
  defp keep_built_bundles(built_bundles_info, batch, context) do
    Enum.each(built_bundles_info, fn
      %{bundle_name: "chunk"} ->
        :ok

      %{bundle_name: "page", entry_name: page_module} = bundle_info ->
        mfas = batch.mfas_by_page[page_module]
        modules = page_state_modules(mfas)
        looks_up_atoms? = Compiler.looks_up_atoms?(mfas)
        waiting_mfas = Enum.filter(mfas, &MapSet.member?(context.mfa_sets.async_mfas, &1))

        page_state = %{
          bundle_info: bundle_info,
          chunk_types: batch.chunk_types_by_page[page_module],
          component_modules: batch.component_modules_by_page[page_module],
          lists_atoms?: context.list_atoms? or looks_up_atoms?,
          looks_up_atoms?: looks_up_atoms?,
          modules: modules,
          reached_copies:
            Compiler.list_reached_copy_mfas(
              waiting_mfas,
              modules,
              context.mfa_sets,
              context.waiting_graph
            ),
          shared_bundle_infos: batch.shared_by_page[page_module],
          waiting_mfas: waiting_mfas
        }

        Cache.put_page(page_module, page_state, mfas)

      # Recorded with the runtime's, below.
      %{bundle_name: "runtime-errors"} ->
        :ok

      %{bundle_name: "runtime"} = bundle_info ->
        context.runtime_analysis
        |> Map.merge(%{
          app_versions: context.app_versions,
          body_atoms: context.runtime_body_atoms,
          bundle_info: bundle_info,
          client_config: context.client_config,
          dynamic_calls: context.gate.runtime,
          error_bundle_info: Enum.find(built_bundles_info, &(&1.bundle_name == "runtime-errors")),
          js_binding_modules: context.runtime_js_binding_modules,
          ported_mfas: context.chunk_analysis.ported_mfas,
          subsystems: context.subsystems
        })
        |> Cache.put_runtime()
    end)
  end

  # Records the chunk bundles a batch built, next to the kept ones, with what they were built from.
  defp keep_built_chunk_bundles(built_chunk_bundles_info, _context)
       when built_chunk_bundles_info == %{},
       do: :ok

  defp keep_built_chunk_bundles(built_chunk_bundles_info, context) do
    put_chunk_state(
      Map.merge(context.kept_chunk_bundles_info, built_chunk_bundles_info),
      context.chunks,
      context.chunk_sizes,
      context.chunk_analysis
    )
  end

  # The kept bundles stay while the inputs are the ones they were built with. No inputs kept means no
  # bundles kept either (the first compile in a VM). The cache's PLTs are emptied in place, so the
  # snapshot's references hold; the fields the cache forgets are forgotten in the snapshot too.
  defp keep_bundle_inputs(%{bundle_inputs: kept_bundle_inputs} = cache, bundle_inputs)
       when kept_bundle_inputs in [nil, bundle_inputs] do
    Cache.put_bundle_inputs(bundle_inputs)
    cache
  end

  defp keep_bundle_inputs(cache, bundle_inputs) do
    Cache.forget_bundles()
    Cache.put_bundle_inputs(bundle_inputs)

    %{
      cache
      | chunks: nil,
        data_layer: nil,
        encoding_inputs: nil,
        js_input_paths: MapSet.new(),
        pending_pages: MapSet.new(),
        runtime: nil,
        template_modules: nil,
        template_refs: nil
    }
  end

  # The chunks kept with their bundles, each on its own: one whose kept bundle was built from the
  # same functions, none of whose modules was edited or had its waiting functions or copies changed
  # (see async_changed_modules/3 and copy_changed_modules/2), whose files it read are unchanged (see
  # Hologram.Compiler.js_inputs_changed?/2) and whose bundle can be served from the static dir (see
  # Hologram.Compiler.usable_bundle?/2), unless the JS imports the runtime registers changed: a
  # chunk leaves those out, as a page does. The chunk with the runtime's atoms has no functions and
  # reads no files, so it's rebuilt when the names of those atoms changed. The one with the Unicode
  # data of the used regex properties is rebuilt when those changed too. Every struct type has a
  # chunk, and an exception's callbacks have their own, so an edit of a struct module that changes no
  # waiting rebuilds the chunks that carry it and no other. A bundle marked as outdated is never kept:
  # the edit that outdated it is in the kept picture already, so nothing else would tell (see
  # keep_chunk_state/5). None without a state.
  defp keep_chunk_bundles(nil, _chunks, _reaching_modules, _inputs), do: %{}

  defp keep_chunk_bundles(kept_chunks, chunks, reaching_modules, inputs) do
    if inputs[:js_bindings_changed?] do
      %{}
    else
      runtime_atoms_signature = MapSet.new([:runtime_atoms])
      used_unicode_signature = MapSet.new([:regex_used_unicode])

      for {signature, mfas} <- chunks,
          bundle_info = kept_chunks.bundle_infos[signature],
          bundle_info != nil,
          not Map.get(bundle_info, :outdated?, false),
          kept_chunks.mfas_by_signature[signature] == mfas,
          modules = page_state_modules(mfas),
          MapSet.disjoint?(modules, reaching_modules),
          not (inputs[:runtime_atoms_changed?] and signature == runtime_atoms_signature),
          not (inputs[:used_regex_properties_changed?] and signature == used_unicode_signature),
          not Compiler.js_inputs_changed?(bundle_info.js_inputs, inputs[:js_fingerprints]),
          Compiler.usable_bundle?(bundle_info, inputs[:static_dir]),
          into: %{} do
        {signature, bundle_info}
      end
    end
  end

  # The kept chunk state is replaced before the batches by one that names the kept bundles, and the old
  # ones of the chunks to rebuild marked as outdated: a compile that fails while bundling leaves the
  # next one keeping the former and rebuilding the rest. The batch that builds the rest records them
  # next to the kept ones. An outdated bundle is named so that a chunk the app drops before it's
  # rebuilt is reported too. The bundles of the chunks the app no longer has are named until the first
  # batch reports them (see finish_batch/5), so that the next compile does when this one fails before
  # that.
  defp keep_chunk_state(
         kept_chunks,
         kept_chunk_bundles_info,
         chunks,
         chunk_sizes,
         chunk_analysis
       ) do
    kept_chunks
    |> dropped_chunk_bundles_info(chunks)
    |> Map.merge(outdated_chunk_bundles_info(kept_chunks, chunks))
    |> Map.merge(kept_chunk_bundles_info)
    |> put_chunk_state(chunks, chunk_sizes, chunk_analysis)
  end

  # The runtime bundle carries the functions every page leaves out, so it is rebuilt when its MFAs,
  # the JS imports it registers or the app versions it names differ from the kept ones, and when a
  # module of those MFAs was edited or had its waiting functions or copies changed (see
  # async_changed_modules/3 and copy_changed_modules/2): its functions are in the bundle, so their
  # code is too. It is rebuilt too when a file its bundle read changed (see
  # Hologram.Compiler.js_inputs_changed?/2), and when the client config, the subsystems or the manually
  # ported functions it ships differ from this compile's. The data model is none of its inputs: it
  # goes into a bundle of its own (see write_data_model_bundle/2), so a data model edit leaves the
  # runtime bundle as it is.
  # Its bundle, gzip copy and source map are all required, since nothing else in the compile would
  # recreate a missing one.
  #
  # All of it goes for the error bundle too, which is one unit with the runtime bundle: the runtime has
  # a stub for each of its functions, so neither fits an older build of the other.
  defp keep_runtime_bundle?(nil, _reaching_modules, _inputs), do: false

  defp keep_runtime_bundle?(kept_runtime, reaching_modules, inputs) do
    bundle_infos = [kept_runtime.bundle_info, kept_runtime.error_bundle_info]

    not Compiler.runtime_changed?(
      kept_runtime,
      inputs[:runtime_analysis],
      inputs[:js_binding_modules],
      inputs[:app_versions]
    ) and
      kept_runtime.client_config == inputs[:client_config] and
      kept_runtime.subsystems == inputs[:subsystems] and
      kept_runtime.ported_mfas == inputs[:ported_mfas] and
      not Enum.any?(
        bundle_infos,
        &Compiler.js_inputs_changed?(&1.js_inputs, inputs[:js_fingerprints])
      ) and
      runtime_modules_untouched?(inputs[:runtime_analysis].mfas, reaching_modules) and
      Enum.all?(bundle_infos, &Compiler.usable_bundle?(&1, inputs[:static_dir]))
  end

  # The kept runtime state describes the bundle this compile replaces. A compile that fails during
  # the bundling leaves the next one diffing against the infos kept after it, which show no edit, so
  # the state is forgotten when the runtime is rebuilt: without it the next compile rebuilds the
  # runtime. A kept bundle keeps its state, but what the runtime's dynamic calls open is taken again
  # whenever the graph changes (the page callers of the exposed runtime functions move with the
  # pages), and so are the struct types its code names and the MFAs the pages leave out, which can
  # change while the MFAs of the two bundles stay the same. A later compile that keeps the runtime's
  # MFAs reads them all from the state.
  defp keep_runtime_state(kept_runtime, [], runtime_analysis, runtime_dynamic_calls) do
    new_runtime =
      kept_runtime
      |> Map.merge(runtime_analysis)
      |> Map.put(:dynamic_calls, runtime_dynamic_calls)

    if new_runtime != kept_runtime, do: Cache.put_runtime(new_runtime)
  end

  defp keep_runtime_state(
         _kept_runtime,
         _runtime_entry_files_info,
         _runtime_analysis,
         _runtime_dynamic_calls
       ) do
    Cache.put_runtime(nil)
  end

  # The first compile in a VM validated every templatable. A later one updates the kept entries with
  # the ones it validated, and drops the entries of modules that are no longer templatables (removed,
  # or edited into something else).
  defp keep_template_entries(nil, _templatable_modules, validated_entries) do
    validated_entries
  end

  defp keep_template_entries(kept_entries, templatable_modules, validated_entries) do
    kept_entries
    |> Map.take(templatable_modules)
    |> Map.merge(validated_entries)
  end

  # Each page's layout, as the module info PLT records it, or as the page names it when its info
  # doesn't, the way the call graph's walk looks it up (see
  # Hologram.Compiler.CallGraph.list_page_entry_mfas/2).
  defp page_layouts(page_modules, module_info_plt) do
    Map.new(page_modules, fn page_module ->
      layout_module =
        PLT.get!(module_info_plt, page_module).layout_module || page_module.__layout_module__()

      {page_module, layout_module}
    end)
  end

  # What every page's walk of the implementations starts with (see
  # Hologram.Compiler.CallGraph.page_impl_seeds/1). A walk of the graph, so a compile that left the
  # graph as it was finds the ones the kept data layer was derived with.
  defp impl_seeds(%{impl_seeds: impl_seeds}, _call_graph, true), do: impl_seeds

  defp impl_seeds(_kept_data_layer, call_graph, _graph_unchanged?) do
    CallGraph.page_impl_seeds(call_graph)
  end

  # Whether the walks of the implementations of the types pages hold through rows can have moved
  # though no page is listed again: a kept page's walk met the edit, or there is a new protocol
  # implementation (see list_new_impls/4), which a page holding its type can enter though nothing it
  # reaches was edited. One removed is among the modules of the walks that entered it.
  defp held_impls_changed?(%{held_impl_walks: walks}, kept_pages, kept_walks, new_impls) do
    new_impls != [] or Map.take(walks, kept_pages) != kept_walks
  end

  defp held_impls_changed?(_kept_data_layer, _kept_pages, _kept_walks, _new_impls), do: true

  # Hologram's build dir of every env, found the way Mix.Tasks.Clean finds the app's.
  # Reflection.build_dir/0 knows only the env of this VM. With MIX_BUILD_PATH every env builds into
  # that path, and the ones beside it can be other projects', whose Hologram build dirs have the same
  # name.
  defp list_build_dirs do
    build_path = Mix.Project.build_path()

    # Not Path.wildcard/1, which reads characters like brackets in the path as a pattern.
    build_paths =
      if System.get_env("MIX_BUILD_PATH") do
        [build_path]
      else
        build_root = Path.dirname(build_path)

        case File.ls(build_root) do
          {:ok, env_dirs} -> Enum.map(env_dirs, &Path.join(build_root, &1))
          {:error, :enoent} -> []
        end
      end

    build_paths
    |> Enum.map(&Path.join(&1, "lib/hologram/priv"))
    |> Enum.filter(&File.dir?/1)
  end

  # The changed modules that are an entity type now or were one before this compile.
  defp list_changed_entity_types(
         changed_modules,
         module_info_plt,
         old_module_info_plt,
         previous_infos
       ) do
    Enum.filter(changed_modules, fn module ->
      entity_info?(PLT.get(module_info_plt, module)) or
        entity_info?(previous_info(module, old_module_info_plt, previous_infos))
    end)
  end

  defp entity_info?({:ok, %{entity?: entity?}}), do: entity?

  defp entity_info?(_module_info), do: false

  # The protocol implementations this compile brought: the added modules that are one, and the
  # edited ones that implement another protocol than before or none did, since a walk dispatching
  # their protocol can't have entered them. `defimpl A.B, for: C` and `defimpl A, for: B.C` are one
  # module.
  defp list_new_impls(module_digests_diff, module_info_plt, old_module_info_plt, previous_infos) do
    edited_to_new_protocol =
      Enum.filter(module_digests_diff.edited_modules, fn module ->
        previous_info = previous_info(module, old_module_info_plt, previous_infos)

        info_protocol(previous_info) != info_protocol(PLT.get(module_info_plt, module))
      end)

    Enum.filter(
      module_digests_diff.added_modules ++ edited_to_new_protocol,
      &impl_info?(PLT.get(module_info_plt, &1))
    )
  end

  defp impl_info?({:ok, %{protocol_implementation?: true}}), do: true

  defp impl_info?(_module_info), do: false

  defp info_protocol({:ok, %{implemented_protocol: protocol}}), do: protocol

  defp info_protocol(_module_info), do: nil

  # The edited modules that had a server-only function (see Hologram.Compiler.ServerOnlyFunctions) before
  # this compile and lack it now, like one that stopped being an Ecto repo.
  defp list_unlisted_modules(
         edited_modules,
         module_info_plt,
         old_module_info_plt,
         previous_infos
       ) do
    Enum.filter(edited_modules, fn module ->
      functions = info_server_only_functions(PLT.get(module_info_plt, module))

      previous_functions =
        module
        |> previous_info(old_module_info_plt, previous_infos)
        |> info_server_only_functions()

      previous_functions -- functions != []
    end)
  end

  defp info_server_only_functions({:ok, %{server_only_functions: functions}}), do: functions

  defp info_server_only_functions(_module_info), do: []

  # What a changed module was before this compile: the entry a warm compile replaced, or the one in
  # the dump a cold compile diffed against.
  defp previous_info(module, old_module_info_plt, previous_infos) do
    with :error <- Map.fetch(previous_infos, module) do
      PLT.get(old_module_info_plt, module)
    end
  end

  # A compile that left the graph as it was has nothing to drop.
  defp prune_call_graph(_call_graph, _chunk_reach, true), do: []

  defp prune_call_graph(call_graph, chunk_reach, false),
    do: CallGraph.prune(call_graph, chunk_reach)

  # The kept walks of the implementations of the types each kept page holds through rows (see
  # Hologram.Compiler.fold_held_impls/5), without the walks of a page one of whose walks reached or
  # named a module reaching the edit.
  defp keep_held_impl_walks(%{held_impl_walks: walks}, kept_page_reach, reaching_modules) do
    walks
    |> Map.take(Map.keys(kept_page_reach))
    |> Map.reject(fn {_page_module, walks_by_types} ->
      Enum.any?(walks_by_types, fn {_types, walk} ->
        not MapSet.disjoint?(walk.modules, reaching_modules)
      end)
    end)
  end

  defp keep_held_impl_walks(_kept_data_layer, _kept_page_reach, _reaching_modules), do: %{}

  # The page's kept reach when it still holds: the page has one, and neither the modules it names
  # nor the ones the implementations it can dispatch to reach meet the modules reaching the edit.
  defp keepable_page_reach(kept_data_layer, page_module, reaching_modules) do
    with {:ok, reach} <- Map.fetch(kept_data_layer.pages, page_module),
         true <- MapSet.disjoint?(reach.modules, reaching_modules),
         true <- MapSet.disjoint?(reach.impl_modules, reaching_modules) do
      {:ok, reach}
    else
      _fallback -> :error
    end
  end

  defp restore_derived_definitions(%{derived: derived}),
    do: Derived.put_definitions(derived.definitions)

  defp restore_derived_definitions(_kept_data_layer), do: :ok

  defp runtime_modules_untouched?(runtime_mfas, reaching_modules) do
    runtime_mfas
    |> page_state_modules()
    |> MapSet.disjoint?(reaching_modules)
  end

  # The modules whose functions stay in the pages' own bundles: the protocols, whose dispatchers name
  # only the implementations the page reaches, and the modules with JS imports, whose bindings each
  # bundle that uses them registers itself.
  defp list_unshared_modules(mfas_by_page, context) do
    mfas =
      mfas_by_page
      |> Map.values()
      |> Enum.concat()
      |> Enum.uniq()

    protocols =
      mfas
      |> MapSet.new(fn {module, _function, _arity} -> module end)
      |> MapSet.filter(
        &(Reflection.alias?(&1) and Reflection.protocol?(&1, context.module_info_plt))
      )

    mfas
    |> Compiler.list_js_import_modules(context.ir_plt, context.module_info_plt)
    |> Enum.into(protocols)
  end

  # The files with the code that the given pages share, given the functions each page reaches, by
  # key: the functions, the pages and whether the file lists the atoms they name, which it does when
  # one of the pages looks up atoms. The key says what the file is built from: the same functions
  # rendered the same way. None when the pages don't share code.
  defp share_page_code(mfas_by_page, context) do
    if Hologram.share_page_code?() do
      groups =
        SharedPageCode.group(mfas_by_page, list_unshared_modules(mfas_by_page, context))

      sizes =
        groups
        |> Map.values()
        |> Compiler.measure_mfas(
          context.ir_plt,
          context.mfa_sets,
          shared_page_code_opts(context)
        )

      atom_lookup_pages =
        for {page_module, mfas} <- mfas_by_page,
            Compiler.looks_up_atoms?(mfas),
            into: MapSet.new(),
            do: page_module

      groups
      |> SharedPageCode.share(sizes, @min_shared_size)
      |> Map.new(fn shared_file ->
        list_atoms? =
          context.list_atoms? or not MapSet.disjoint?(shared_file.pages, atom_lookup_pages)

        key =
          {shared_file.mfas, list_atoms?}
          |> :erlang.term_to_binary(minor_version: 2)
          |> CryptographicUtils.short_digest(16)

        {key, Map.put(shared_file, :list_atoms?, list_atoms?)}
      end)
    else
      %{}
    end
  end

  defp shared_digests(shared_bundle_infos) do
    shared_bundle_infos
    |> Map.values()
    |> Enum.map(& &1.digest)
  end

  defp shared_entry_name(key), do: "shared-" <> key

  # Whether the files with the code that pages share differ from the ones the given built and removed
  # pages had: any that was built, and any that no page loads any more.
  defp shared_page_code_changed?(page_modules, removed_pages, bundles, context) do
    served_digests =
      bundles
      |> list_shared_bundles_info()
      |> MapSet.new(& &1.digest)

    built? = Enum.any?(page_modules, &(bundles.shared_by_page[&1] != %{}))

    built? or
      Enum.any?(page_modules ++ removed_pages, fn page_module ->
        context.old_shared_digests_by_page
        |> Map.get(page_module, [])
        |> Enum.any?(&(not MapSet.member?(served_digests, &1)))
      end)
  end

  # The options the files with the code that pages share are measured and rendered with.
  defp shared_page_code_opts(context) do
    Keyword.put(
      context.entry_file_opts,
      :runtime_js_binding_modules,
      context.runtime_js_binding_modules
    )
  end

  # :stop when no page is left to build too, so that a runtime still to build is built alone.
  defp next_batch(remaining_pages, context) do
    if MapSet.size(remaining_pages) == 0 do
      :stop
    else
      remaining_pages
      |> context.opts[:next_batch].(context.links)
      |> validate_batch!(remaining_pages)
    end
  end

  # The first run in a VM to get past the gates (see put_first_compile/1) has nothing to do when the
  # world is as the record of the last compile that built every page says (see
  # Hologram.Compiler.CompileInputs), and it can tell before it loads anything. A later run in the
  # same VM does not consult the record, whether it follows a compile or a run that found nothing
  # changed: the record can be another OS process's since, whose modules this VM still runs the old
  # code of until a compile unloads them (see unload_replaced_modules/3). The files the boot reads
  # have to stand too: the record names the static files, not these, and a missing one is written
  # again only by a compile. A record is written only by a compile that built everything, so each of
  # them was there with it, the write batch limit file included.
  defp nothing_changed?(opts) do
    if opts[:first_compile?] do
      record =
        opts[:build_dir]
        |> Path.join(Reflection.compile_inputs_dump_file_name())
        |> CompileInputs.load()

      record != nil and CompileInputs.unchanged?(record, opts) and boot_dumps_exist?(opts)
    else
      false
    end
  end

  # A page's old bundle stays until the cleanup at the end, and the runtime's until its batch is
  # done (see remove_replaced_runtime_bundles/2). The chunk bundles are put together (see
  # put_built_chunk_bundles_info/3), and the files with the code that pages share by page (see
  # bundle_batch/4).
  defp put_built_bundles_info(bundles, built_bundles_info) do
    Enum.reduce(built_bundles_info, bundles, fn
      %{bundle_name: "chunk"}, acc ->
        acc

      %{bundle_name: "page", entry_name: page_module} = bundle_info, acc ->
        %{acc | pages: Map.put(acc.pages, page_module, bundle_info)}

      %{bundle_name: "runtime"} = bundle_info, acc ->
        %{acc | runtime: bundle_info}

      %{bundle_name: "runtime-errors"} = bundle_info, acc ->
        %{acc | error: bundle_info}
    end)
  end

  # The chunks built join the kept ones, and the rest of the old set goes: a signature the app no
  # longer has, and the bundles the built ones replace. An old chunk's bundle stays on disk until
  # the cleanup at the end.
  defp put_built_chunk_bundles_info(bundles, built_chunk_bundles_info, _context)
       when built_chunk_bundles_info == %{},
       do: bundles

  defp put_built_chunk_bundles_info(bundles, built_chunk_bundles_info, context) do
    %{bundles | chunks: Map.merge(context.kept_chunk_bundles_info, built_chunk_bundles_info)}
  end

  # Records the given chunk bundles with the chunks they were built from, the sizes those were
  # folded by, and the types they were grouped with.
  defp put_chunk_state(bundle_infos, chunks, chunk_sizes, chunk_analysis) do
    modules =
      chunks
      |> chunk_mfas()
      |> page_state_modules()

    Cache.put_chunks(%{
      bundle_infos: bundle_infos,
      gate_held_types: chunk_analysis.gate_held_types,
      held_types: chunk_analysis.held_types,
      impl_types: chunk_analysis.impl_types,
      mfas_by_signature: chunks,
      modules: modules,
      off_rules: chunk_analysis.off_rules,
      own_types: chunk_analysis.own_types,
      ported_mfas: chunk_analysis.ported_mfas,
      sizes: chunk_sizes,
      used_regex_properties: chunk_analysis.used_regex_properties
    })
  end

  # The pages of a batch, given the ones asked for: every page left when pages share code, the ones
  # asked for first.
  defp put_sharing_pages(asked_pages, remaining_pages) do
    if Hologram.share_page_code?() do
      Enum.uniq(asked_pages ++ Enum.sort(remaining_pages))
    else
      asked_pages
    end
  end

  # Replaces what the running app knows of the data model. The caches derived from the model cache
  # are dropped with it, and so are the migration history and the lenses kept for it, since a
  # compile can add or finalize a migration while the model stays.
  defp put_model_facts(entity_types, role_modules, user_entity) do
    RoleGrant.reset_resolution_cache()
    Model.put_facts(entity_types, role_modules, user_entity)
    Lens.reset_cache()
    Policy.reset_model_facts_cache()
    Edges.reset_index_cache()
    Rules.reset_cache()
    Inverses.reset_cache()
  end

  # The given diff with the modules that depend on a changed entity type's struct among the edited
  # ones.
  defp put_struct_dependents(module_digests_diff, struct_dependents) do
    edited_modules =
      module_digests_diff.edited_modules ++
        struct_dependents.callers ++ struct_dependents.inspect_impls

    %{module_digests_diff | edited_modules: edited_modules}
  end

  # The components of the build. Overridable so this project's own test suite can choose them.
  # Defaulted here rather than in build_default_opts/0 so a run that skips compilation does not pay
  # the sweep.
  defp list_component_modules(module_info_plt, opts) do
    opts[:component_modules] || Compiler.list_components(module_info_plt)
  end

  # The beams a save can rewrite, without the ignored modules' (see the :ignored_modules option).
  defp list_editable_beams(ignored_modules) do
    Enum.reject(Reflection.list_editable_beams(), fn {module, _beam_path} ->
      MapSet.member?(ignored_modules, module)
    end)
  end

  # The exceptions and the struct types with a protocol implementation that the app itself defines (see
  # Hologram.Reflection.list_own_apps/0). Told by the dir of the module's beam, among the beams listed
  # for this compile: the app's loaded spec doesn't name a module added since the VM started. The apps
  # are overridable so this project's own test suite can choose them.
  defp list_own_types(editable_beams, editable_modules, module_info_plt, opts) do
    ebin_dirs = ebin_dirs(opts[:own_apps] || Reflection.list_own_apps())

    types =
      module_info_plt
      |> PLT.keys(%{exception?: true})
      |> MapSet.new()
      |> MapSet.union(Compiler.list_types_with_impl(editable_modules, module_info_plt))

    for {module, beam_path} <- editable_beams,
        MapSet.member?(types, module),
        MapSet.member?(ebin_dirs, beam_dir(beam_path)),
        into: MapSet.new(),
        do: module
  end

  # The pages of the build. Overridable so this project's own test suite can choose them. Defaulted
  # here rather than in build_default_opts/0 so a run that skips compilation does not pay the sweep.
  defp list_page_modules(module_info_plt, opts) do
    opts[:page_modules] || Compiler.list_pages(module_info_plt)
  end

  # The modules whose IR the compile keeps: the ones the pages, the runtime and the chunks reach (see
  # Hologram.Compiler.list_kept_modules/3), and the given ones the derived definitions were resolved
  # from, so that the next compile doesn't build their IR again.
  defp list_kept_modules(mfas, modules_by_page, read_modules, module_info_plt) do
    mfas
    |> Compiler.list_kept_modules(modules_by_page, module_info_plt)
    |> Enum.concat(Enum.filter(read_modules, &PLT.member?(module_info_plt, &1)))
    |> Enum.uniq()
  end

  # The shapes of the queries the code writes, by module (see
  # Hologram.Compiler.list_query_shapes/3): the ones the kept data layer was derived with, the
  # modules the edit added, edited or removed read again. A module's shapes come from its own code,
  # so a module whose shapes changed is an edited one. Every module's are read when nothing is kept,
  # or what is kept was derived without them.
  defp list_query_shapes(
         %{query_shapes: kept_shapes},
         module_info_plt,
         ir_plt,
         module_digests_diff
       )
       when is_map(kept_shapes) do
    %{
      added_modules: added_modules,
      edited_modules: edited_modules,
      removed_modules: removed_modules
    } = module_digests_diff

    read_shapes =
      Compiler.list_query_shapes(module_info_plt, ir_plt, added_modules ++ edited_modules)

    kept_shapes
    |> Map.drop(edited_modules ++ removed_modules)
    |> Map.merge(read_shapes)
  end

  defp list_query_shapes(_kept_data_layer, module_info_plt, ir_plt, _module_digests_diff) do
    Compiler.list_query_shapes(module_info_plt, ir_plt)
  end

  # The modules that ask about an entity operation now and didn't before this compile, the added ones
  # included. The digest is taken of the debug info, which stays the same when a module compiled
  # without it is edited, so an edit that adds the first ask to such a module is in no diff, only here.
  defp list_new_operation_askers(module_info_plt, old_module_info_plt, previous_infos) do
    module_info_plt
    |> PLT.keys(%{operation_asker?: true})
    |> Enum.reject(&operation_asker_info?(previous_info(&1, old_module_info_plt, previous_infos)))
  end

  defp operation_asker_info?({:ok, %{operation_asker?: operation_asker?}}), do: operation_asker?

  defp operation_asker_info?(_module_info), do: false

  # The modules whose asks are judged: every one when nothing was kept, and when the vocabulary the
  # asks are judged against can have moved (see data_model_changed?/4). Else the added and edited
  # modules and the new askers (see list_new_operation_askers/3) alone: the verdict on a module depends
  # only on its own code and the vocabulary, so the compile that judged each of the rest still holds,
  # and their IR need not be built again (see Hologram.Compiler.operation_asks/3).
  defp operation_ask_modules(%{kept_data_layer: nil}), do: nil

  defp operation_ask_modules(%{data_model_changed?: true}), do: nil

  defp operation_ask_modules(inputs) do
    %{module_digests_diff: module_digests_diff, new_operation_askers: new_operation_askers} =
      inputs

    Enum.uniq(
      module_digests_diff.added_modules ++
        module_digests_diff.edited_modules ++ new_operation_askers
    )
  end

  # Whether the vocabulary the queries and the operation asks are judged against can have moved: an
  # edited, added or removed entity, role or policy module moves it, and so does an edited module
  # that was one before this compile and isn't any more. A removed module's kind cannot be read any
  # more, so a removal counts. An added or edited module's kind is read from the module info PLT,
  # which holds this compile's entry for it, and what an edited one was from its previous entry (see
  # previous_info/3).
  defp data_model_changed?(
         module_digests_diff,
         module_info_plt,
         old_module_info_plt,
         previous_infos
       ) do
    %{added_modules: added, edited_modules: edited, removed_modules: removed} =
      module_digests_diff

    removed != [] or Enum.any?(added ++ edited, &data_model_module?(&1, module_info_plt)) or
      Enum.any?(edited, &data_model_info?(previous_info(&1, old_module_info_plt, previous_infos)))
  end

  # Whether the migrations the data layer's client digest was derived with can have moved (see
  # Hologram.Compiler.build_sync_constants/3): an added, edited or removed migration module moves
  # them, a finalized one changing the digest while the data model stays. Kept apart from
  # data_model_changed?/2, since a migration moves no vocabulary and no derived definition. A
  # removed module's kind cannot be read any more, so a removal counts.
  # An edited module counts when it is a migration now or was one before: a migration edited into
  # an ordinary module drops its version from the bundle's as surely as a removed one.
  defp migrations_changed?(
         module_digests_diff,
         module_info_plt,
         old_module_info_plt,
         previous_infos
       ) do
    %{added_modules: added, edited_modules: edited, removed_modules: removed} =
      module_digests_diff

    removed != [] or
      Enum.any?(added ++ edited, &migration_info?(PLT.get(module_info_plt, &1))) or
      Enum.any?(edited, &migration_info?(previous_info(&1, old_module_info_plt, previous_infos)))
  end

  defp migration_info?(module_info), do: match?({:ok, %{migration?: true}}, module_info)

  defp data_model_module?(module, module_info_plt) do
    Reflection.entity?(module, module_info_plt) or Reflection.role?(module, module_info_plt) or
      Reflection.policy?(module, module_info_plt)
  end

  defp data_model_info?({:ok, %{entity?: entity?, role?: role?, policy?: policy?}}),
    do: entity? or role? or policy?

  defp data_model_info?(_module_info), do: false

  # What is known of the derived definitions before the data layer is derived:
  #
  #   * {:kept, derived} - the kept ones hold
  #   * {:changed, derived} - resolved again, and they differ from the kept ones
  #   * :unresolved - none kept, or a data model change moved the declarations they are resolved
  #     from, so the derivation resolves them (see settle_derived!/1)
  #
  # A query builder runs its helpers for real, and what those call in turn isn't seen, so an edit of
  # any Elixir module can change a definition. After every change of one the definitions are resolved
  # again and compared with the kept ones. With no read module kept, no derived field calls a query
  # builder and there is nothing to run. Compared strictly, since 1 and 1.0 are different values in a
  # query. An edit of an Erlang module isn't seen, nor is a change of a value a helper reads at run
  # time from the app config, a file or the database: the next change of an Elixir module picks it up.
  defp check_derived(%{derived: _derived}, %{data_model_changed?: true}), do: :unresolved

  defp check_derived(%{derived: derived}, %{changed_modules: []}), do: {:kept, derived}

  defp check_derived(%{derived: %{read_modules: []} = derived}, _build), do: {:kept, derived}

  defp check_derived(%{derived: kept_derived}, build) do
    derived = Compiler.resolve_derived_definitions(build.entity_types, build.ir_plt)

    if derived === kept_derived, do: {:kept, kept_derived}, else: {:changed, derived}
  end

  # No data layer kept, or one from before derived fields, which holds no definitions.
  defp check_derived(_kept_data_layer, _build), do: :unresolved

  # The modules the kept derived definitions were resolved from, none when there are none kept.
  defp derived_read_modules(%{derived: %{read_modules: read_modules}}), do: read_modules

  defp derived_read_modules(_kept_data_layer), do: []

  # The read modules whose IR a change of an entity type can have changed: all of them, since the
  # graph can't tell which ones spell the type's struct.
  defp stale_read_modules(_read_modules, []), do: []

  defp stale_read_modules(read_modules, _changed_entity_types), do: read_modules

  # The derived definitions the data layer is derived with (see check_derived/2). Resolved ones are
  # checked against the declarations of every type they reach, which only a resolved definition names
  # - kept ones passed that check when they were resolved.
  defp settle_derived!(%{derived_check: {:kept, derived}}), do: derived

  defp settle_derived!(%{derived_check: {:changed, derived}, entity_types: entity_types}) do
    DerivedValidator.validate_model!(entity_types, derived.definitions)

    derived
  end

  defp settle_derived!(%{derived_check: :unresolved} = context) do
    derived = Compiler.resolve_derived_definitions(context.entity_types, context.ir_plt)

    settle_derived!(%{context | derived_check: {:changed, derived}})
  end

  # What the rest of the compile reads of the data layer: the kept data layer's when it is kept (see
  # data_layer_kept?/3), else the one derived now (see derive_data_layer!/1).
  defp data_layer_output(true, %{kept_data_layer: kept_data_layer}) do
    %{
      derived: kept_data_layer.derived,
      js: kept_data_layer.sync_constants_js,
      row_types: kept_data_layer.row_types
    }
  end

  defp data_layer_output(false, context), do: derive_data_layer!(context)

  # Marks that a compile started in this VM, a run that finds nothing changed included, and puts in
  # the opts whether it is the VM's first (see nothing_changed?/1 and unload_replaced_modules/3).
  defp put_first_compile(opts) do
    Keyword.put(opts, :first_compile?, not Cache.mark_compile_started())
  end

  # The kept bundles of the chunks the app still has, by signature, marked as outdated. None without a
  # state.
  defp outdated_chunk_bundles_info(nil, _chunks), do: %{}

  defp outdated_chunk_bundles_info(kept_chunks, chunks) do
    for {signature, bundle_info} <- mark_file_system_use(kept_chunks.bundle_infos, kept_chunks),
        Map.has_key?(chunks, signature),
        into: %{} do
      {signature, Map.put(bundle_info, :outdated?, true)}
    end
  end

  # Whether the module info dump on disk is the one the given stamp belongs to (see
  # Hologram.Compiler.module_info_dump_stamp/1): the one this VM wrote last, or the one the first
  # compile in a VM loaded, under the compiler lock, so that nothing wrote it since. A dump another
  # VM wrote within the same second has another token. No dump and no stamp count as the same.
  defp own_dumps?(dump_stamp, module_info_plt_dump_path) do
    Compiler.module_info_dump_stamp(module_info_plt_dump_path) == dump_stamp
  end

  defp page_state_modules(mfas) do
    mfas
    |> Enum.map(fn {module, _function, _arity} -> module end)
    |> MapSet.new()
  end

  # Splits the pages into the ones whose kept reach still holds, keyed by page, and the ones whose
  # reach the data layer lists again: a page with no kept reach (a new page, or nothing kept), and a
  # page whose kept modules meet the given modules, for the reason a page's bundle is rebuilt then
  # (see Hologram.Compiler.partition_affected_pages/6). Every page is listed again when what the
  # walks of the implementations start with moved, since it's the same for every page. A page no
  # longer in the build is left out of both.
  defp partition_kept_page_reach(nil, page_modules, _impl_seeds, _reaching_modules),
    do: {%{}, page_modules}

  defp partition_kept_page_reach(
         %{impl_seeds: impl_seeds} = kept_data_layer,
         page_modules,
         impl_seeds,
         reaching_modules
       ) do
    {kept_page_reach, pages_to_list} =
      Enum.reduce(page_modules, {%{}, []}, fn page_module, {kept, to_list} ->
        case keepable_page_reach(kept_data_layer, page_module, reaching_modules) do
          {:ok, reach} -> {Map.put(kept, page_module, reach), to_list}
          :error -> {kept, [page_module | to_list]}
        end
      end)

    {kept_page_reach, Enum.reverse(pages_to_list)}
  end

  defp partition_kept_page_reach(_kept_data_layer, page_modules, _impl_seeds, _reaching_modules),
    do: {%{}, page_modules}

  # The modules of the functions that entered or left the async MFAs since the kept encoding inputs,
  # and of the waiting functions that call one of them directly: waiting code calls a function that
  # waits differently from one that doesn't, so its JavaScript changes too. A caller that doesn't
  # wait calls the plain version either way. With the async MFAs unchanged the graph isn't read.
  # With no kept inputs, all the async MFAs' modules.
  defp async_changed_modules(%{async_mfas: kept_async_mfas}, call_graph, async_mfas) do
    changed_mfas =
      kept_async_mfas
      |> MapSet.symmetric_difference(async_mfas)
      |> MapSet.to_list()

    waiting_callers =
      if changed_mfas == [] do
        []
      else
        call_graph
        |> CallGraph.list_callers(changed_mfas)
        |> Enum.filter(&MapSet.member?(async_mfas, &1))
      end

    MapSet.new(changed_mfas ++ waiting_callers, fn {module, _function, _arity} -> module end)
  end

  defp async_changed_modules(_kept_inputs, _call_graph, async_mfas) do
    MapSet.new(async_mfas, fn {module, _function, _arity} -> module end)
  end

  # The modules of the functions that entered or left the copy MFAs since the kept encoding inputs,
  # all the copy MFAs' modules when none are kept. A function's copy is part of its module's
  # JavaScript, so only these modules' JavaScript changes with the copy MFAs, which is why the copy
  # MFAs stay out of the encoding inputs comparison.
  defp copy_changed_modules(%{async_copy_mfas: kept_copy_mfas}, async_copy_mfas) do
    kept_copy_mfas
    |> MapSet.difference(async_copy_mfas)
    |> MapSet.union(MapSet.difference(async_copy_mfas, kept_copy_mfas))
    |> MapSet.new(fn {module, _function, _arity} -> module end)
  end

  defp copy_changed_modules(_kept_inputs, async_copy_mfas) do
    MapSet.new(async_copy_mfas, fn {module, _function, _arity} -> module end)
  end

  # Whether the kept bundles were made with the given inputs, the copy MFAs aside (see
  # copy_changed_modules/2).
  defp encoding_inputs_kept?(nil, _inputs), do: false

  defp encoding_inputs_kept?(kept_inputs, inputs) do
    Map.delete(kept_inputs, :async_copy_mfas) == Map.delete(inputs, :async_copy_mfas)
  end

  # The pages to rebuild and the kept ones, given what they'd be if no page shared code. Which
  # functions go into the files that pages share depends on the lists of all pages, so when they share
  # code and any page is rebuilt, added or removed, every page is rebuilt with those files.
  # TODO: in #3252, rebuild only the shared files and the pages whose functions changed.
  defp rebuild_sharing_pages([], kept_pages, _page_modules, []), do: {[], kept_pages}

  defp rebuild_sharing_pages(pages_to_rebuild, kept_pages, page_modules, _removed_pages) do
    if Hologram.share_page_code?() do
      {page_modules, []}
    else
      {pages_to_rebuild, kept_pages}
    end
  end

  # Whether the kept pages are listed again although nothing they reach was edited: what every page is
  # listed with changed. Without a runtime state, as after a compile that failed while bundling the
  # runtime, what they were listed with is unknown, so it counts as changed.
  defp relist_all_pages?(%{runtime: nil}, _listing_inputs), do: true

  defp relist_all_pages?(cache, listing_inputs) do
    cache.runtime.shared_mfas != listing_inputs.shared_mfas or
      runtime_dynamic_calls_changed?(cache.runtime, listing_inputs.runtime_dynamic_calls) or
      page_off_rules_changed?(cache.chunks, listing_inputs.off_rules)
  end

  # The kept chunk sizes a compile can fold with again: a size holds while the chunk's functions are
  # the ones it was sized with, which the key says, and their JavaScript is what it was, which the
  # encoding inputs say for every module and an edit denies for the edited ones and the ones that
  # reach them. None without a state.
  defp reusable_chunk_sizes(nil, _reaching_modules, _encoding_inputs_kept?), do: %{}
  defp reusable_chunk_sizes(_kept_chunks, _reaching_modules, false), do: %{}

  defp reusable_chunk_sizes(kept_chunks, reaching_modules, true) do
    Map.filter(kept_chunks.sizes, fn {mfas, _size} ->
      MapSet.disjoint?(page_state_modules(mfas), reaching_modules)
    end)
  end

  # The runtime's MFAs and the struct types its code names are walks of the graph, so a compile
  # that kept them (see runtime_kept?/3) finds the ones the runtime bundle on disk was built from.
  defp runtime_analysis(kept_runtime, _call_graph, true) do
    Map.take(kept_runtime, [
      :eager_mfas,
      :error_mfas,
      :error_types,
      :mfas,
      :shared_mfas,
      :types
    ])
  end

  defp runtime_analysis(_kept_runtime, call_graph, false) do
    CallGraph.runtime_analysis(call_graph)
  end

  # Without a state the names the kept chunk was built with are unknown, so they count as changed.
  defp runtime_atoms_changed?(nil, _runtime_body_atoms), do: true

  defp runtime_atoms_changed?(kept_runtime, runtime_body_atoms) do
    kept_runtime.body_atoms != runtime_body_atoms
  end

  # Without a state, as after a compile that failed while bundling the runtime, the imports the kept
  # pages and chunks leave out are unknown, so they count as changed. The first compile in a build dir
  # has no kept bundles, so it builds them all either way.
  defp runtime_js_bindings_changed?(nil, _js_binding_modules), do: true

  defp runtime_js_bindings_changed?(kept_runtime, js_binding_modules) do
    kept_runtime.js_binding_modules != js_binding_modules
  end

  # The runtime's MFAs and the app versions are derived from the graph alone, so a compile that left
  # the graph as it was keeps them, unless a dependency outside the graph was edited, which can move
  # a version (see Hologram.Compiler.app_versions_changed?/2). With no runtime state kept (the first
  # compile in a VM, or one after a compile that failed while bundling) they are listed again.
  defp runtime_kept?(nil, _graph_unchanged?, _module_digests_diff), do: false

  defp runtime_kept?(_kept_runtime, graph_unchanged?, module_digests_diff) do
    graph_unchanged? and
      not Compiler.app_versions_changed?(module_digests_diff, Reflection.otp_app())
  end

  # The page callers of the exposed runtime functions are left out: one opens functions only for a page
  # that has it in its own reach. The page starts or stops reaching it through an edit on a path from
  # the page's code, which reaches a module the page records, so the page is rebuilt then. A page that
  # doesn't reach it lists the same MFAs either way.
  defp runtime_dynamic_calls_changed?(kept_runtime, runtime_dynamic_calls) do
    keys = [:exposed, :indirect_calls, :open]

    Map.take(kept_runtime.dynamic_calls, keys) != Map.take(runtime_dynamic_calls, keys)
  end

  # The optional runtime subsystems this build needs (see
  # Hologram.Compiler.optional_runtime_subsystems/0), one predicate per subsystem: the data layer
  # when the application declares an entity type, the same fact that gates the database children,
  # the sync handshake and the sync constants statement, and decides whether the build serves a
  # data model bundle (see Hologram.Compiler.data_model_bundle/3), the dev tools when live reload or
  # the client error overlay is on (see Hologram.Compiler.live_reload?/0 and
  # Hologram.client_error_overlay?/0), since nothing calls them with both off, the scheduler when
  # pausable execution is on (see Hologram.pausable_execution?/0), a setting the bundle inputs carry,
  # so that flipping it rebuilds every bundle (see Hologram.Compiler.build_bundle_inputs/1), and the
  # worker pool, with the channels between its threads, when its setting is on (see
  # Hologram.worker_pool?/0) and the scheduler ships, since a worker runs its calls on it. Only the
  # runtime depends on the pool's setting, so the bundle inputs don't carry it, and flipping it
  # rebuilds the runtime alone (see keep_runtime_bundle?/3).
  defp runtime_subsystems(entity_types) do
    data_layer = if entity_types == [], do: [], else: [:data_layer]

    dev_tools =
      if Compiler.live_reload?() or Hologram.client_error_overlay?(), do: [:dev_tools], else: []

    scheduler = if Hologram.pausable_execution?(), do: [:scheduler], else: []

    worker_pool =
      if Hologram.worker_pool?() and Hologram.pausable_execution?(),
        do: [:threads, :worker_pool],
        else: []

    data_layer ++ dev_tools ++ scheduler ++ worker_pool
  end

  defp compiler_enabled? do
    # credo:disable-for-next-line Credo.Check.Warning.MixEnv
    Mix.env() not in [:dev, :test] or System.get_env("HOLOGRAM_START") == "1"
  end

  defp covered?(migrations, model) do
    Migrator.covered?(migrations, model)
  rescue
    _exception -> false
  end

  # The given kept chunk bundles, each with whether its code uses the client's file system. A bundle
  # that a compile that failed marked keeps its mark, since the kept MFAs can be newer than its code.
  defp mark_file_system_use(bundle_infos, kept_chunks) do
    Map.new(bundle_infos, fn {signature, bundle_info} ->
      marked_bundle_info =
        Map.put_new_lazy(bundle_info, :file_system?, fn ->
          kept_chunks.mfas_by_signature
          |> Map.get(signature, [])
          |> Compiler.uses_file_system?()
        end)

      {signature, marked_bundle_info}
    end)
  end

  # Only on the VM's first run: live reload would repeat it on each save.
  defp maybe_warn_outdated_unicode(opts) do
    if opts[:first_compile?] do
      warning = UnicodeDifferences.outdated_warning(opts[:unicode_versions].())

      if warning, do: Mix.shell().info([:yellow, warning, :reset])
    end

    :ok
  end

  # Dev only: the test database follows the data model, and a production boot refuses a data model
  # the migrations don't cover already.
  defp maybe_warn_uncovered_data_model(entity_types, role_modules, opts) do
    if opts[:env] == :dev do
      model = Model.from_modules(entity_types, role_modules)
      modules = Reflection.list_migrations()
      warning = uncovered_data_model_warning(Loader.list!(modules), Loader.draft(modules), model)

      if warning, do: Mix.shell().info([:yellow, warning, :reset])
    end

    :ok
  end

  defp language_server_build?(opts) do
    path_components = Path.split(opts[:build_dir])
    Enum.any?(@ls_build_dirs, fn dir -> dir in path_components end)
  end

  # A function can enter or leave the set with no edit of its module, when an edit of a function it
  # calls, directly or not, changes whether that one can pause. When no protocol call is between them,
  # its own module and its callers' reach that edit too, so their bundles are rebuilt with the ones the
  # edit reaches (see CallGraph.list_modules_reaching/2). That walk stops at protocol functions, but a
  # protocol's dispatcher always counts as able to pause, also one with its only implementation
  # hard-coded (see Hologram.Compiler.Bytecode.PauseTargets), so the set never changes through a
  # protocol. Turning the setting on or off rebuilds every bundle (see
  # Hologram.Compiler.build_bundle_inputs/1).
  defp list_pausable_mfas(erlang_info_plt, async_mfas) do
    if Hologram.pausable_execution?(),
      do: PausableFunctions.list(erlang_info_plt, async_mfas),
      else: MapSet.new()
  end

  # The types that decide the chunks each of the batch's pages preloads, sorted: the struct types its
  # client code names, with the regex scripts its functions need (see
  # Hologram.Compiler.list_regex_scripts/2), :runtime_atoms when they look up atoms, for the chunk
  # with the runtime's atoms (see Hologram.Compiler.put_runtime_atoms_chunk/2), :file_system when they
  # use the client's file system, for its chunk (see Hologram.Compiler.put_file_system_chunk/1), and
  # the code scripts they need (see Hologram.Compiler.list_code_scripts/1).
  defp list_batch_chunk_types(batch_reach_by_page, context) do
    Map.new(batch_reach_by_page, fn {page_module, reach} ->
      regex_scripts = Compiler.list_regex_scripts(reach.mfas, context.pattern_makers)
      atom_scripts = if Compiler.looks_up_atoms?(reach.mfas), do: [:runtime_atoms], else: []

      code_scripts = Compiler.list_code_scripts(reach.mfas)
      scripts = atom_scripts ++ code_scripts ++ file_scripts(reach.mfas) ++ regex_scripts

      {page_module, Enum.sort(scripts ++ reach.types)}
    end)
  end

  # A batch's pages are listed here rather than before the first batch, so the open tab's page is
  # bundled as soon as its own list is done; a page listed before the batches, one with no state,
  # reuses that list. The IR the pages' entry files read is built right after, what an earlier
  # compile kept being there already. A batch of the runtime alone lists nothing.
  defp list_batch_reach([], _context), do: []

  defp list_batch_reach(page_modules, context) do
    {listed_pages, unlisted_pages} =
      Enum.split_with(page_modules, &Map.has_key?(context.listed_reach_by_page, &1))

    listed_reach_by_page = Enum.map(listed_pages, &{&1, context.listed_reach_by_page[&1]})

    reach_by_page =
      unlisted_pages
      |> Compiler.list_bundle_reach_by_page(
        context.read_graph,
        context.analyses,
        context.module_info_plt,
        gate: context.gate,
        server_only_functions: context.call_graph.server_only_functions
      )
      |> Enum.concat(listed_reach_by_page)

    ir_modules =
      reach_by_page
      |> Enum.flat_map(fn {_page_module, reach} -> reach.mfas end)
      |> Compiler.list_ir_modules(context.module_info_plt)

    Compiler.build_missing_module_defs!(context.ir_plt, ir_modules, context.module_info_plt)

    reach_by_page
  end

  # The states of the pages to rebuild that an earlier compile built. Each still serves its bundle
  # until its new one is written, and its modules say what IR to keep and which pages it links to.
  defp list_old_page_states(page_modules, pages_plt) do
    Enum.flat_map(page_modules, fn page_module ->
      case PLT.get(pages_plt, page_module) do
        {:ok, page_state} -> [{page_module, page_state}]
        :error -> []
      end
    end)
  end

  # The bundles the given ones name, without the data model bundle: the pages' and the chunks', the
  # files with the code that pages share, and the runtime and error bundles once they are built.
  defp list_served_bundles_info(bundles) do
    Enum.reject(
      [bundles.runtime, bundles.error | Map.values(bundles.pages)] ++
        Map.values(bundles.chunks) ++ list_shared_bundles_info(bundles),
      &is_nil/1
    )
  end

  # The given old states of the pages whose bundle can still be served, with the files of the code it
  # shares with other pages: with a file gone, or in another static dir, the page digest PLT and the
  # chunk registry would name one this static dir does not have.
  defp list_served_page_states(old_page_states, static_dir) do
    Enum.filter(old_page_states, fn {_page_module, page_state} ->
      Compiler.usable_page_bundles?(page_state, static_dir)
    end)
  end

  # The files with the code that the pages of the given bundles share, each once.
  defp list_shared_bundles_info(bundles) do
    bundles.shared_by_page
    |> Map.values()
    |> Enum.flat_map(&Map.values/1)
    |> Enum.uniq()
  end

  # The MFAs of each chunk by its signature (see Hologram.Compiler.group_mfas_by_signature/1): each
  # chunked type's MFAs without the runtime's, with the reflection functions of the Ecto schemas client
  # code can call, regrouped, and the MFAs of the exception callbacks, grouped on their own, with the
  # option rules that are off. A compile that did not grow the graph for the chunks (see
  # build_chunk_reach/5) finds the ones the chunk bundles on disk were built from, as folded, and the
  # rules that were off then.
  defp list_chunk_mfas_by_signature(kept_chunks, nil, _call_graph_for_runtime, _context) do
    {kept_chunks.mfas_by_signature, kept_chunks.off_rules}
  end

  defp list_chunk_mfas_by_signature(_kept_chunks, chunk_reach, call_graph_for_runtime, context) do
    {mfas_by_key, off_rules} =
      CallGraph.list_chunk_mfas_with_off_rules(
        call_graph_for_runtime,
        context.page_modules,
        Map.merge(chunk_reach.entries_by_type, chunk_reach.entries_by_callback),
        chunk_reach.client_protocols,
        context.runtime_analysis
      )

    # The struct types any page can hold whatever its own code names. They come from the graph, the
    # gate_held_types and the app's own types, so the chunks can be kept while none of these changed
    # (see chunk_analysis_kept?/3).
    types =
      context.impl_seeds.types
      |> MapSet.union(context.gate_held_types)
      |> MapSet.union(context.own_types)

    {mfas_by_type, mfas_by_callback} =
      Map.split_with(mfas_by_key, fn {key, _mfas} -> is_atom(key) end)

    type_mfas_by_signature =
      mfas_by_type
      |> CallGraph.add_chunk_reflection_mfas(
        call_graph_for_runtime,
        context.page_modules,
        types,
        context.runtime_analysis,
        off_rules.chunks
      )
      |> Compiler.group_mfas_by_signature()
      |> Compiler.merge_held_chunks(context.held_types)

    # Grouped apart from the types, so that the types' chunks, which the pages preload, are the ones
    # they would be without the callbacks, with one exception: a callback that calls a guarded function
    # by its name turns that function's option rule off for the pages and the types' chunks too, so they
    # can grow. With the rule on, the callback could run a copy of the function without the code it
    # needs. A function can be in a chunk of each kind.
    callback_mfas_by_signature = Compiler.group_mfas_by_signature(mfas_by_callback)

    {Map.merge(type_mfas_by_signature, callback_mfas_by_signature), off_rules}
  end

  # Whether the option rules that are off for the pages differ from the ones the kept pages were listed
  # with. They are kept with the chunks, which replace them in every compile that lists them again,
  # after the pages to rebuild are recorded as pending.
  defp page_off_rules_changed?(nil, _off_rules), do: true

  defp page_off_rules_changed?(kept_chunks, off_rules) do
    kept_chunks.off_rules.pages != off_rules.pages
  end

  # The pages of the last compile that no longer exist, sorted: the ones it kept a state for, and the
  # ones it left pending, which have none when no compile has built them.
  defp list_removed_pages(cache, page_modules) do
    cache.pages_plt
    |> PLT.keys()
    |> MapSet.new()
    |> MapSet.union(cache.pending_pages)
    |> MapSet.difference(MapSet.new(page_modules))
    |> Enum.sort()
  end

  # What the runtime's dynamic calls open is taken from the runtime's MFAs, so a compile that kept
  # them (see runtime_kept?/3) keeps it too.
  defp list_runtime_dynamic_calls(kept_runtime, _call_graph, _runtime_analysis, _ir_plt, true),
    do: kept_runtime.dynamic_calls

  defp list_runtime_dynamic_calls(_kept_runtime, call_graph, runtime_analysis, ir_plt, false) do
    CallGraph.runtime_dynamic_calls(call_graph, runtime_analysis, ir_plt)
  end

  # The modules unload_replaced_modules/3 checks, with the status that makes a module stale: the
  # diff's added and edited modules if their code is not their beam's, and its removed ones if they
  # have no beam. When a cold compile took the diff against a module info dump this VM has not seen,
  # which may be another OS process's that matches its new beams, the loaded modules of every
  # editable app too: the editable beams', and the ones loaded from an editable app's ebin dir.
  defp list_unload_candidates(module_digests_diff, context) do
    diff_statuses =
      (module_digests_diff.added_modules ++ module_digests_diff.edited_modules)
      |> Map.new(&{&1, :modified})
      |> Map.merge(Map.new(module_digests_diff.removed_modules, &{&1, :removed}))

    if context.cache.editable_modules == nil and
         context.before_dump_stamp != context.cache.seen_dump_stamp do
      list_loaded_editable_modules()
      |> Map.new(&{&1, :removed})
      |> Map.merge(Map.new(context.editable_modules, &{&1, :modified}))
      |> Map.merge(diff_statuses)
    else
      diff_statuses
    end
  end

  # The loaded modules whose beam the VM names is in an editable app's ebin dir (see
  # Hologram.Reflection.list_editable_apps/0), the ones whose beam is gone included.
  defp list_loaded_editable_modules do
    ebin_dirs = ebin_dirs(Reflection.list_editable_apps())

    for {module, beam_path} <- :code.all_loaded(),
        is_list(beam_path),
        MapSet.member?(ebin_dirs, beam_dir(beam_path)),
        do: module
  end

  # Returns the cache, the module info PLT to diff against (the cache's own on a warm compile, which
  # the scan brings in line in place) and the stamp of the module info dump the before picture came
  # from (see Hologram.Compiler.module_info_dump_stamp/1), whose mtime is the dump time the module
  # info reuse guard takes. The kept module infos are the proof that the kept IR PLT and call graph
  # are exactly in line with them, whatever another VM wrote to the build dir since, and they are
  # trusted only between two finished compiles (the cache keeps the editable modules then). Without
  # them (the first compile in a VM, or after a failed one), or when the pausable execution setting
  # is no longer the one the kept graph was built with, the cache is emptied and the build dir is the
  # before picture: the graph comes from its dump and the module info dump written next to it says
  # what changed. The compile state dump next to them is the after picture, what the bundles on disk
  # were built from.
  defp load_before_state(build_dir, paths, sup) do
    kept_cache = Cache.get()

    pausable_setting_changed? =
      kept_cache.call_graph.pausable_execution? != Hologram.pausable_execution?()

    if kept_cache.editable_modules == nil or pausable_setting_changed? do
      :ok = Cache.reset_kept_state()
      cache = Cache.get()

      # The two dumps are one before picture, and the graph dump is never written without the module
      # info dump, so a module info dump without a graph dump is not a before picture: diffing
      # against it would report no changes and leave the empty graph with nothing to patch. Neither
      # is a graph dump whose module info dump was deleted: diffing against no infos would report no
      # module as removed, and the graph would keep the vertices and edges of the modules deleted
      # since the dump (see CallGraph.patch/2). Neither is a graph dump of another dump version or of
      # the other pausable execution setting, which the graph does not load (see CallGraph.load/2).
      # Without a graph dump every module counts as added, of which the pages and the broadcast
      # callers are patched in, and the graph is grown from them (see
      # Hologram.Compiler.build_reach!/2). Nor are the dumps while a compile that stopped writing
      # them left the before picture marker (see compile/1): the graph can be from an edit the infos
      # are from before.
      {module_info_plt, dump_stamp} =
        with false <- paths.before_picture_pending?,
             true <- File.exists?(paths.call_graph_dump_path),
             true <- File.exists?(paths.module_info_plt_dump_path),
             :ok <- CallGraph.load(cache.call_graph, paths.call_graph_dump_path) do
          # The after picture of the compile that wrote the before picture: the bundles it left and
          # what they were built from. Its page states are trusted only against the diff of these
          # module infos, which is why it is loaded here and not with a module info dump alone. A
          # dump of another version, or none, leaves every page to be built.
          maybe_load_compile_state(paths.compile_state_dump_path)

          {plt, dump_path, _dumped_at} =
            Compiler.maybe_load_module_info_plt(build_dir, supervisor: sup)

          {plt, Compiler.module_info_dump_stamp(dump_path)}
        else
          _no_usable_dump -> {PLT.start(supervisor: sup), nil}
        end

      # Taken after the loads, so that the snapshot holds what was loaded.
      {Cache.get(), module_info_plt, dump_stamp}
    else
      # Cleared before anything is patched in place: a compile that dies mid-patch can leave the
      # kept graph without edges that only its callers would rebuild, and the kept infos half
      # scanned, so the next compile must start from the dumps rather than from a half-patched
      # graph. The infos are marked as kept again last, after the dumps.
      :ok = Cache.clear_module_infos()

      {kept_cache, kept_cache.module_info_plt,
       kept_cache.dumped_at && {kept_cache.dumped_at, kept_cache.dump_token}}
    end
  end

  # The data model as this compile's module info PLT records it: no beam is read. The model cache
  # is filled before the validation, since the validators read it (the role grant store answers its
  # relationships from it). The :data_model_ready option is called once the model is valid.
  #
  # Nothing but the module info PLT has moved when this runs: the IR and the call graph are patched
  # after it. So a failure here, of any kind, is undone. The entries the update replaced are put
  # back, and the tracer still holds the compiled modules, so the next compile in this VM finds the
  # same changes again, from the kept state and not from the dumps. The model cache keeps what
  # this compile put there: it describes the modules that are loaded, valid or not. Live reload
  # keeps the model under a hold from a save until the runtime has loaded what a compile derived
  # from it, so meanwhile nothing but the compile reads it (see Hologram.Entity.Model.hold/0). The
  # failure is then told to the :data_model_failed option, with the kept state already back, and
  # raised again.
  defp load_data_model!(module_info_plt, before, opts) do
    entity_types = Reflection.list_entities(module_info_plt)
    role_modules = Reflection.list_roles(module_info_plt)
    user_entity = Reflection.user_entity(module_info_plt)

    put_model_facts(entity_types, role_modules, user_entity)
    validate_data_model!(entity_types, role_modules)
    opts[:data_model_ready].(entity_types, role_modules)
    maybe_warn_uncovered_data_model(entity_types, role_modules, opts)

    :ok
  catch
    kind, reason ->
      stacktrace = __STACKTRACE__

      restore_before_state(module_info_plt, before)
      opts[:data_model_failed].(kind, reason)

      :erlang.raise(kind, reason, stacktrace)
  end

  # A dump of another version is not loaded (see Hologram.Compiler.Cache.load_compile_state/1): the
  # state stays empty, as it does with no dump.
  defp maybe_load_compile_state(compile_state_dump_path) do
    if File.exists?(compile_state_dump_path) do
      Cache.load_compile_state(compile_state_dump_path)
    end
  end

  # The JavaScript inputs are the served bundles' own records, so that a file saved while the compile
  # ran is recorded as the bundle that read it saw it. So are the Erlang digests the graph's own.
  defp maybe_record_compile_inputs(served_bundles_info, dump_path, opts) do
    cache = Cache.get()

    if MapSet.size(cache.pending_pages) == 0 do
      erlang_digests = Compiler.list_erlang_digests(cache.call_graph.erlang_info_plt)

      js_inputs =
        served_bundles_info
        |> Enum.flat_map(& &1.js_inputs)
        |> Enum.uniq()

      opts
      |> CompileInputs.build()
      |> Map.put(:erlang_digests, erlang_digests)
      |> Map.put(:js_inputs, js_inputs)
      |> CompileInputs.dump(dump_path)
    end
  end

  # The removal here shares the path-based race documented at
  # remove_lock_for_dead_process/2, in its narrowest form: only an integer comparison
  # separates the age check from the removal, where that function spends milliseconds
  # in a liveness check, and reaching this branch at all needs a lock abandoned inside
  # the microsecond window between creating it and writing the OS-level PID into it.
  # Still a reduction of what it replaces, which deleted every empty lock on sight,
  # with no age gate, on ordinary concurrent compiles.
  defp maybe_remove_abandoned_empty_lock(lock_path) do
    case File.stat(lock_path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} ->
        if System.os_time(:second) - mtime > @abandoned_empty_lock_grace_period_s do
          Logger.info("Hologram: removing abandoned empty lock file")
          File.rm(lock_path)
        end

      # The file is already gone: its owner either completed the acquisition and
      # then finished, or cleaned up after itself.
      {:error, _reason} ->
        :ok
    end
  end

  # Gone already is fine: a compile that kept the data layer wrote no marker. Any other failure
  # raises, since a marker left in place would make every later compile start from nothing.
  defp remove_pending_marker!(path) do
    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> raise File.Error, reason: reason, action: "remove file", path: path
    end
  end

  defp maybe_remove_file(lock_path) do
    if File.exists?(lock_path) do
      File.rm(lock_path)
    end
  end

  defp maybe_remove_stale_lock(lock_path) do
    if File.exists?(lock_path) do
      case File.read(lock_path) do
        {:ok, os_pid_str} ->
          validate_lock_file_and_proceed_accordingly(lock_path, os_pid_str)

        {:error, _reason} ->
          remove_unreadable_lock_file(lock_path)
      end
    end
  end

  # A check spells the entity operation it asks about, and a name no allow line on any entity type
  # declares is a typo or a rename - refused here rather than answered no forever. The asks of every
  # module are judged, whether or not anything calls it, so that an incremental compile refuses what a
  # build into an empty build dir does. Judged on every compile whose diff is not empty or that found a
  # new asker, whether or not the data layer is kept: an edit of any module can add an ask, server code
  # included. And on every compile that keeps no data layer, since no compile judged the asks for it.
  defp maybe_validate_operations!(entity_types, module_info_plt, ir_plt, inputs) do
    %{
      kept_data_layer: kept_data_layer,
      module_digests_diff: module_digests_diff,
      new_operation_askers: new_operation_askers
    } = inputs

    if kept_data_layer == nil or new_operation_askers != [] or
         module_digests_diff != %{added_modules: [], edited_modules: [], removed_modules: []} do
      Compiler.validate_operations!(entity_types, module_info_plt, ir_plt,
        modules: operation_ask_modules(inputs)
      )
    end
  end

  # Phoenix's code reloader (up to 1.8.9) treats the per-app compile.lock files in
  # the umbrella build dir as configuration inputs, and refuses to reload any
  # umbrella app whose compile.lock is newer than its Elixir compile manifest.
  # Every Mix invocation bumps the locks without necessarily recompiling anything,
  # so in an umbrella the check fails from boot onwards - every live reload and
  # every request served through the Phoenix.CodeReloader plug raises
  # "could not compile application". Touching the manifests right after the
  # Hologram compiler runs keeps them newer than the locks, which lets the check
  # pass without changing what gets recompiled. Single-app projects have no
  # in-umbrella deps, so this is a no-op for them.
  # Fixed upstream after Phoenix 1.8.9 (phoenixframework/phoenix#6753).
  # TODO: Remove once Hologram requires a Phoenix version containing the fix.
  defp refresh_umbrella_app_manifests do
    build_lib_dir = Path.join(Mix.Project.build_path(), "lib")

    umbrella_apps()
    |> Enum.map(&Path.join([build_lib_dir, to_string(&1), ".mix", "compile.elixir"]))
    |> Enum.filter(&File.exists?/1)
    |> Enum.each(&File.touch!/1)
  end

  # The data model bundles the first batch replaces, or every one for a build that serves none.
  # Returns whether it removed any. A compile that failed after writing the new bundle left the old
  # one here, so the retry finds it, and still reports the change to the tabs.
  defp remove_replaced_data_model_bundles(%{first_batch?: false}, _context), do: false

  defp remove_replaced_data_model_bundles(%{first_batch?: true}, context) do
    kept_bundle_path = context.data_model_bundle && context.data_model_bundle.static_bundle_path

    Compiler.remove_data_model_bundles(context.opts[:static_dir], kept_bundle_path)
  end

  # The runtime bundle and the error bundle are found by scanning the static dir rather than through
  # the page digest PLT, so the ones that built ones replace go before the registry reloads, which could
  # otherwise pick one over them. Found by name rather than through the kept state, which a compile that
  # failed after bundling has forgotten while the old ones are still on disk.
  defp remove_replaced_runtime_bundles(built_bundles_info, static_dir) do
    case Enum.filter(built_bundles_info, &(&1.bundle_name in ["runtime", "runtime-errors"])) do
      [] ->
        :ok

      bundles_info ->
        kept_paths = Enum.flat_map(bundles_info, &bundle_file_paths/1)

        static_dir
        |> File.ls!()
        |> Enum.filter(&String.starts_with?(&1, "runtime-"))
        |> Enum.map(&Path.join(static_dir, &1))
        |> Enum.reject(&(&1 in kept_paths))
        |> Enum.each(&File.rm/1)
    end
  end

  defp remove_lock_file_with_invalid_os_pid(lock_path) do
    Logger.info("Hologram: removing lock file with invalid OS-level PID format")
    File.rm(lock_path)
  end

  # Known, unclosed race, shared with maybe_remove_abandoned_empty_lock/1 and widest
  # here: the removal is by path, not owner-verified. Deciding that os_pid is dead
  # takes milliseconds (SystemUtils.os_process_alive?/1 shells out to ps or tasklist),
  # and by the time File.rm/1 runs, the file at this path may no longer be the one
  # that was diagnosed. Two invocations in different OS processes reading the same lock
  # left behind by a killed process both diagnose it dead (two in one VM can't, since
  # they take the stale check in turns, see with_vm_lock/1); the first removes it, acquires
  # its own lock and starts compiling; the second's removal then deletes that live
  # lock, and both compile at once.
  #
  # Left as is deliberately. Rechecking the file's identity right before the removal
  # would only shrink the window from milliseconds to microseconds while making the
  # code look safe, and microsecond windows between two file operations are exactly
  # what made this lock flaky before (see the empty-content clause of
  # validate_lock_file_and_proceed_accordingly/2). Closing it properly means making
  # existence and ownership one atomic object, i.e. a lock directory - File.mkdir/1
  # is atomic and fails when the directory exists, with the OS-level PID in a file
  # inside it - which restructures acquisition, release and stale detection alike.
  # Worth doing only if this is ever actually observed: unlike the empty-lock race it
  # needs a lock orphaned by a killed process, which the cleanup in with_file_lock/2
  # prevents on every normal exit, plus two invocations landing in the liveness check
  # within the same few milliseconds.
  defp remove_lock_for_dead_process(lock_path, os_pid) do
    Logger.info(
      "Hologram: removing stale lock file (OS-level process #{os_pid} no longer exists)"
    )

    File.rm(lock_path)
  end

  # Can't race an acquire in this VM, since the VM lock orders them (see with_vm_lock/1), and another
  # OS process never removes a lock naming a live process. Two containers that share the build dir
  # and whose VMs got the same OS-level PID would take each other's live locks for their own, which
  # isn't supported: the liveness check can't see into another container's processes anyway.
  defp remove_lock_of_this_vm(lock_path) do
    Logger.info("Hologram: removing stale lock file (no process of this VM holds it)")
    File.rm(lock_path)
  end

  defp remove_unreadable_lock_file(lock_path) do
    Logger.info("Hologram: removing unreadable lock file")
    File.rm(lock_path)
  end

  # A cold compile kept nothing to go back to (its editable modules are nil): the next compile
  # starts from the dumps, as it would have.
  defp restore_before_state(_module_info_plt, %{editable_modules: nil}), do: :ok

  defp restore_before_state(module_info_plt, before) do
    Compiler.restore_module_infos(module_info_plt, before.previous_infos)
    Cache.put_module_infos(before.dump_stamp, before.editable_modules)
  end

  # Keeps the stamp of the module info dump as the one this VM saw in line with the beams, on a run
  # that found nothing changed (see list_unload_candidates/2).
  defp see_module_info_dump(opts) do
    opts[:build_dir]
    |> Path.join(Reflection.module_info_plt_dump_file_name())
    |> Compiler.module_info_dump_stamp()
    |> Cache.put_seen_dump_stamp()
  end

  defp stamp_mtime(nil), do: nil

  defp stamp_mtime({mtime, _token}), do: mtime

  # Lists all apps of the enclosing umbrella project, whether the compiler runs in
  # the umbrella root context or in a child app context. Empty in single-app projects.
  # TODO: Remove together with refresh_umbrella_app_manifests/0 (see the removal
  # note there), which is its only caller.
  defp umbrella_apps do
    case Mix.Project.apps_paths() do
      nil ->
        case umbrella_sibling_apps() do
          [] -> []
          sibling_apps -> [Mix.Project.config()[:app] | sibling_apps]
        end

      apps_paths ->
        Map.keys(apps_paths)
    end
  end

  # TODO: Remove together with refresh_umbrella_app_manifests/0 (see the removal
  # note there) - umbrella_apps/0 is its only caller.
  defp umbrella_sibling_apps do
    Mix.Dep.cached()
    |> Enum.filter(& &1.opts[:in_umbrella])
    |> Enum.map(& &1.app)
  end

  # Unloads the loaded modules of the diff, and of every editable app after another process's module
  # info dump (see list_unload_candidates/2), whose code is not their beam's, or that have no beam
  # any more. Another OS process compiled or deleted them, so the VM still runs their old code, which
  # the server renders with and this compile reads props and routes from. Phoenix's reloader unloads
  # such modules too, but misses some: without its Mix listener it goes by the manifest's mtime in
  # whole seconds, and it covers only its reloadable apps. Unloaded the same way, so that a call
  # loads the new beam. The modules this VM's compiler reported are its own compile's, loaded new.
  # Hologram's own modules are left loaded: this compile runs them, and would run two versions of the
  # compiler at once. Nothing is unloaded on the first compile in a VM: the tracer reports none of
  # the modules Elixir compiled before it, which the VM loaded from the beams Elixir just wrote.
  defp unload_replaced_modules(_module_digests_diff, _compiled_modules, %{first_compile?: true}),
    do: :ok

  defp unload_replaced_modules(module_digests_diff, compiled_modules, context) do
    stale_statuses = list_unload_candidates(module_digests_diff, context)

    hologram_lib_prefix =
      Compiler
      |> Reflection.source_path()
      |> Path.dirname()
      |> Path.dirname()
      |> Kernel.<>("/")

    # In this order, since the source path is read from a loaded module, and the status costs an
    # md5 of the beam.
    stale_statuses
    |> Map.keys()
    |> Enum.filter(fn module ->
      not MapSet.member?(compiled_modules, module) and :code.is_loaded(module) != false and
        not hologram_lib_module?(module, hologram_lib_prefix)
    end)
    |> :code.module_status()
    |> Enum.each(fn {module, status} ->
      if status == stale_statuses[module] do
        :code.purge(module)
        :code.delete(module)
      end
    end)
  end

  # The names of the Unicode properties the app's fixed regexes use, the kept chunk state's when the
  # chunk analysis is kept: they are read from modules in the graph, and from the entity types.
  defp used_regex_properties(true, kept_chunks, _pattern_makers, _entity_types),
    do: kept_chunks.used_regex_properties

  defp used_regex_properties(false, _kept_chunks, pattern_makers, entity_types),
    do: Compiler.list_used_regex_properties(pattern_makers, entity_types)

  # Without a state there is no kept chunk either, so the properties count as changed.
  defp used_regex_properties_changed?(nil, _used_regex_properties), do: true

  defp used_regex_properties_changed?(kept_chunks, used_regex_properties) do
    kept_chunks.used_regex_properties != used_regex_properties
  end

  # Writes the data model bundle of the build, or keeps it when it is on disk, and returns whether it
  # wrote it. Only in the first batch, and once esbuild is done. The bundle it replaces stays until
  # the batch is done (see remove_replaced_data_model_bundles/2), since the asset path registry
  # names it until then.
  defp write_data_model_bundle(%{first_batch?: true}, %{data_model_bundle: bundle})
       when bundle != nil do
    Compiler.write_data_model_bundle!(bundle)
  end

  defp write_data_model_bundle(_shared, _context), do: false

  defp validate_data_model!(entity_types, role_modules) do
    EntityValidator.validate_model!(entity_types)
    PolicyValidator.validate_model!(entity_types, role_modules)

    # The mapping and the plan are discarded - only the fail-fast derivation checks matter here, the
    # plan's that no two of the indexes the framework's lookups need derive one name.
    entity_types
    |> Mapper.derive!(role_modules)
    |> IndexPlan.framework_plan()

    :ok
  end

  # Listed from the beams: no compile runs, so no module info PLT is in line with them. Listed and
  # validated only when an application's compile manifest moved since the record of the last
  # validation that passed (see Hologram.Compiler.DataModelInputs): a manifest moves whenever a
  # module of its application is compiled or removed, so a model that was valid against the same
  # manifests still is. A validation that fails raises before the record is written, so the next
  # invocation validates again.
  defp validate_uncompiled_data_model!(opts) do
    record_path = Path.join(opts[:build_dir], Reflection.data_model_inputs_dump_file_name())
    record = DataModelInputs.load(record_path)

    if record == nil or not DataModelInputs.unchanged?(record, opts) do
      entity_types = Reflection.list_entities()
      role_modules = Reflection.list_roles()
      user_entity = Enum.find(entity_types, &Reflection.user_entity?/1)

      put_model_facts(entity_types, role_modules, user_entity)
      validate_data_model!(entity_types, role_modules)
      maybe_warn_uncovered_data_model(entity_types, role_modules, opts)

      # An invocation that never compiles may be the first thing to run in a fresh build.
      File.mkdir_p!(opts[:build_dir])

      opts
      |> DataModelInputs.build()
      |> DataModelInputs.dump(record_path)
    end

    :ok
  end

  # The :next_batch option answers with pages to build now: some of the remaining ones, and at least
  # one, since an empty batch would ask again forever.
  defp validate_batch!(:stop, _remaining_pages), do: :stop

  defp validate_batch!([_page_module | _rest] = page_modules, remaining_pages) do
    unknown_pages = Enum.reject(page_modules, &MapSet.member?(remaining_pages, &1))

    if unknown_pages != [] do
      raise ArgumentError,
            "Hologram: the :next_batch option returned pages that are not left to build: " <>
              inspect(unknown_pages)
    end

    Enum.uniq(page_modules)
  end

  defp validate_batch!(batch, _remaining_pages) do
    raise ArgumentError,
          "Hologram: the :next_batch option must return a non-empty list of pages or :stop, got: " <>
            inspect(batch)
  end

  # An empty lock file is a lock in the middle of being acquired, not an invalid one:
  # with_file_lock/2 creates the file with File.open/2 and only then writes the owner's PID
  # into it, so an invocation in another OS process can read it in between and must leave
  # it alone (one in this VM can't, see with_vm_lock/1).
  # Treating it as invalid would delete a lock that was just legitimately acquired and
  # let both compilations run at once.
  #
  # The empty state cannot be removed outright. The textbook fix is to write the PID to
  # a temp file and hard-link it into place - :file.make_link/2 is atomic and fails with
  # :eexist when the target exists - but hard links are not dependable on Windows, which
  # Hologram supports, and a platform fallback would reintroduce the very two-step
  # acquisition the idiom exists to remove.
  #
  # The one state left is an empty lock whose owner died between the two steps: nothing
  # would ever fill or remove it. Hence the grace period - an empty lock is respected
  # only while it is young, and the retry loop's stale check clears an abandoned one
  # shortly after the grace period expires.
  defp validate_lock_file_and_proceed_accordingly(lock_path, "") do
    maybe_remove_abandoned_empty_lock(lock_path)
  end

  # A lock naming this VM's OS-level PID is held by no process of this VM, since each holder in it
  # holds the VM lock as well, and so does the caller (see with_vm_lock/1). Its holder was killed,
  # which skips the removal in with_file_lock/2, or an earlier VM with the same OS-level PID left
  # it, as after a container restart. The OS-level liveness check would always find this VM alive.
  defp validate_lock_file_and_proceed_accordingly(lock_path, os_pid_str) do
    case Integer.parse(os_pid_str) do
      {os_pid, _remainder} ->
        cond do
          Integer.to_string(os_pid) == System.pid() ->
            remove_lock_of_this_vm(lock_path)

          not SystemUtils.os_process_alive?(os_pid) ->
            remove_lock_for_dead_process(lock_path, os_pid)

          true ->
            :ok
        end

      :error ->
        remove_lock_file_with_invalid_os_pid(lock_path)
    end
  end

  # Only mix compile puts the app's ebin dir on the code path, so the app isn't there when the task
  # runs on its own.
  defp validate_otp_app_on_code_path! do
    otp_app = Reflection.otp_app()

    if :code.priv_dir(otp_app) == {:error, :bad_name} do
      raise Hologram.CompileError,
        message:
          "the #{inspect(otp_app)} app isn't on the code path - run mix compile instead, " <>
            "which runs the Hologram compiler too"
    end

    :ok
  end

  # Runs here rather than in each module's own compilation: every module is compiled by now, so a
  # used component's __props__/0 is simply callable, with no compile-time dependency on it and no
  # deadlock when a component renders itself. Only the templates an edit can affect are validated
  # (see Hologram.Compiler.list_templatables_to_validate/3), and the IR of the ones no page reaches is
  # built for that alone. Returns the modules each templatable's template uses and the refs it
  # declares, kept for the next compile, and the refs each page renders, for its bundle.
  #
  # A template's refs depend on its own IR alone, so the ones it validates are summarized again and
  # the others kept. Whether they clash depends on every template a page renders, so the check runs
  # over all of them every compile, which reads no IR. A compile that kept no refs, after a compile
  # state written before they were kept, validates every template.
  defp validate_templates(
         templatable_modules,
         page_modules,
         module_digests_diff,
         cache,
         ir_plt,
         module_info_plt
       ) do
    kept_template_modules = if cache.template_refs, do: cache.template_modules

    modules_to_validate =
      Compiler.list_templatables_to_validate(
        templatable_modules,
        module_digests_diff,
        kept_template_modules
      )

    Compiler.build_missing_ir!(ir_plt, modules_to_validate)
    validated_template_modules = Compiler.validate_prop_usages(modules_to_validate, ir_plt)

    template_refs =
      keep_template_entries(
        kept_template_modules && cache.template_refs,
        templatable_modules,
        Compiler.list_template_refs_by_module(modules_to_validate, ir_plt)
      )

    ref_names_by_page =
      Compiler.check_template_refs(template_refs, page_layouts(page_modules, module_info_plt))

    template_modules =
      keep_template_entries(
        kept_template_modules,
        templatable_modules,
        validated_template_modules
      )

    {template_modules, template_refs, ref_names_by_page}
  end

  # Whether any of the given pages was built with waiting code of its own.
  defp waiting_page?(page_modules, pages_plt) do
    Enum.any?(
      page_modules,
      &match?({:ok, %{waiting_mfas: [_mfa | _rest]}}, PLT.get(pages_plt, &1))
    )
  end

  # Whether the graph of waiting code (see Hologram.Compiler.CallGraph.build_waiting_graph/2) can
  # differ from the one of the last compile: its functions changed, or a changed module holds one of
  # them, whose calls can have changed. With no kept inputs nothing tells.
  defp waiting_graph_changed?(nil, _mfa_sets, _walk_diff), do: true

  defp waiting_graph_changed?(kept_inputs, mfa_sets, walk_diff) do
    changed_modules =
      MapSet.new(walk_diff.added_modules ++ walk_diff.edited_modules ++ walk_diff.removed_modules)

    in_changed_module? = fn {module, _function, _arity} ->
      MapSet.member?(changed_modules, module)
    end

    kept_inputs.async_mfas != mfa_sets.async_mfas or
      kept_inputs.async_copy_mfas != mfa_sets.copy_mfas or
      Enum.any?(mfa_sets.async_mfas, in_changed_module?) or
      Enum.any?(mfa_sets.copy_mfas, in_changed_module?)
  end

  # The caller holds the VM lock (see with_vm_lock/1). Retries within itself, not with_lock/2: the VM
  # lock is granted to its holder again, and the inner release would free the outer one.
  defp with_file_lock(lock_path, fun) do
    lock_path
    |> Path.dirname()
    |> File.mkdir_p!()

    maybe_remove_stale_lock(lock_path)

    case File.open(lock_path, [:write, :exclusive]) do
      {:ok, file} ->
        # Write OS-level PID to lock file for stale lock detection
        IO.write(file, "#{System.pid()}")
        File.close(file)

        try do
          fun.()
        after
          maybe_remove_file(lock_path)
        end

      {:error, :eexist} ->
        Logger.info("Hologram: compiler already running, waiting...")
        :timer.sleep(1_000)
        with_file_lock(lock_path, fun)

      {:error, reason} ->
        raise "Hologram: failed to acquire compiler lock: #{inspect(reason)}"
    end
  end

  # Runs the given function while it holds the compiler lock: the VM lock, then the lock file at the
  # given path.
  defp with_lock(lock_path, fun) do
    with_vm_lock(fn -> with_file_lock(lock_path, fun) end)
  end

  # Runs the given function while it holds the compiler's VM lock.
  #
  # The lock file keeps out compiles in other OS processes. Within this VM a VM lock keeps them out,
  # a :global lock on this node alone, taken before the file is touched and held until it is
  # removed, so a process reading the file holds it too, and a lock file naming this VM's OS-level
  # PID is then known to be stale (see validate_lock_file_and_proceed_accordingly/2). It is released
  # when its holder dies, killed included, which the file isn't. Not keyed by the path, so that two
  # spellings of one path can't get two VM locks. Released on node() read again, since distribution
  # may have started or stopped meanwhile, which would make a release on the old node name a no-op.
  # Not re-entrant: the function must not take the same lock again.
  defp with_vm_lock(fun) do
    vm_lock_id = {{__MODULE__, :compiler}, self()}

    if :global.set_lock(vm_lock_id, [node()], 0) do
      try do
        fun.()
      after
        :global.del_lock(vm_lock_id, [node()])
      end
    else
      Logger.info("Hologram: compiler already running, waiting...")
      :timer.sleep(1_000)
      with_vm_lock(fun)
    end
  end

  # The batch limit the runtime bundle carries, built now or kept with the client config it was built
  # with, for the app's boot to check against the one the server reads (see
  # Hologram.WriteBatch.Body.validate_compiled_limit!/1). A compile with no runtime bundle has no
  # limit to record.
  defp maybe_write_max_write_batch_size_file(nil, _build_dir), do: :ok

  defp maybe_write_max_write_batch_size_file(_runtime_bundle_info, build_dir) do
    content = Integer.to_string(Hologram.max_write_batch_size())
    path = Path.join(build_dir, Reflection.max_write_batch_size_file_name())

    if File.read(path) != {:ok, content} do
      FileUtils.write_atomically!(path, content)
    end
  end

  # Mix compiles a dep in the :prod env whatever the app's env is, so Hologram can't record its own
  # build env when it is compiled: only the app's compile, which runs this task, knows it.
  defp write_build_env_file(build_dir) do
    # credo:disable-for-next-line Credo.Check.Warning.MixEnv
    build_env = Atom.to_string(Mix.env())
    path = Path.join(build_dir, Reflection.build_env_file_name())

    if File.read(path) != {:ok, build_env} do
      File.mkdir_p!(build_dir)
      File.write!(path, build_env)
    end
  end
end
