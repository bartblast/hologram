defmodule Hologram.CompilerTest do
  use Hologram.Test.BasicCase, async: false
  use Hologram.DB

  import Hologram.Compiler

  import Hologram.Test.BytecodeRunner,
    only: [compile_erlang: 1, import_url: 1, run_beam: 2, run_js: 4]

  require Hologram.NativeRecord

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.LibraryIR
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.ServerOnly
  alias Hologram.Migration.History
  alias Hologram.NativeRecord
  alias Hologram.Policy
  alias Hologram.Query
  alias Hologram.Query.Placeholder
  alias Hologram.Reflection
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Frame

  alias Hologram.Test.EctoRepo
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1, as: FallbackProtocol
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module45, as: CallGraphModule45
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module46, as: CallGraphModule46
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module47, as: CallGraphModule47
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module50, as: CallGraphModule50
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity1, as: ImplEntity1
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity10, as: ImplEntity10
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity11, as: ImplEntity11
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity12, as: ImplEntity12
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity13, as: ImplEntity13
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity14, as: ImplEntity14
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity15, as: ImplEntity15
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity2, as: ImplEntity2
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity3, as: ImplEntity3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity4, as: ImplEntity4
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity5, as: ImplEntity5
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity6, as: ImplEntity6
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity8, as: ImplEntity8
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity9, as: ImplEntity9
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page1, as: ImplPage1
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page2, as: ImplPage2
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page3, as: ImplPage3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page4, as: ImplPage4
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page5, as: ImplPage5
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page7, as: ImplPage7
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page8, as: ImplPage8
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page9, as: ImplPage9
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Protocol, as: ImplProtocol
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Protocol2, as: ImplProtocol2
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Struct1, as: ImplStruct1
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Struct2, as: ImplStruct2
  alias Hologram.Test.Fixtures.Compiler.Module50, as: StructLiterals
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module1, as: QueryChainsModule1
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module11, as: QueryChainsModule11
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module12, as: QueryChainsModule12
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module13, as: QueryChainsModule13
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module14, as: QueryChainsModule14
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module15, as: QueryChainsModule15
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module6, as: QueryChainsModule6
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module7, as: QueryChainsModule7
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module8, as: QueryChainsModule8
  alias Hologram.Test.Fixtures.Component.Module37, as: OtherContextComponent
  alias Hologram.Test.Fixtures.Entity.Derived.Module2, as: DerivedModule2
  alias Hologram.Test.Fixtures.Entity.Module1, as: Entity1
  alias Hologram.Test.Fixtures.Entity.Module10, as: Entity10
  alias Hologram.Test.Fixtures.Entity.Module12, as: Entity12
  alias Hologram.Test.Fixtures.Entity.Module13, as: Entity13
  alias Hologram.Test.Fixtures.Entity.Module14, as: UserEntity
  alias Hologram.Test.Fixtures.Entity.Module15, as: Entity15
  alias Hologram.Test.Fixtures.Entity.Module16, as: Entity16
  alias Hologram.Test.Fixtures.Entity.Module17, as: Entity17
  alias Hologram.Test.Fixtures.Entity.Module19, as: Entity19
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2
  alias Hologram.Test.Fixtures.Entity.Module26, as: Entity26
  alias Hologram.Test.Fixtures.Entity.Module29, as: Entity29
  alias Hologram.Test.Fixtures.Entity.Module3, as: Entity3
  alias Hologram.Test.Fixtures.Entity.Module32, as: Entity32
  alias Hologram.Test.Fixtures.Entity.Module33, as: Entity33
  alias Hologram.Test.Fixtures.Entity.Module34, as: Entity34
  alias Hologram.Test.Fixtures.Entity.Module35, as: Entity35
  alias Hologram.Test.Fixtures.Entity.Module37, as: Entity37
  alias Hologram.Test.Fixtures.Entity.Module38, as: Entity38
  alias Hologram.Test.Fixtures.Entity.Module39, as: Entity39
  alias Hologram.Test.Fixtures.Entity.Module4, as: Entity4
  alias Hologram.Test.Fixtures.Entity.Module40, as: Entity40
  alias Hologram.Test.Fixtures.Entity.Module41, as: Entity41
  alias Hologram.Test.Fixtures.Entity.Module42, as: Entity42
  alias Hologram.Test.Fixtures.Entity.Module43, as: Entity43
  alias Hologram.Test.Fixtures.Entity.Module44, as: Entity44
  alias Hologram.Test.Fixtures.Entity.Module45, as: Entity45
  alias Hologram.Test.Fixtures.Entity.Module46, as: Entity46
  alias Hologram.Test.Fixtures.Entity.Module47, as: Entity47
  alias Hologram.Test.Fixtures.Entity.Module48, as: Entity48
  alias Hologram.Test.Fixtures.Entity.Module50, as: Entity50
  alias Hologram.Test.Fixtures.Entity.Module51, as: Entity51
  alias Hologram.Test.Fixtures.Entity.Module52, as: Entity52
  alias Hologram.Test.Fixtures.Entity.Module53, as: Entity53
  alias Hologram.Test.Fixtures.Entity.Module59, as: Entity59
  alias Hologram.Test.Fixtures.Entity.Module62, as: Entity62
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Job.Module5, as: JobModule5
  alias Hologram.Test.Fixtures.Page.Module10, as: PageModule10
  alias Hologram.Test.Fixtures.Page.Module11, as: PageModule11
  alias Hologram.Test.Fixtures.Page.Module13, as: PageModule13
  alias Hologram.Test.Fixtures.Page.Module18, as: PageModule18
  alias Hologram.Test.Fixtures.Page.Module19, as: PageModule19
  alias Hologram.Test.Fixtures.Page.Module21, as: PageModule21
  alias Hologram.Test.Fixtures.Page.Module24, as: PageModule24
  alias Hologram.Test.Fixtures.Page.Module25, as: PageModule25
  alias Hologram.Test.Fixtures.Page.Module7, as: PageModule7
  alias Hologram.Test.Fixtures.Policy.Module1, as: PolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module12, as: PathPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module17, as: ProjectPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module18, as: MemberPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module19, as: LabelPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module2, as: ParentPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module20, as: TaskPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module24, as: ShelfPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module36, as: NamedChannel
  alias Hologram.Test.Fixtures.Policy.Module38, as: LimitedChannel
  alias Hologram.Test.Fixtures.Policy.Module42, as: OwnerPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module43, as: VaultPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module44, as: CratePolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module45, as: ParcelPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module5, as: DelegationPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module58, as: ChangedProject
  alias Hologram.Test.Fixtures.Policy.Module59, as: ChangedTask
  alias Hologram.Test.Fixtures.Policy.Module6, as: DisjunctionPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module61, as: ExactOnlyTask
  alias Hologram.Test.Fixtures.Policy.Module62, as: ExactOnlyProject
  alias Hologram.Test.Fixtures.Policy.Module63, as: ExactOnlyMember
  alias Hologram.Test.Fixtures.Policy.Module7, as: AttributeComparisonPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Module8, as: TwoHopDelegationPolicyEntity
  alias Hologram.Test.Fixtures.Policy.Readers.Module18, as: ReadersReport
  alias Hologram.Test.Fixtures.Policy.Readers.Module22, as: ReadersTeam
  alias Hologram.Test.Fixtures.Policy.Readers.Module23, as: ReadersProject
  alias Hologram.Test.Fixtures.Policy.Readers.Module24, as: ReadersTask
  alias Hologram.Test.Fixtures.Policy.Readers.Module25, as: ReadersVault
  alias Hologram.Test.Fixtures.Policy.Readers.Module26, as: ReadersCrate
  alias Hologram.Test.Fixtures.Policy.Readers.Module27, as: ReadersShelf
  alias Hologram.Test.Fixtures.Policy.Readers.Module28, as: ReadersParcel
  alias Hologram.Test.Fixtures.Role.Module1, as: RoleModule1
  alias Hologram.Test.Fixtures.Role.Module2, as: RoleModule2
  alias Hologram.Test.Fixtures.Template.Renderer.Module138, as: SessionUserComponent
  alias Hologram.Test.Fixtures.Template.Renderer.Module205, as: SessionUserPage
  alias Hologram.Test.PolicyValues

  alias Hologram.Test.Fixtures.Compiler.Module1
  alias Hologram.Test.Fixtures.Compiler.Module11
  alias Hologram.Test.Fixtures.Compiler.Module12
  alias Hologram.Test.Fixtures.Compiler.Module13
  alias Hologram.Test.Fixtures.Compiler.Module14
  alias Hologram.Test.Fixtures.Compiler.Module15
  alias Hologram.Test.Fixtures.Compiler.Module17
  alias Hologram.Test.Fixtures.Compiler.Module18
  alias Hologram.Test.Fixtures.Compiler.Module19
  alias Hologram.Test.Fixtures.Compiler.Module2
  alias Hologram.Test.Fixtures.Compiler.Module21
  alias Hologram.Test.Fixtures.Compiler.Module22
  alias Hologram.Test.Fixtures.Compiler.Module23
  alias Hologram.Test.Fixtures.Compiler.Module24
  alias Hologram.Test.Fixtures.Compiler.Module25
  alias Hologram.Test.Fixtures.Compiler.Module26
  alias Hologram.Test.Fixtures.Compiler.Module27
  alias Hologram.Test.Fixtures.Compiler.Module28
  alias Hologram.Test.Fixtures.Compiler.Module29
  alias Hologram.Test.Fixtures.Compiler.Module3
  alias Hologram.Test.Fixtures.Compiler.Module30
  alias Hologram.Test.Fixtures.Compiler.Module31
  alias Hologram.Test.Fixtures.Compiler.Module32
  alias Hologram.Test.Fixtures.Compiler.Module34
  alias Hologram.Test.Fixtures.Compiler.Module35
  alias Hologram.Test.Fixtures.Compiler.Module36
  alias Hologram.Test.Fixtures.Compiler.Module37
  alias Hologram.Test.Fixtures.Compiler.Module38
  alias Hologram.Test.Fixtures.Compiler.Module39
  alias Hologram.Test.Fixtures.Compiler.Module4
  alias Hologram.Test.Fixtures.Compiler.Module40
  alias Hologram.Test.Fixtures.Compiler.Module41
  alias Hologram.Test.Fixtures.Compiler.Module42
  alias Hologram.Test.Fixtures.Compiler.Module43
  alias Hologram.Test.Fixtures.Compiler.Module44
  alias Hologram.Test.Fixtures.Compiler.Module45
  alias Hologram.Test.Fixtures.Compiler.Module46
  alias Hologram.Test.Fixtures.Compiler.Module47
  alias Hologram.Test.Fixtures.Compiler.Module48
  alias Hologram.Test.Fixtures.Compiler.Module49
  alias Hologram.Test.Fixtures.Compiler.Module51
  alias Hologram.Test.Fixtures.Compiler.Module52
  alias Hologram.Test.Fixtures.Compiler.Module9
  alias Hologram.Test.NodeRunner

  @root_dir Reflection.root_dir()
  @js_dir Path.join([@root_dir, "assets", "js"])
  @erlang_js_dir Path.join(@js_dir, "erlang")

  @fixtures_compiler_dir Path.join(@fixtures_dir, "compiler")

  # The hand-written runtime modules only the data layer reaches, by path under the js dir: the
  # import closure of data_layer.mjs minus the closure of the modules the runtime entry always
  # imports. A new data layer module belongs here.
  @data_layer_js_files [
    "batch.mjs",
    "batches.mjs",
    "calendar.mjs",
    "clock.mjs",
    "data_layer.mjs",
    "deltas.mjs",
    "drop_digest.mjs",
    "durability.mjs",
    "elixir/hologram/auth.mjs",
    "elixir/hologram/db.mjs",
    "elixir/hologram/entity.mjs",
    "elixir/hologram/job.mjs",
    "elixir/hologram/query/stage.mjs",
    "local_database.mjs",
    "model.mjs",
    "overlay.mjs",
    "query_check.mjs",
    "query_kernel.mjs",
    "query_spelling.mjs",
    "reload_notice.mjs",
    "replica.mjs",
    "sha1.mjs",
    "sort_key.mjs",
    "sync_stream.mjs",
    "tabs.mjs",
    "writes.mjs"
  ]

  @empty_sync_constants %{
    data_model_digest: "my_data_model_digest",
    entity_types: MapSet.new(),
    lazy_types: [],
    page_types: %{},
    policy_digest: nil,
    role_modules: [],
    synced_types: [],
    user_entity: nil
  }

  @tmp_dir Reflection.tmp_dir()

  @mfa_sets %{
    async_mfas: MapSet.new(),
    copy_mfas: MapSet.new(),
    pausable_mfas: MapSet.new(),
    server_only_mfas: MapSet.new(CallGraph.server_only_mfas())
  }

  # The client's model a build bakes for the given entity types, as the client reads it.
  defp baked_model(entity_types) do
    sync_constants = %{
      @empty_sync_constants
      | entity_types: MapSet.new(entity_types)
    }

    [_statement, model] =
      Regex.run(~r/model: (\{.*\}), policyDigest/, build_sync_constants_js(sync_constants))

    Jason.decode!(model)
  end

  # What build_chunk_reach!/4 returns for a page that calls a protocol, with the graph and the IR PLT
  # it filled.
  defp build_protocol_chunk_reach(module_info_plt) do
    page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
    protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

    call_graph =
      CallGraph.start(
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: module_info_plt
      )

    ir_plt = build_missing_ir!(PLT.start(), [page, protocol])
    build_graph_modules!(call_graph, ir_plt, [page, protocol])

    # The page's client code calls the protocol, and no code names the struct it is implemented for.
    CallGraph.add_edge(call_graph, {page, :action, 3}, {protocol, :my_fun, 1})

    %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      result: build_chunk_reach!(call_graph, ir_plt, [page], [])
    }
  end

  # Bundles an entry file that runs the given JavaScript, in a tmp dir of the given name, with a
  # js dir of its own, and returns the inputs the bundle recorded. Each file written through
  # write_js_input/3 gets an mtime in the past, so that none counts as written during the bundling.
  defp bundle_js_inputs(test_subdir, entry_js) do
    test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", test_subdir])

    opts = [
      esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
      js_dir: Path.join(test_tmp_dir, "hologram_js"),
      static_dir: Path.join(test_tmp_dir, "static"),
      tmp_dir: Path.join(test_tmp_dir, "tmp")
    ]

    File.mkdir_p!(opts[:static_dir])
    File.mkdir_p!(opts[:tmp_dir])

    entry_file_path = Path.join(opts[:tmp_dir], "MyPage.entry.js")
    File.write!(entry_file_path, entry_js)

    %{js_inputs: js_inputs} = bundle(MyPage, entry_file_path, "page", opts)

    js_inputs
  end

  # The options to bundle with in a tmp dir of the given name, which is left empty but for its
  # static dir. The tmp dir is relative to the working dir, so that an entry file in it takes the
  # same share of the command line esbuild is started with on every machine.
  defp bundling_opts(test_subdir) do
    tmp_dir = Path.join(["tmp", "tests", "compiler", test_subdir])

    opts = [
      esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
      static_dir: Path.join(tmp_dir, "static"),
      tmp_dir: tmp_dir
    ]

    clean_dir(tmp_dir)
    File.mkdir!(opts[:static_dir])

    opts
  end

  defp decoded_rules(entity_types) do
    entity_types
    |> render_rules()
    |> Jason.decode!()
  end

  # What the data layer folds its outputs from, for the given pages, derived the way the compile task
  # derives it: each page's reach on the given graph folded into what the data layer keeps.
  defp derive_kept_reach(pages, call_graph, module_info_plt, permission_checking_pages) do
    pages
    |> list_reach_by_page(call_graph)
    |> build_kept_page_reach(permission_checking_pages, module_info_plt, PLT.start())
  end

  # What the data layer keeps of the given pages with the implementations they can dispatch to, as
  # the compile task derives it: listed on the graph without the manually ported functions, with
  # the permission checks asked of the unsplit one.
  defp derive_impl_reach(pages, call_graph, module_info_plt) do
    listed_reach = list_reach_by_page(pages, without_ported_mfas(call_graph), impls?: true)
    checking_pages = pages_checking_permissions(listed_reach, call_graph)

    build_kept_page_reach(listed_reach, checking_pages, module_info_plt, PLT.start())
  end

  defp derive_sync_constants(pages, call_graph, module_info_plt, permission_checking_pages) do
    reach_by_page =
      derive_kept_reach(pages, call_graph, module_info_plt, permission_checking_pages)

    build_sync_constants(reach_by_page, module_info_plt, [])
  end

  # The struct types the JavaScript sources build, as {file, type} with the type as the source spells
  # it, a string literal or a variable: the first arg of the functions that build or raise a struct,
  # and the type in a __struct__ pair written out. It doesn't see a call without a dot before the
  # function's name, or a struct put together in another way.
  defp list_built_struct_types do
    call_regex =
      ~r/\.#?(?:struct|errorStruct|exceptionStruct|raiseError|raiseFieldBearingError)\(\s*("[^"]*"(?=\s*[,)])|[^,)]+)/

    pair_regex =
      ~r/\[\s*Type\.atom\("__struct__"\),\s*(?:Type\.alias\(\s*([^)]+?)\s*\)|([^\]]+?)),?\s*\]/

    @js_dir
    |> Path.join("**/*.mjs")
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      source = File.read!(path)

      for regex <- [call_regex, pair_regex],
          [_match | captures] <- Regex.scan(regex, source) do
        {Path.relative_to(path, @js_dir), List.last(captures)}
      end
    end)
    |> Enum.sort()
  end

  # Names the pages checking permissions as the compile task does, with the reach through protocol
  # implementations listed.
  defp list_checking_pages(page_modules, call_graph) do
    page_modules
    |> list_reach_by_page(without_ported_mfas(call_graph), impls?: true)
    |> pages_checking_permissions(call_graph)
  end

  # What the data layer keeps of one page whose client code names only the given modules and
  # reaches no component, checking permissions on the client or not.
  defp mentioning_reach(modules, checks_permissions?, reads_session_user? \\ false, atoms \\ []) do
    %{
      PageModule18 => %{
        atoms: MapSet.new(atoms),
        checks_permissions?: checks_permissions?,
        impl_modules: MapSet.new(),
        modules: MapSet.new(modules),
        query_chains: [],
        reads_session_user?: reads_session_user?
      }
    }
  end

  # The field names of the struct types the given script registers, by type.
  defp registered_struct_fields(js) do
    [[_statement, entries]] = Regex.scan(~r/ERTS\.registerStructFields\((\{.*?\})\);/, js)

    Jason.decode!(entries)
  end

  defp struct_fields(module) do
    [_first | _rest] = field_infos = module.__info__(:struct)

    Enum.map(field_infos, &Atom.to_string(&1.field))
  end

  # The stubs of the error functions that the given runtime script defines, as they're rendered.
  defp rendered_error_stubs(js) do
    [[_call, stubs]] = Regex.scan(~r/ErrorCode\.defineStubs\((.*)\);/, js)

    Jason.decode!(stubs)
  end

  # The names the given script registers as atoms.
  defp registered_atoms(js) do
    [[_call, names]] = Regex.scan(~r/Type\.registerAtoms\((.*)\);/, js)

    Jason.decode!(names)
  end

  # A copy of the graph as the bundles are derived from it.
  defp without_ported_mfas(call_graph) do
    call_graph
    |> CallGraph.clone()
    |> CallGraph.remove_manually_ported_mfas()
  end

  # A copy of the given module info PLT in which no entity type is the user entity type: a data model
  # with no grant store.
  defp without_user_entity(module_info_plt) do
    items =
      module_info_plt
      |> PLT.get_all()
      |> Enum.map(fn {module, info} -> {module, Map.put(info, :user_entity?, false)} end)

    PLT.start(items: items)
  end

  # The MFA sets the waiting graph of put_waiting_pages/2 goes with.
  defp waiting_mfa_sets(page_modules) do
    %{
      @mfa_sets
      | async_mfas: MapSet.new(page_modules, &{&1, :action, 3}),
        copy_mfas: MapSet.new(page_modules, &{&1, :helper, 1})
    }
  end

  # A copy of the given module info PLT in which the given entity type is the user entity type and
  # no other is.
  defp with_user_entity(module_info_plt, user_entity) do
    items =
      module_info_plt
      |> PLT.get_all()
      |> Enum.map(fn {module, info} ->
        {module, Map.put(info, :user_entity?, module == user_entity)}
      end)

    PLT.start(items: items)
  end

  # The graph build_reach!/2 grows from the page, whose template calls the given function.
  defp grow_page_graph(page, callee, module_info_plt) do
    call_graph =
      CallGraph.start(
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: page_module_info_plt(module_info_plt, page)
      )

    ir_plt = build_missing_ir!(PLT.start(), [page])

    page_info = CompiledErlang.info(page, @erlang_js_dir)
    CallGraph.build_beam_module(call_graph, page, page_info, PLT.get!(ir_plt, page))
    CallGraph.add_edge(call_graph, {page, :template, 0}, callee)

    build_reach!(call_graph, ir_plt)

    call_graph
  end

  # A copy of the module info PLT in which the page is the only one a walk of the graph starts from,
  # and no module is a broadcast caller.
  defp page_module_info_plt(module_info_plt, page) do
    module_info_plt
    |> PLT.clone()
    |> keep_walk_entries([page])
  end

  # What every page of the test build reaches on the given graph, as the compile task lists it for
  # the data layer.
  defp page_reach(call_graph) do
    list_reach_by_page(Reflection.list_pages(), call_graph)
  end

  # Runs the function and returns its result with the number of times esbuild was run.
  defp count_esbuild_runs(fun) do
    mfa = {SystemUtils, :cmd_cross_platform, 3}

    # A call count is kept only for a module that is loaded when the counting starts.
    Code.ensure_loaded!(SystemUtils)
    :erlang.trace_pattern(mfa, true, [:call_count])

    try do
      result = fun.()
      {:call_count, count} = :erlang.trace_info(mfa, :call_count)

      {result, count}
    after
      :erlang.trace_pattern(mfa, false, [:call_count])
    end
  end

  # Runs the function with call counts on the one-argument protocol, protocol implementation and
  # JS import checks, which consult a module's code path, and returns its result with the number
  # of such checks.
  defp count_module_self_checks(fun) do
    mfas = [
      {Reflection, :protocol?, 1},
      {Reflection, :protocol_implementation, 1},
      {Reflection, :js_imports?, 1}
    ]

    Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

    try do
      result = fun.()

      count =
        mfas
        |> Enum.map(fn mfa ->
          {:call_count, count} = :erlang.trace_info(mfa, :call_count)
          count
        end)
        |> Enum.sum()

      {result, count}
    after
      Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
    end
  end

  # Writes the given number of chunk entry files, each with a content of its own, into the tmp dir
  # of the given options, and returns them as bundle_chunks/2 takes them: the entry names are
  # "00000001", "00000002" and so on.
  defp create_chunk_entries(count, opts) do
    Enum.map(1..count, fn index ->
      entry_name =
        index
        |> Integer.to_string()
        |> String.pad_leading(8, "0")

      entry_file_path = Path.join(opts[:tmp_dir], "chunk-#{entry_name}.entry.js")
      File.write!(entry_file_path, "export const myVar = #{index};\n")

      {entry_name, entry_file_path}
    end)
  end

  # The clause of the given module's one function of the given name, of one clause.
  defp function_clause_ir(module_def, name) do
    [clause] =
      for %IR.FunctionDefinition{name: ^name, clause: clause} <- module_def.body.expressions,
          do: clause

    clause
  end

  defp list_sorted_files(dir) do
    dir
    |> File.ls!()
    |> Enum.sort()
  end

  # Reproduces what the compile Phoenix's reloader runs leaves behind: the protocol loaded from its
  # own beam while its consolidated beam is back on the code path. With `off_code_path: true` the
  # consolidated dir stays off the code path, as it is during mix compile until Mix puts it there.
  # Returns the own beam path and the consolidated one, and restores the consolidated dir and module
  # when the test exits.
  defp load_protocol_from_own_beam(protocol, opts \\ []) do
    consolidated_beam_path = :code.which(protocol)

    # The test build consolidates protocols.
    assert :string.find(consolidated_beam_path, ~c"/consolidated/") != :nomatch

    consolidated_dir = Path.dirname(consolidated_beam_path)

    own_beam_path =
      :hologram
      |> :code.lib_dir()
      |> Path.join("ebin/#{protocol}.beam")
      |> String.to_charlist()

    :code.purge(protocol)
    :code.delete(protocol)
    Code.delete_path(consolidated_dir)
    {:module, ^protocol} = Code.ensure_loaded(protocol)

    unless opts[:off_code_path] do
      Code.prepend_path(consolidated_dir)
    end

    on_exit(fn ->
      Code.prepend_path(consolidated_dir)
      :code.purge(protocol)
      :code.delete(protocol)
      {:module, ^protocol} = Code.ensure_loaded(protocol)
    end)

    assert :code.which(protocol) == own_beam_path

    {own_beam_path, consolidated_beam_path}
  end

  # validate_prop_usages/2 walks a module's template/0, so hand-built DOM IR has to be wrapped the way
  # a compiled module carries it. Built by hand rather than taken from a fixture module, because a
  # fixture with a deliberately invalid usage would fail the compile.hologram Mix task tests.
  defp module_ir_with_template(dom_ir) do
    # The module field is left unset - the message names the module validate_prop_usages/2 was given,
    # not the one recorded in the IR.
    %IR.ModuleDefinition{
      body: %IR.Block{
        expressions: [
          %IR.FunctionDefinition{
            name: :template,
            arity: 0,
            visibility: :public,
            clause: %IR.FunctionClause{
              params: [],
              guards: [],
              body: %IR.Block{expressions: [dom_ir]}
            }
          }
        ]
      }
    }
  end

  # A dynamic call gate that opens no reflection function of its own.
  defp closed_gate do
    %{
      ir_plt: PLT.start(),
      pausable_execution?: false,
      runtime: %{
        exposed: %{},
        indirect_calls: [],
        open: MapSet.new(),
        page_callers: %{}
      }
    }
  end

  # The MFAs of each page, as the page entry files are created from them.
  defp list_page_mfa_lists(page_modules, call_graph, opts \\ []) do
    page_modules
    |> list_bundle_reach_by_page(call_graph, opts)
    |> Enum.map(fn {page_module, reach} -> {page_module, reach.mfas} end)
  end

  # Keeps the MFA list and the state of each page as a build with the given gate leaves them.
  defp put_gated_pages(page_modules, call_graph, gate, pages_plt, page_mfas_plt) do
    page_modules
    |> list_bundle_reach_by_page(call_graph, gate: gate)
    |> Enum.each(fn {page_module, reach} ->
      PLT.put(page_mfas_plt, page_module, reach.mfas)

      update_page_state(pages_plt, page_module, %{component_modules: reach.component_modules})
    end)
  end

  # Records an action that waits and the given reached copies in the kept state of each page, and
  # returns a waiting graph where each action reaches a helper of its page.
  defp put_waiting_pages(pages_plt, reached_copies_by_page) do
    Enum.each(reached_copies_by_page, fn {page_module, reached_copies} ->
      page_state = PLT.get!(pages_plt, page_module)

      PLT.put(pages_plt, page_module, %{
        page_state
        | reached_copies: reached_copies,
          waiting_mfas: [{page_module, :action, 3}]
      })
    end)

    edges =
      Enum.map(reached_copies_by_page, fn {page_module, _reached_copies} ->
        {{page_module, :action, 3}, {page_module, :helper, 1}}
      end)

    Digraph.add_edges(Digraph.new(), edges)
  end

  # The runtime's MFAs without the ones of modules that declare JS imports: the test build's runtime
  # carries a component that does (see Mix.Tasks.Compile.HologramTest), which a test that sets out
  # the imports itself leaves out.
  defp reject_js_import_mfas(mfas) do
    Enum.reject(mfas, fn {module, _function, _arity} -> Reflection.js_imports?(module) end)
  end

  # Bundles the given script and returns the names of the files in the bundle whose paths have the
  # given text, sorted. The script's entry file has to be the only other one: the runtime's classes
  # come from the runtime.
  defp script_bundle_sources(js, own_path_text, opts) do
    entry_file_path = Path.join(opts[:tmp_dir], "chunk-00000001.entry.js")
    File.write!(entry_file_path, js)

    [%{static_source_map_path: source_map_path}] =
      bundle_chunks([{"00000001", entry_file_path}], opts)

    {own_sources, other_sources} =
      source_map_path
      |> File.read!()
      |> Jason.decode!()
      |> Map.fetch!("sources")
      |> Enum.split_with(&String.contains?(&1, own_path_text))

    assert Enum.map(other_sources, &Path.basename/1) == [Path.basename(entry_file_path)]

    own_sources
    |> Enum.map(&Path.basename/1)
    |> Enum.sort()
  end

  # Runs the given script in node, which has no document, like a web worker, and returns the value
  # of the given expression after it.
  defp run_without_document(js, result_js, tmp_dir) do
    script_path = Path.join(tmp_dir, "script.mjs")
    File.write!(script_path, "#{js}\nconsole.log(JSON.stringify(#{result_js}));\n")

    {output, status} = NodeRunner.run([script_path], tmp_dir, "running the script", 30_000)
    assert status == 0, output

    Jason.decode!(output)
  end

  # A copy of Hologram's JavaScript sources, so that a test can edit them.
  defp setup_bundle_inputs_test(test_subdir) do
    on_exit(fn ->
      Application.delete_env(:hologram, :client_stacktraces)
      Application.delete_env(:hologram, :pausable_execution)
      Application.delete_env(:hologram, :share_page_code)
    end)

    test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", test_subdir])
    js_dir = Path.join(test_tmp_dir, "js")

    clean_dir(test_tmp_dir)
    File.cp_r!(@js_dir, js_dir)

    [opts: [js_dir: js_dir]]
  end

  # A graph of two actions that wait and the helpers they reach, with the MFA sets it goes with.
  defp setup_waiting_graph(_context) do
    waiting_graph =
      Digraph.add_edges(Digraph.new(), [
        {{Module1, :action, 3}, {Module2, :helper, 1}},
        {{Module2, :helper, 1}, {Module3, :mapper, 2}},
        {{Module4, :action, 3}, {Module5, :helper, 1}}
      ])

    mfa_sets = %{
      @mfa_sets
      | async_mfas: MapSet.new([{Module1, :action, 3}, {Module4, :action, 3}]),
        copy_mfas:
          MapSet.new([{Module2, :helper, 1}, {Module3, :mapper, 2}, {Module5, :helper, 1}])
    }

    [mfa_sets: mfa_sets, waiting_graph: waiting_graph]
  end

  # A module info PLT holding Module1, Module2, Module3 and Hologram.JS, the module of the manually
  # ported MFAs, so that the modules outside it are the ones a lister leaves out.
  defp small_module_info_plt do
    info = %{digest: 1, mtime: 1, size: 1}

    PLT.start()
    |> PLT.put(Module1, info)
    |> PLT.put(Module2, info)
    |> PLT.put(Module3, info)
    |> PLT.put(Hologram.JS, info)
  end

  # The compiled Erlang modules in the given script, each as the JS of its IIFE, in order.
  defp erlang_iifes(js) do
    ~r/^\(\(\) => \{$.*?^\}\)\(\);$/ms
    |> Regex.scan(js)
    |> List.flatten()
  end

  # The compiled code of the given module in the script, from its module name constant to the end of
  # its IIFE, or an empty string when the script doesn't hold the module.
  defp compiled_module_js(js, module) do
    ~r/^const m = "#{Regex.escape("#{module}")}";$.*?^\}\)\(\);$/ms
    |> Regex.run(js)
    |> List.wrap()
    |> Enum.join()
  end

  # The plain functions of the given Erlang module that the script defines, sorted.
  defp defined_erlang_functions(js, module),
    do: functions_defined_with(js, "defineErlangFunction", module)

  # The pausable functions of the given Erlang module that the script defines, sorted.
  defp defined_pausable_functions(js, module),
    do: functions_defined_with(js, "definePausableFunction", module)

  defp functions_defined_with(js, define, module) do
    ~r/\$Interpreter_#{define}\(m, "([^"]+)", (\d+),/
    |> Regex.scan(compiled_module_js(js, module), capture: :all_but_first)
    |> Enum.map(&Enum.join(&1, "/"))
    |> Enum.sort()
  end

  # An info PLT of the given modules, for rendering them from their BEAM files.
  defp erlang_info_plt(modules) do
    consolidated_beams = CompiledErlang.consolidated_beams(modules)

    infos =
      Enum.map(modules, &{&1, CompiledErlang.info(&1, @erlang_js_dir, consolidated_beams)})

    PLT.put(PLT.start(), infos)
  end

  # The atoms anywhere in the given term that are named like implementations of the given protocol.
  defp impl_atoms(term, protocol) when is_atom(term) do
    name = Atom.to_string(term)

    if String.starts_with?(name, "#{protocol}.") do
      MapSet.new([term])
    else
      MapSet.new()
    end
  end

  defp impl_atoms([head | tail], protocol) do
    head_impls = impl_atoms(head, protocol)
    tail_impls = impl_atoms(tail, protocol)

    MapSet.union(head_impls, tail_impls)
  end

  defp impl_atoms(term, protocol) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> impl_atoms(protocol)
  end

  defp impl_atoms(term, protocol) when is_map(term) do
    term
    |> Map.to_list()
    |> impl_atoms(protocol)
  end

  defp impl_atoms(_term, _protocol), do: MapSet.new()

  # The given term as a sync frame carries it, decoded.
  defp serialized(term) do
    term
    |> Serializer.serialize!()
    |> Jason.decode!()
  end

  # A module info PLT recording the given modules as calling a query stage.
  defp stage_callers_plt(modules) do
    Enum.reduce(modules, PLT.start(), &PLT.put(&2, &1, %{digest: 1, query_stages?: true}))
  end

  # An entry without the members whose terms the runtime script and a sync frame spell differently.
  defp without_terms(entry) do
    Map.drop(entry, ["constraints", "defaults"])
  end

  # The vertices the walk that grows the graph reached, in client code and in server code.
  defp reached_vertices(call_graph) do
    Agent.get(call_graph.pid, &MapSet.union(&1.reach.reached_vertices, &1.reach.server_vertices))
  end

  defp update_page_state(pages_plt, page_module, changes) do
    page_state = PLT.get!(pages_plt, page_module)
    PLT.put(pages_plt, page_module, Map.merge(page_state, changes))
  end

  # Like write_erlang_module/3, for the source of an Elixir module. Code compiled inside the test run
  # carries no debug info unless asked for, and the defaults of server-only attributes can't be hidden
  # in a module without it.
  defp write_elixir_module(source, module, dir) do
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    [{^module, binary}] =
      try do
        Code.compile_string(source)
      after
        Code.put_compiler_option(:debug_info, debug_info?)
      end

    # Compiling loads the module too, and only one older version of a module can stay loaded.
    :code.delete(module)
    :code.purge(module)

    write_beam(binary, module, dir)
  end

  # Like write_elixir_module/3, for a module with one function, compiled without debug info.
  defp write_elixir_module_without_debug_info(module, dir) do
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, false)

    [{^module, binary}] =
      try do
        Code.compile_string("defmodule #{inspect(module)}, do: def(run, do: :ok)")
      after
        Code.put_compiler_option(:debug_info, debug_info?)
      end

    :code.delete(module)
    :code.purge(module)

    write_beam(binary, module, dir)
  end

  # Compiles the Erlang module's source to a BEAM file in the dir, puts the dir on the code path and
  # loads the module. Each test uses a module name of its own, since the whole VM shares them.
  defp write_erlang_module(source, module, dir) do
    source
    |> compile_erlang()
    |> write_beam(module, dir)
  end

  defp write_beam(binary, module, dir) do
    dir
    |> Path.join("#{module}.beam")
    |> File.write!(binary)

    path = String.to_charlist(dir)
    true = :code.add_patha(path)
    {:module, ^module} = :code.load_file(module)

    on_exit(fn ->
      :code.del_path(path)
      :code.delete(module)
      :code.purge(module)
    end)
  end

  defp write_js_input(test_tmp_dir, relative_path, content) do
    path = Path.join(test_tmp_dir, relative_path)

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, content)
    File.touch!(path, System.os_time(:second) - 10)

    path
  end

  setup_all do
    ir_plt = build_ir_plt()

    module_info_plt = build_module_info_plt!(PLT.start(), nil)
    call_graph = build_project_call_graph(ir_plt, module_info_plt)

    derived_definitions =
      Reflection.list_entities()
      |> resolve_derived_definitions(ir_plt)
      |> Map.fetch!(:definitions)

    # The rules the sync constants are derived from read these definitions, so they are put where
    # the compile puts them before it derives the constants.
    Derived.put_definitions(derived_definitions)

    page_modules = Reflection.list_pages()

    # Derived once for all the tests that only read them, since deriving them for every page is slow.
    sync_constants =
      derive_sync_constants(page_modules, call_graph, module_info_plt, [])

    runtime_mfas = CallGraph.list_runtime_mfas(call_graph)

    # The graphs and the lists below are built once too, for the tests that only read them. A test
    # that changes a graph clones it first.
    call_graph_without_runtime_mfas =
      call_graph
      |> CallGraph.clone()
      |> CallGraph.remove_runtime_mfas!(runtime_mfas)

    # Without the ported MFAs too, like the graph a build lists its pages on. With them, a page
    # reaches the code its ports stand for, thousands of functions no build renders.
    call_graph_without_ported_mfas =
      call_graph
      |> CallGraph.clone()
      |> CallGraph.remove_manually_ported_mfas()
      |> CallGraph.remove_runtime_mfas!(runtime_mfas)

    reach_by_page_with_ported =
      list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)

    [
      bundle_call_graph: build_bundle_call_graph!(ir_plt),
      call_graph: call_graph,
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      chunk_reach: build_protocol_chunk_reach(module_info_plt),
      component_modules_by_page:
        Map.new(reach_by_page_with_ported, fn {page_module, reach} ->
          {page_module, reach.component_modules}
        end),
      derived_definitions: derived_definitions,
      erlang_info_plt: call_graph.erlang_info_plt,
      ir_plt: ir_plt,
      mfas_by_page_with_ported:
        Enum.map(reach_by_page_with_ported, fn {page_module, reach} ->
          {page_module, reach.mfas}
        end),
      mfas_by_page_without_ported:
        list_page_mfa_lists(page_modules, call_graph_without_ported_mfas),
      module_info_plt: module_info_plt,
      page_modules: page_modules,
      runtime_mfas: runtime_mfas,
      sync_constants: sync_constants
    ]
  end

  describe "aggregate_js_imports/4" do
    test "empty MFAs list", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      assert aggregate_js_imports([], ir_plt, module_info_plt) == %{imports: [], bindings: %{}}
    end

    test "filters out Erlang modules", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      mfas = [{:erlang, :+, 2}, {:maps, :get, 2}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{imports: [], bindings: %{}}
    end

    test "no modules have JS imports", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      mfas = [{Enum, :map, 2}, {Kernel, :+, 2}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{imports: [], bindings: %{}}
    end

    test "skips modules that use Hologram.JS but have no imports", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module13, :func, 0}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{imports: [], bindings: %{}}
    end

    test "single module with imports", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      mfas = [{Module12, :func, 0}, {Enum, :map, 2}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{
               imports: [
                 %{from: "chart.js", export: "Chart", alias: "$1"},
                 %{from: "chart.js", export: "helpers", alias: "$2"}
               ],
               bindings: %{
                 Module12 => %{
                   "MyChart" => "$1",
                   "helpers" => "$2"
                 }
               }
             }
    end

    test "multiple modules with imports from different sources", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module12, :func, 0}, {Module17, :func, 0}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{
               imports: [
                 %{from: "chart.js", export: "Chart", alias: "$1"},
                 %{from: "chart.js", export: "helpers", alias: "$2"},
                 %{from: "utils.js", export: "formatDate", alias: "$3"}
               ],
               bindings: %{
                 Module12 => %{
                   "MyChart" => "$1",
                   "helpers" => "$2"
                 },
                 Module17 => %{
                   "myFormatDate" => "$3"
                 }
               }
             }
    end

    test "deduplicates modules when multiple MFAs reference the same module", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module12, :func_a, 0}, {Module12, :func_b, 1}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{
               imports: [
                 %{from: "chart.js", export: "Chart", alias: "$1"},
                 %{from: "chart.js", export: "helpers", alias: "$2"}
               ],
               bindings: %{
                 Module12 => %{
                   "MyChart" => "$1",
                   "helpers" => "$2"
                 }
               }
             }
    end

    test "deduplicates imports when multiple modules import the same export", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module14, :func, 0}, {Module15, :func, 0}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt) == %{
               imports: [
                 %{from: "chart.js", export: "Chart", alias: "$1"}
               ],
               bindings: %{
                 Module14 => %{
                   "Chart" => "$1"
                 },
                 Module15 => %{
                   "MyChart" => "$1"
                 }
               }
             }
    end

    test "skips excluded modules", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      mfas = [{Module14, :func, 0}, {Module15, :func, 0}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt, MapSet.new([Module14])) == %{
               imports: [
                 %{from: "chart.js", export: "Chart", alias: "$1"}
               ],
               bindings: %{
                 Module15 => %{
                   "MyChart" => "$1"
                 }
               }
             }
    end

    test "skips the imports of a module that is excluded", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module12, :func, 0}]

      assert aggregate_js_imports(mfas, ir_plt, module_info_plt, MapSet.new([Module12])) == %{
               imports: [],
               bindings: %{}
             }
    end

    test "a nil module info PLT asks every module", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module12, :func, 0}, {Enum, :map, 2}]

      assert aggregate_js_imports(mfas, ir_plt, nil) ==
               aggregate_js_imports(mfas, ir_plt, module_info_plt)
    end
  end

  describe "app_versions_changed?/2" do
    setup do
      [diff: %{added_modules: [], removed_modules: [], edited_modules: []}]
    end

    test "an added module", %{diff: diff} do
      assert app_versions_changed?(%{diff | added_modules: [Module1]}, :hologram)
    end

    test "an edited module of another application", %{diff: diff} do
      assert app_versions_changed?(%{diff | edited_modules: [Enum]}, :hologram)
    end

    test "an edited module of no application", %{diff: diff} do
      assert app_versions_changed?(%{diff | edited_modules: [:no_such_module]}, :hologram)
    end

    test "an empty diff", %{diff: diff} do
      refute app_versions_changed?(diff, :hologram)
    end

    test "a removed module", %{diff: diff} do
      assert app_versions_changed?(%{diff | removed_modules: [Module1]}, :hologram)
    end

    test "edited modules of the project's application only", %{diff: diff} do
      refute app_versions_changed?(%{diff | edited_modules: [Compiler, Reflection]}, :hologram)
    end
  end

  describe "build_app_versions/1" do
    test "names the applications of the modules the graph holds" do
      call_graph =
        CallGraph.start()
        |> CallGraph.add_vertex(Enum)
        |> CallGraph.add_vertex({:lists, :reverse, 1})

      assert build_app_versions(call_graph) == [
               elixir: to_string(Application.spec(:elixir, :vsn)),
               stdlib: to_string(Application.spec(:stdlib, :vsn))
             ]
    end

    test "names the application of the function a dynamic call was found in" do
      site = {:dynamic_call, {Enum, :map, 2}, :__struct__, 0, :open}
      call_graph = CallGraph.add_vertex(CallGraph.start(), site)

      assert build_app_versions(call_graph) == [
               elixir: to_string(Application.spec(:elixir, :vsn))
             ]
    end

    test "leaves out a module of no loaded application" do
      call_graph =
        CallGraph.start()
        |> CallGraph.add_vertex(Aaa.Bbb)
        |> CallGraph.add_vertex(Enum)

      assert build_app_versions(call_graph) == [
               elixir: to_string(Application.spec(:elixir, :vsn))
             ]
    end
  end

  describe "build_page_js/4" do
    setup %{
      call_graph: call_graph,
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas
    } do
      [
        analyses: PLT.start(),
        graph: CallGraph.get_graph(call_graph_without_runtime_mfas),
        module_info_plt: CallGraph.module_info_plt(call_graph)
      ]
    end

    test "raises without the Erlang infos", %{ir_plt: ir_plt} do
      assert_raise KeyError, ~r/key :erlang_info_plt not found/, fn ->
        build_page_js([], ir_plt, @mfa_sets, js_dir: @js_dir)
      end
    end

    test "has both Erlang and Elixir function defs", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module24,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      assert result =~ "globalThis.Hologram.pendingScripts.push({"
      assert "template/0" in defined_erlang_functions(result, Module24)
      assert result =~ "Interpreter.defineErlangFunction("
    end

    test "has only Elixir defs", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module25,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      assert result =~ "globalThis.Hologram.pendingScripts.push({"
      assert "template/0" in defined_erlang_functions(result, Module25)

      # Every compiled module is an Elixir one, and no Erlang function is ported or a stub.
      assert result
             |> erlang_iifes()
             |> Enum.all?(&(&1 =~ ~s/const m = "Elixir./))

      refute result =~ "Interpreter.defineErlangFunction("
      refute result =~ "defineNotImplementedErlangFunction"
    end

    test "registers the field names of the struct types it defines", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir]
      render = fn mfas -> build_page_js(mfas, ir_plt, @mfa_sets, opts) end

      registration = ~s/ERTS.registerStructFields({"Range": ["first", "last", "step"]});/

      assert render.([{Range, :__struct__, 0}]) =~ registration
      refute render.([{Range, :__struct__, 1}]) =~ "registerStructFields"
    end

    test "registers the atoms of its function bodies when it looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}, {:erlang, :_existing_atom, 1}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      names = registered_atoms(result)

      assert "put_state" in names

      # The module's constants make this one as the JS loads.
      refute "action_24a" in names
    end

    test "registers no atoms when it looks up none", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      refute String.contains?(result, "registerAtoms")
    end

    test "registers its atoms when only another script looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          list_atoms?: true
        )

      assert "put_state" in registered_atoms(result)
    end

    test "registers its atoms when only the page's reach looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          reach_mfas: [{:erlang, :_existing_atom, 1} | mfas]
        )

      assert "put_state" in registered_atoms(result)
      refute result =~ "_existing_atom"
    end

    test "hands the runtime the refs its page renders, inside its define", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        mfas
        |> build_page_js(ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          ref_names: {MyApp.Page, [{:item, 1}, {:"my-search", 0}]}
        )
        |> normalize_newlines()

      expected =
        ~s'ElementRefRegistry.putPageRefNames("Elixir.MyApp.Page", [["item",1],["my-search",0]]);\n  }),'

      assert String.contains?(result, expected)
    end

    test "hands the runtime nothing for a page without refs", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          ref_names: {MyApp.Page, []}
        )

      refute String.contains?(result, "putPageRefNames")
    end

    test "hands the runtime nothing without the ref names", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      refute String.contains?(result, "putPageRefNames")
    end

    test "takes the element ref registry from the deps it is defined with", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        mfas
        |> build_page_js(ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)
        |> normalize_newlines()

      assert String.contains?(result, "  ElementRefRegistry,\n")
    end

    test "leaves its function defs for the runtime to define, under its own digest", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        build_page_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      js_fragment_1 = "globalThis.Hologram.pendingScripts ??= [];"
      js_fragment_2 = "globalThis.Hologram.pendingScripts.push({"

      js_fragment_3 =
        ~S"digest: globalThis.document && new URL(document.currentScript.src).pathname.match(/-([^-]+)\.js$/)[1],"

      js_fragment_4 = "define: ((deps) => {"

      js_fragment_5 =
        ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/

      js_fragment_6 =
        ~s/console.debug("Hologram: page script executed in", PerformanceTimer.diff(startTime));/

      assert String.contains?(result, js_fragment_1)
      assert String.contains?(result, js_fragment_2)
      assert String.contains?(result, js_fragment_3)
      assert String.contains?(result, js_fragment_4)
      assert String.contains?(result, js_fragment_5)
      assert String.ends_with?(result, js_fragment_6)

      refute String.contains?(result, "pageReachableFunctionDefs")
      refute String.contains?(result, "pageScriptLoaded")
    end

    test "no JS imports", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module11,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      refute String.contains?(result, "import {")
      refute String.contains?(result, "registerJsBindings")
    end

    test "single JS import", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module19,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      js_fixture_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 1
      assert String.contains?(result, ~s'import { export_1a as $1 } from "#{js_fixture_path}";')

      assert length(Regex.scan(~r/registerJsBindings/, result)) == 1

      assert String.contains?(
               result,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module18": {"alias_1a": $1}});'
             )
    end

    test "multiple JS imports", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module21,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      js_fixture_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 2
      assert String.contains?(result, ~s'import { export_1a as $1 } from "#{js_fixture_path}";')
      assert String.contains?(result, ~s'import { export_1b as $2 } from "#{js_fixture_path}";')

      assert length(Regex.scan(~r/registerJsBindings/, result)) == 1

      assert String.contains?(
               result,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module20": {"alias_1a": $1, "alias_1b": $2}});'
             )
    end

    test "multiple modules with JS imports", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module23,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      js_fixture_1_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])
      js_fixture_2_path = Path.join([@fixtures_dir, "compiler", "js_fixture_2.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 2
      assert String.contains?(result, ~s'import { export_1a as $1 } from "#{js_fixture_1_path}";')
      assert String.contains?(result, ~s'import { export_2 as $2 } from "#{js_fixture_2_path}";')

      assert length(Regex.scan(~r/registerJsBindings/, result)) == 1

      assert String.contains?(
               result,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module18": {"alias_1a": $1}, "Hologram.Test.Fixtures.Compiler.Module22": {"alias_2": $2}});'
             )
    end

    test "skips the JS imports of the modules the runtime script registers", %{
      erlang_info_plt: erlang_info_plt,
      graph: graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      analyses: analyses
    } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module23,
          analyses,
          module_info_plt
        )

      result =
        build_page_js(
          mfas,
          ir_plt,
          @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          runtime_js_binding_modules: MapSet.new([Module18])
        )

      js_fixture_1_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])
      js_fixture_2_path = Path.join([@fixtures_dir, "compiler", "js_fixture_2.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 1
      assert String.contains?(result, ~s'import { export_2 as $1 } from "#{js_fixture_2_path}";')

      assert String.contains?(
               result,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module22": {"alias_2": $1}});'
             )

      # The excluded module's function defs still belong to this bundle - only its bindings,
      # and therefore the JavaScript module they come from, are left to the runtime script.
      refute String.contains?(result, js_fixture_1_path)

      assert defined_erlang_functions(result, Module18) == ["my_fun/0"]
    end

    test "asks no module whether it is a protocol or an implementation, or declares JS imports, when given the module info PLT",
         %{
           erlang_info_plt: erlang_info_plt,
           graph: graph,
           ir_plt: ir_plt,
           module_info_plt: module_info_plt,
           analyses: analyses
         } do
      mfas =
        CallGraph.list_page_mfas(
          graph,
          Module23,
          analyses,
          module_info_plt
        )

      {without_plt, checks_without_plt} =
        count_module_self_checks(fn ->
          build_page_js(mfas, ir_plt, @mfa_sets,
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir
          )
        end)

      {with_plt, checks_with_plt} =
        count_module_self_checks(fn ->
          build_page_js(mfas, ir_plt, @mfa_sets,
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir,
            module_info_plt: module_info_plt
          )
        end)

      assert with_plt == without_plt
      assert checks_without_plt > 0
      assert checks_with_plt == 0
    end
  end

  describe "build_bundle_call_graph!/2" do
    test "adds non-discoverable edges", %{bundle_call_graph: call_graph} do
      assert CallGraph.has_edge?(call_graph, {:binary, :match, 2}, {:binary, :match, 3})
      assert CallGraph.has_edge?(call_graph, {Date, :new, 4}, {Calendar.ISO, :valid_date?, 3})
    end

    test "builds the Elixir and Erlang modules the runtime reaches", %{
      bundle_call_graph: call_graph
    } do
      erlang_info_plt = call_graph.erlang_info_plt

      assert PLT.member?(erlang_info_plt, Enum)

      assert PLT.member?(erlang_info_plt, :code)

      assert CallGraph.has_edge?(
               call_graph,
               {:code, :get_object_code, 1},
               {:code, :call, 1}
             )

      # Hand-ported functions aren't compiled.
      assert {:reverse, 2} in PLT.get!(erlang_info_plt, :lists).skipped
    end

    test "walks from the broadcast callers", %{bundle_call_graph: call_graph} do
      broadcast_caller = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module6
      reached_vertices = reached_vertices(call_graph)

      assert {broadcast_caller, :notify, 0} in reached_vertices
    end

    test "walks from the given pages", %{bundle_call_graph: call_graph, ir_plt: ir_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
      vertex = {page, :template, 0}

      reached_vertices = reached_vertices(call_graph)

      page_reached_vertices =
        ir_plt
        |> build_bundle_call_graph!([page])
        |> reached_vertices()

      refute vertex in reached_vertices
      assert vertex in page_reached_vertices
    end

    test "builds no module that is not reached", %{bundle_call_graph: call_graph} do
      refute CallGraph.has_vertex?(call_graph, {Compiler, :build_graph_modules!, 3})
      refute PLT.member?(call_graph.erlang_info_plt, Compiler)
    end

    # erlc inlines inlined/1 into its caller, so only the IR has the call.
    test "builds a reached module from its BEAM file", %{ir_plt: ir_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module18
      module = Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3

      caller = {module, :calling_inlined_with_param, 1}
      callee = {module, :inlined, 1}

      call_graph = build_bundle_call_graph!(ir_plt, [page])

      assert caller in reached_vertices(call_graph)
      refute CallGraph.has_edge?(call_graph, caller, callee)
      assert PLT.member?(call_graph.erlang_info_plt, module)
    end

    test "builds modules of the app, of Hologram and of a dependency from their BEAM files", %{
      ir_plt: ir_plt
    } do
      app_module = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
      modules = [app_module, Hologram.Router.Helpers, Jason]

      call_graph = build_bundle_call_graph!(ir_plt, modules)

      for module <- modules do
        info = PLT.get!(call_graph.erlang_info_plt, module)

        assert Path.basename(info.beam_path) == "#{module}.beam"
        assert info.compiled != %{}
      end

      assert CallGraph.has_vertex?(call_graph, {app_module, :template, 0})
      assert CallGraph.has_vertex?(call_graph, {Jason, :encode, 1})
    end

    test "builds a broadcast caller from its BEAM file", %{bundle_call_graph: call_graph} do
      broadcast_caller = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module6

      assert {broadcast_caller, :notify, 0} in reached_vertices(call_graph)
      assert PLT.member?(call_graph.erlang_info_plt, broadcast_caller)
    end

    @tag :tmp_dir
    test "raises for a module without debug info, naming it", %{ir_plt: ir_plt, tmp_dir: tmp_dir} do
      module = Hologram.Test.CompilerTest.NoDebugInfo
      write_elixir_module_without_debug_info(module, tmp_dir)

      assert_raise Hologram.CompileError, ~r/#{inspect(module)} has no debug info/, fn ->
        build_bundle_call_graph!(ir_plt, [module])
      end
    end
  end

  describe "build_bundle_inputs/1" do
    setup do
      setup_bundle_inputs_test("build_bundle_inputs_1")
    end

    test "changes when a JavaScript source changes", %{opts: opts} do
      bundle_inputs = build_bundle_inputs(opts)
      js_source_path = Path.join(opts[:js_dir], "hologram.mjs")
      File.write!(js_source_path, "\n", [:append])

      assert build_bundle_inputs(opts).js_sources != bundle_inputs.js_sources
    end

    test "is equal for two calls with nothing changed", %{opts: opts} do
      assert build_bundle_inputs(opts) == build_bundle_inputs(opts)
    end

    test "holds the preloaded modules, which the code table's script lists", %{opts: opts} do
      assert build_bundle_inputs(opts).pre_loaded_modules == :erlang.pre_loaded()
    end

    test "holds the other sticky modules, which the code table's script lists too", %{opts: opts} do
      %{sticky_modules: sticky_modules} = build_bundle_inputs(opts)

      assert :compile in sticky_modules
      assert :kernel in sticky_modules
      assert :lists in sticky_modules
      refute Enum in sticky_modules
    end

    test "leaves out directories", %{opts: opts} do
      %{js_sources: js_sources} = build_bundle_inputs(opts)

      refute Enum.any?(js_sources, fn {path, _mtime, _size} -> path == "erlang" end)
    end

    test "lists every JavaScript source under the js dir with its mtime and size, sorted", %{
      opts: opts
    } do
      %{js_sources: js_sources} = build_bundle_inputs(opts)

      file_paths =
        opts[:js_dir]
        |> Path.join("**/*")
        |> Path.wildcard()
        |> Enum.filter(&File.regular?/1)

      %File.Stat{mtime: mtime, size: size} =
        opts[:js_dir]
        |> Path.join("hologram.mjs")
        |> File.stat!(time: :posix)

      assert {"hologram.mjs", mtime, size} in js_sources

      assert Enum.any?(js_sources, fn {path, _mtime, _size} ->
               String.starts_with?(path, "erlang/")
             end)

      assert length(js_sources) == length(file_paths)
      assert js_sources == Enum.sort(js_sources)
    end

    test "names no module", %{opts: opts} do
      refute opts
             |> build_bundle_inputs()
             |> Map.has_key?(:hologram_modules)
    end

    test "names the client stack traces setting", %{opts: opts} do
      Application.put_env(:hologram, :client_stacktraces, true)
      assert build_bundle_inputs(opts).client_stacktraces? == true

      Application.put_env(:hologram, :client_stacktraces, false)
      assert build_bundle_inputs(opts).client_stacktraces? == false
    end

    test "names the pausable execution setting", %{opts: opts} do
      assert build_bundle_inputs(opts).pausable_execution? == true

      Application.put_env(:hologram, :pausable_execution, false)
      assert build_bundle_inputs(opts).pausable_execution? == false
    end

    test "names the page code sharing setting", %{opts: opts} do
      assert build_bundle_inputs(opts).share_page_code? == false

      Application.put_env(:hologram, :share_page_code, true)
      assert build_bundle_inputs(opts).share_page_code? == true
    end

    test "names the version of esbuild", %{opts: opts} do
      assert build_bundle_inputs(opts).esbuild_version == Esbuild.version()
    end

    test "names the version of PCRE2", %{opts: opts} do
      assert build_bundle_inputs(opts).pcre2 == :re.version()
    end

    test "names the MD5 of :unicode_util", %{opts: opts} do
      assert build_bundle_inputs(opts).unicode_util == :unicode_util.module_info(:md5)
    end
  end

  describe "build_bundle_inputs/2" do
    setup do
      setup_bundle_inputs_test("build_bundle_inputs_2")
    end

    test "adds the digests of Hologram's modules and the server-only Erlang functions to the inputs that need no module",
         %{
           module_info_plt: module_info_plt,
           opts: opts
         } do
      bundle_inputs = build_bundle_inputs(module_info_plt, opts)

      assert Map.drop(bundle_inputs, [:hologram_modules, :server_only_erlang_functions]) ==
               build_bundle_inputs(opts)

      assert bundle_inputs.hologram_modules != []
      assert bundle_inputs.server_only_erlang_functions != []
    end

    test "leaves out the :hologram app's modules compiled from outside Hologram's lib dir", %{
      module_info_plt: module_info_plt,
      opts: opts
    } do
      %{hologram_modules: hologram_modules} = build_bundle_inputs(module_info_plt, opts)
      hologram_module_names = Enum.map(hologram_modules, fn {module, _digest} -> module end)

      # A test fixture, compiled into the :hologram app from test/elixir/support.
      assert Module18 in Application.spec(:hologram, :modules)
      assert PLT.member?(module_info_plt, Module18)
      refute Module18 in hologram_module_names

      assert Enum.all?(hologram_module_names, fn module ->
               module_info_plt
               |> PLT.get!(module)
               |> Map.fetch!(:source_path)
               |> String.starts_with?(Path.join(@root_dir, "lib"))
             end)
    end

    test "lists Hologram's modules with their module info digests, sorted", %{
      module_info_plt: module_info_plt,
      opts: opts
    } do
      %{hologram_modules: hologram_modules} = build_bundle_inputs(module_info_plt, opts)
      hologram_app_modules = Application.spec(:hologram, :modules)

      assert {Compiler, PLT.get!(module_info_plt, Compiler).digest} in hologram_modules
      assert hologram_modules == Enum.sort(hologram_modules)

      assert Enum.all?(hologram_modules, fn {module, _digest} ->
               module in hologram_app_modules
             end)
    end

    test "lists the Erlang functions that only the server can run, sorted", %{
      module_info_plt: module_info_plt,
      opts: opts
    } do
      %{server_only_erlang_functions: functions} = build_bundle_inputs(module_info_plt, opts)

      assert {:gen_tcp, :connect, 3} in functions
      refute {:ssl, :format_error, 1} in functions
      refute Enum.any?(functions, fn {module, _name, _arity} -> Reflection.alias?(module) end)
      assert functions == Enum.sort(functions)
    end
  end

  test "build_bundle_pages_graph!/1", %{ir_plt: ir_plt} do
    test_pid = self()

    # A process can't be its own tracer.
    tracer =
      spawn_link(fn ->
        receive do
          {:trace, _pid, :call, {_module, _function, args}} -> send(test_pid, {:rules_args, args})
        end
      end)

    traced_mfa = {CallGraph, :list_chunk_mfas_with_off_rules, 5}
    :erlang.trace_pattern(traced_mfa, true, [:global])
    :erlang.trace(self(), true, [:call, {:tracer, tracer}])

    on_exit(fn -> :erlang.trace_pattern(traced_mfa, false, [:global]) end)

    {call_graph, gate} = build_bundle_pages_graph!(ir_plt)

    # The rules are read from the code of the types and of the exception callbacks, as in the build.
    assert_receive {:rules_args, [_call_graph, _pages, entries_by_key, _protocols, _runtime_mfas]}
    assert Map.has_key?(entries_by_key, KeyError)
    assert Map.has_key?(entries_by_key, {:exception, KeyError})

    page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
    assert CallGraph.has_vertex?(call_graph, {page, :template, 0})

    # A manually ported function and one of the runtime's.
    refute CallGraph.has_vertex?(call_graph, {Kernel, :inspect, 1})
    refute CallGraph.has_vertex?(call_graph, {Enum, :to_list, 1})

    assert %{ir_plt: ^ir_plt, pausable_execution?: true} = gate

    # Taken before the runtime's MFAs are removed.
    assert %{exposed: %{}, indirect_calls: [_call | _calls], open: %MapSet{}} = gate.runtime
  end

  describe "build_sync_constants/3 page types" do
    # A checking page's types hold the types its rules read, which read the derived fields'
    # definitions - put where the compile puts them before it derives the constants.
    setup %{derived_definitions: derived_definitions, sync_constants: sync_constants} do
      Derived.put_definitions(derived_definitions)

      [page_types: sync_constants.page_types]
    end

    test "gives a page the type a component's derived query reads", %{page_types: page_types} do
      assert Entity2 in page_types[PageModule18]
    end

    test "gives a page the type its own derived query reads", %{page_types: page_types} do
      assert Entity2 in page_types[PageModule19]
    end

    test "gives a page reaching no query and naming no type no types", %{page_types: page_types} do
      assert page_types[PageModule7] == []
    end

    test "answers for every page it was given", %{page_types: page_types} do
      answered_pages =
        page_types
        |> Map.keys()
        |> Enum.sort()

      assert answered_pages == Enum.sort(Reflection.list_pages())
    end

    # What a client evaluates permissions against is grant rows, so a page checking them on the
    # client fills them first like any other rows it reads.
    test "gives a permission-checking page the grant type", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      page_types =
        derive_sync_constants([PageModule7], call_graph, module_info_plt, [PageModule7]).page_types

      assert page_types[PageModule7] == [RoleGrant]
    end

    test "leaves the grant type out of a page that checks nothing", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants =
        derive_sync_constants([PageModule7, PageModule18], call_graph, module_info_plt, [
          PageModule7
        ])

      assert RoleGrant in sync_constants.synced_types
      refute RoleGrant in sync_constants.page_types[PageModule18]
    end

    # No user entity type, no grant store: there are no grant rows to hold.
    test "leaves the grant type out of a checking page when the data model designates no user entity type",
         %{call_graph: call_graph, module_info_plt: module_info_plt} do
      plt_without_user_entity = without_user_entity(module_info_plt)

      page_types =
        derive_sync_constants([PageModule7], call_graph, plt_without_user_entity, [PageModule7]).page_types

      assert page_types[PageModule7] == []
    end

    # The client answers {Hologram, :user} from its database, so a page reading it reads the
    # session user's row like any row a query reads.
    test "gives a page reading the session user from the context the user type", %{
      page_types: page_types
    } do
      assert page_types[SessionUserPage] == [UserEntity]
    end

    # The browser decides the rules a checking page asks about, from the rows they read.
    test "gives a checking page the types its rules read, as the build syncs them", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants =
        derive_sync_constants([PageModule21], call_graph, module_info_plt, [PageModule21])

      # The page's query reads the two-hop type, whose rules delegate through the other two, and
      # the grant type holds the roles they ask about.
      expected_types = [
        RoleGrant,
        PolicyEntity,
        DelegationPolicyEntity,
        TwoHopDelegationPolicyEntity
      ]

      assert sync_constants.page_types[PageModule21] == expected_types
      assert sync_constants.synced_types == expected_types
    end

    test "gives a page that checks nothing only the types its own code reads", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      page_types =
        derive_sync_constants([PageModule21], call_graph, module_info_plt, []).page_types

      assert page_types[PageModule21] == [TwoHopDelegationPolicyEntity]
    end

    # What the rules read is worked out for the whole build when any page checks, but only a page
    # that checks fills it first.
    test "gives a page that checks nothing in a checking build only the types its own code reads",
         %{call_graph: call_graph, module_info_plt: module_info_plt} do
      page_types =
        derive_sync_constants([PageModule21, PageModule7], call_graph, module_info_plt, [
          PageModule7
        ]).page_types

      assert page_types[PageModule21] == [TwoHopDelegationPolicyEntity]
    end
  end

  # The gate reads the graph the bundles come from, so what syncs the grant rows is what actually
  # ships - not every mention of the check in the project.
  # can?/3 and the grant verbs read grant rows in the browser, which is what makes a page a
  # permission checker - and every one of them is hand-ported, or a page reaching it would have the
  # verb's server call tree transpiled into its bundle. Two lists in two modules; this ties them.
  test "every permission MFA is a manually ported one" do
    assert permission_mfas() -- CallGraph.manually_ported_elixir_mfas() == []
  end

  describe "operation_asks/3" do
    # The offending asks are built as IR rather than as file fixtures, because a file fixture
    # would refuse the build in the compile.hologram Mix task tests, which compile the whole
    # project. The module's name has to exist as an atom before IR.for_code/2 resolves it, which
    # spelling it here as a literal guarantees.
    @asker Hologram.Test.Fixtures.Compiler.OperationAsker

    defp asker_plt(code) do
      PLT.put(PLT.start(), @asker, IR.for_code(code, %Context{}))
    end

    # A module info PLT that marks the asker as a module asking about an operation.
    defp asker_info_plt do
      PLT.put(PLT.start(), @asker, %{operation_asker?: true})
    end

    test "reads every ask of a module, sorted by the asking function" do
      ir_plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def h(user, operation, entity), do: Hologram.Auth.can?(user, operation, entity)
          def f(user, entity), do: Hologram.Auth.can?(user, :nope, entity)
          def g(user, entity), do: Hologram.Auth.can?(user, {:grant_role, :editr}, entity, [])
        end
        """)

      assert operation_asks(asker_info_plt(), ir_plt) == [
               %{line: 3, mfa: {@asker, :f, 2}, operation: :nope},
               %{line: 4, mfa: {@asker, :g, 2}, operation: {:grant_role, :editr}},
               %{line: 2, mfa: {@asker, :h, 3}, operation: {:dynamic}}
             ]
    end

    test "keeps the order of a function's clauses and of the expressions in them" do
      ir_plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def f(user, :a, entity) do
            Hologram.Auth.can?(user, :first, entity)
            Hologram.Auth.can?(user, :second, entity)
          end

          def f(user, :b, entity), do: Hologram.Auth.can?(user, :third, entity)
        end
        """)

      operations =
        asker_info_plt()
        |> operation_asks(ir_plt)
        |> Enum.map(& &1.operation)

      assert operations == [:first, :second, :third]
    end

    test "no longer reads the options of a job enqueue" do
      ir_plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def f(values), do: Hologram.Job.create(Hologram.Test.Fixtures.Job.Module1, values, authorize: :genrate)
        end
        """)

      assert operation_asks(asker_info_plt(), ir_plt) == []
    end

    test "reads a private function and an anonymous one" do
      ir_plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def g(user, entity), do: ask(user, entity)
          def f(user, entities), do: Enum.map(entities, fn entity -> Hologram.Auth.can?(user, :nope, entity) end)
          defp ask(user, entity), do: Hologram.Auth.can?(user, :editr, entity)
        end
        """)

      assert operation_asks(asker_info_plt(), ir_plt) == [
               %{line: 4, mfa: {@asker, :ask, 2}, operation: :editr},
               %{line: 3, mfa: {@asker, :f, 2}, operation: :nope}
             ]
    end

    test "reads the asks of fixture pages, building the IR the IR PLT lacks", %{
      module_info_plt: module_info_plt
    } do
      asks = operation_asks(module_info_plt, PLT.start())

      assert Enum.any?(asks, &match?(%{mfa: {PageModule10, :template, 0}, operation: :read}, &1))
      assert Enum.any?(asks, &match?(%{mfa: {PageModule11, :command, 3}, operation: :read}, &1))
    end

    test "reads the given modules alone, and builds no IR for the others", %{
      module_info_plt: module_info_plt
    } do
      ir_plt = PLT.start()

      # Module1 asks nothing.
      asks = operation_asks(module_info_plt, ir_plt, modules: [Module1, PageModule11])

      modules =
        asks
        |> Enum.map(fn %{mfa: {module, _function, _arity}} -> module end)
        |> Enum.uniq()

      assert modules == [PageModule11]
      assert PLT.keys(ir_plt) == [PageModule11]
    end

    test "reads the ask of a middleware a page declares", %{module_info_plt: module_info_plt} do
      middleware = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module26

      asks = operation_asks(module_info_plt, PLT.start())

      assert Enum.any?(asks, &match?(%{mfa: {^middleware, :call, 2}, operation: :read}, &1))
    end
  end

  test "optional_runtime_subsystems/0" do
    subsystems = optional_runtime_subsystems()

    assert Keyword.keys(subsystems) == [
             :data_layer,
             :dev_tools,
             :scheduler,
             :threads,
             :worker_pool
           ]

    assert subsystems[:data_layer] == %{
             class: "DataLayer",
             file: "data_layer.mjs",
             handle: "dataLayer",
             owner: "Hologram",
             ported_modules: [
               Hologram.Auth,
               Hologram.DB,
               Hologram.Entity,
               Hologram.Job,
               Hologram.Query.Stage
             ],
             struct_modules: [
               Date,
               DateTime,
               Hologram.AccessDeniedError,
               Hologram.Entity.Metadata,
               Hologram.Entity.NotIncluded,
               Hologram.Entity.ServerOnly,
               Hologram.Query,
               Hologram.WriteBatchTooLargeError,
               Hologram.WriteError,
               Time
             ]
           }

    assert subsystems[:dev_tools] == %{
             class: "DevTools",
             file: "dev_tools.mjs",
             handle: "devTools",
             owner: "Hologram",
             ported_modules: [],
             struct_modules: []
           }

    assert subsystems[:scheduler] == %{
             class: "Scheduler",
             file: "erts/scheduler.mjs",
             handle: "scheduler",
             owner: "ERTS",
             ported_modules: [],
             struct_modules: []
           }

    assert subsystems[:threads] == %{
             class: "Threads",
             file: "erts/threads.mjs",
             handle: "threads",
             owner: "ERTS",
             ported_modules: [],
             struct_modules: []
           }

    assert subsystems[:worker_pool] == %{
             class: "WorkerPool",
             file: "erts/worker_pool.mjs",
             handle: "workerPool",
             owner: "ERTS",
             ported_modules: [],
             struct_modules: []
           }
  end

  describe "pages_checking_permissions/2" do
    test "names a page whose template checks permissions", %{call_graph: call_graph} do
      assert list_checking_pages([PageModule10], call_graph) == [PageModule10]
    end

    test "passes over a page that checks permissions only in a command handler", %{
      call_graph: call_graph
    } do
      assert list_checking_pages([PageModule11], call_graph) == []
    end

    test "passes over a page that checks nothing", %{call_graph: call_graph} do
      assert list_checking_pages([PageModule7], call_graph) == []
    end

    test "names a page whose only permission check is in a protocol implementation", %{
      call_graph: call_graph
    } do
      assert list_checking_pages([ImplPage1, ImplPage2], call_graph) == [ImplPage2]
    end

    test "passes over a check in a protocol implementation when the reach is listed without them",
         %{call_graph: call_graph} do
      reach_by_page = list_reach_by_page([ImplPage2], without_ported_mfas(call_graph))

      assert pages_checking_permissions(reach_by_page, call_graph) == []
    end

    # No fixture page calls the grant verbs or the role checks in its client code, so the edge is
    # added to a clone - a page's template is client code.
    test "names a page whose client code grants a role", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :grant_role, 3})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    test "names a page whose client code grants a role with options", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :grant_role, 4})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    test "names a page whose client code revokes a role", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :revoke_role, 3})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    test "names a page whose client code revokes a role with options", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :revoke_role, 4})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    # The two-argument verbs only ever refuse in a browser, so they have no grant rows to sync.
    test "leaves out a page whose client code only calls the two-argument grant verbs", %{
      call_graph: call_graph
    } do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :grant_role, 2})
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :revoke_role, 2})

      assert list_checking_pages([PageModule7], graph) == []
    end

    test "names a page whose client code asks about a global role", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :has_role?, 2})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    test "names a page whose client code asks about a role on an entity", %{
      call_graph: call_graph
    } do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :has_role?, 3})

      assert list_checking_pages([PageModule7], graph) == [PageModule7]
    end

    test "keeps the order the pages are given in", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.Auth, :can?, 3})

      assert list_checking_pages([PageModule7, PageModule11, PageModule10], graph) ==
               [PageModule7, PageModule10]

      assert list_checking_pages([PageModule10, PageModule11, PageModule7], graph) ==
               [PageModule10, PageModule7]
    end

    test "reads no graph for no page" do
      assert pages_checking_permissions([], nil) == []
    end

    # The pages' reach stops at a manually ported function, so a check that one other than the
    # permission functions makes would go unseen. Only direct calls are told here.
    test "no other manually ported function calls a permission function directly", %{
      call_graph: call_graph
    } do
      callers = CallGraph.list_callers(call_graph, permission_mfas())
      other_ported_mfas = CallGraph.manually_ported_elixir_mfas() -- permission_mfas()

      assert Enum.filter(other_ported_mfas, &MapSet.member?(callers, &1)) == []
    end
  end

  describe "permission_checking?/1" do
    test "is true when a page checks permissions on the client", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach([PageModule18], call_graph, module_info_plt, [PageModule18])

      assert permission_checking?(reach_by_page)
    end

    test "is false when no page checks permissions on the client", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach([PageModule18], call_graph, module_info_plt, [])

      refute permission_checking?(reach_by_page)
    end
  end

  describe "server_only_mfas/0" do
    # A manually ported function leaves the graph a page's reach is listed on, so a page reaching
    # one could never be refused.
    test "lists no manually ported function" do
      manually_ported_mfas = CallGraph.manually_ported_elixir_mfas()

      assert Enum.filter(server_only_mfas(), &(&1 in manually_ported_mfas)) == []
    end
  end

  # No fixture page calls a server-only function in its client code, deliberately: the compile task
  # tests build this repo's own pages, and such a page would fail every one of them. The edge is
  # added to a clone instead - a page's template is client code.
  describe "validate_server_only_mfas!/1" do
    test "passes a page reading with SQL in a command handler", %{call_graph: call_graph} do
      assert validate_server_only_mfas!(page_reach(call_graph)) == :ok
    end

    test "passes a page whose client code opens a socket", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {:gen_tcp, :connect, 3})

      assert validate_server_only_mfas!(page_reach(graph)) == :ok
    end

    # What a listed function calls runs only on the server too, so it isn't the page's.
    test "passes a page that reaches SQL only through a repo", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {EctoRepo, :all, 1})
      CallGraph.add_edge(graph, {EctoRepo, :all, 1}, {Hologram.DB, :sql, 3})

      assert validate_server_only_mfas!(page_reach(graph)) == :ok
    end

    test "raises for a page whose client code reads with SQL", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.DB, :sql, 3})

      expected_msg =
        "page Hologram.Test.Fixtures.Page.Module7 reaches Hologram.DB.sql/3 in its client code - " <>
          "the SQL surface runs only on the server, so the browser could not answer it. Call it " <>
          "from a command or a job instead, and send the client what it needs through an action."

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_server_only_mfas!(page_reach(graph))
      end
    end

    test "raises for a page whose client code asks for a table name", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.DB, :table_name, 1})

      expected_msg =
        "page Hologram.Test.Fixtures.Page.Module7 reaches Hologram.DB.table_name/1 in its client " <>
          "code - the SQL surface runs only on the server, so the browser could not answer it. " <>
          "Call it from a command or a job instead, and send the client what it needs through an " <>
          "action."

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_server_only_mfas!(page_reach(graph))
      end
    end

    # Module10 sorts before Module7 as a module name, so the refusal names it whichever page the
    # listing put first.
    test "names the first page in module order", %{call_graph: call_graph} do
      graph = CallGraph.clone(call_graph)
      CallGraph.add_edge(graph, {PageModule7, :template, 0}, {Hologram.DB, :sql, 3})
      CallGraph.add_edge(graph, {PageModule10, :template, 0}, {Hologram.DB, :sql, 3})

      expected_msg =
        "page Hologram.Test.Fixtures.Page.Module10 reaches Hologram.DB.sql/3 in its client code - " <>
          "the SQL surface runs only on the server, so the browser could not answer it. Call it " <>
          "from a command or a job instead, and send the client what it needs through an action."

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_server_only_mfas!(page_reach(graph))
      end
    end

    # The walk that grows the graph stops at the function, so the module of what it calls isn't
    # built, but the page still reaches the function itself.
    test "raises for a page on a graph build_reach!/2 grew", %{module_info_plt: module_info_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
      call_graph = grow_page_graph(page, {Hologram.DB, :sql, 3}, module_info_plt)

      expected_msg =
        "page Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1 reaches " <>
          "Hologram.DB.sql/3 in its client code - the SQL surface runs only on the server, so " <>
          "the browser could not answer it. Call it from a command or a job instead, and send " <>
          "the client what it needs through an action."

      assert_error Hologram.CompileError, expected_msg, fn ->
        [page]
        |> list_reach_by_page(call_graph)
        |> validate_server_only_mfas!()
      end
    end
  end

  describe "build_queries_plt/2" do
    test "holds what the running app reads of the data layer, and dumps beside the other build artifacts" do
      queries = %{derived: %{}, permission_checking?: false, synced_types: [Entity2]}

      opts = [build_dir: "/my_build_dir"]

      {plt, dump_path} = build_queries_plt(queries, opts)

      assert PLT.get_all(plt) == queries
      assert dump_path == "/my_build_dir/queries.plt"
    end
  end

  describe "build_sync_constants/3" do
    # A build checking permissions hashes the rules of every entity type, which read the derived
    # fields' definitions - put where the compile puts them before it derives the constants.
    setup %{derived_definitions: derived_definitions} do
      Derived.put_definitions(derived_definitions)
    end

    # The client answers {Hologram, :user} from the rows of this type.
    test "names the user entity type", %{sync_constants: sync_constants} do
      assert sync_constants.user_entity == UserEntity
    end

    test "names no user entity type when the data model designates none", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      plt_without_user_entity = without_user_entity(module_info_plt)

      sync_constants =
        derive_sync_constants(Reflection.list_pages(), call_graph, plt_without_user_entity, [])

      assert sync_constants.user_entity == nil
    end

    # Nobody may read a type declaring no rule, so no row of it reaches a client, and a model that
    # nothing reaches it from leaves it out - the client is not told to answer from a type it has no
    # entry for.
    test "names no user entity type the client model leaves out", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      plt_with_unreached_user_entity = with_user_entity(module_info_plt, Entity10)

      sync_constants =
        derive_sync_constants([PageModule7], call_graph, plt_with_unreached_user_entity, [])

      refute MapSet.member?(sync_constants.entity_types, Entity10)
      assert sync_constants.user_entity == nil
    end

    test "collects the types the queries the given pages reach read", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule24], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, Entity16)
    end

    # An included type is one a client holds without any query being rooted in it - reaching it
    # is what puts its rows in the database, so it is named here like any other.
    test "collects the types those queries reach only through an include", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule24], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, Entity15)
    end

    # A client constructs and validates entities as well as reading them, and the type it
    # constructs is the one it needs the declarations of. PageModule13 holds a Module4 in an
    # action and no query anywhere reads that type, so mentioning it is the only way it can be
    # here - and Module4 declares no policy, so the policied set cannot be carrying it either.
    test "collects a type the given pages mention without querying", %{
      sync_constants: sync_constants
    } do
      assert MapSet.member?(sync_constants.entity_types, Entity4)
    end

    # A type nothing reads and nothing mentions can never reach a client's database or be built
    # there, so the build tells it nothing about one - not its attributes, and not that it exists.
    # That is what keeps an app's other tables out of a file every page load serves.
    test "leaves out a type no query reads and no page mentions", %{
      sync_constants: sync_constants
    } do
      refute MapSet.member?(sync_constants.entity_types, Entity10)
    end

    # The grant type reaches the model by being checked rather than by being queried - no browser
    # code names it - so a client would otherwise hold rows of a type the
    # model never described. The page queries no grants and checks no permissions, so the user
    # entity type is the only thing it can come from.
    test "names the grant type when the data model designates a user entity type", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, RoleGrant)
    end

    # No user entity type, no grant store.
    test "leaves the grant type out when the data model designates no user entity type",
         %{call_graph: call_graph, module_info_plt: module_info_plt} do
      plt_without_user_entity = without_user_entity(module_info_plt)

      sync_constants =
        derive_sync_constants([PageModule18], call_graph, plt_without_user_entity, [PageModule18])

      refute MapSet.member?(sync_constants.entity_types, RoleGrant)
    end

    # A check's argument is whatever a template passes - a constructed struct as often as a
    # queried row - so which types get checked is not derivable from the queries, and every
    # policied type's rules ship. What stays out is exactly the types declaring neither a rule nor
    # a role, which is what lets the client read an ABSENT entry as the server's own default deny.
    # Shipped whether or not a page checks, so any tab can hand its rules to a tab built with others.
    test "names every policied type, whether or not a page checks permissions", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, PolicyEntity)
      refute MapSet.member?(sync_constants.entity_types, Entity4)
    end

    # Labels declare nothing, but a project's rule reads its labels, and a client answering the rule
    # holds the labels it reads.
    test "names the type of a set a rule reads", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, LabelPolicyEntity)
    end

    # Shelves declare nothing, but a task's rule reads a shelf's cards, and a client follows the
    # rule's source through the shelf.
    test "names a type a rule's set is read through", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, ShelfPolicyEntity)
    end

    # A role check validates and expands the role from the type's own declarations, so a type
    # declaring roles ships even when it declares no rule.
    test "names a type declaring roles and no rule", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, Entity12)
    end

    # A type a rule reads through a relationship declares nothing a check asks about, and the client
    # still needs its model to follow the relationship.
    test "names a type a rule reaches through a relationship", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, Entity1)
    end

    # A tab hands a tab of another build the entries a server would, which include every type the
    # derived fields and inverses of its types lead to - Module48 declares no rule and nothing
    # reaches it but Module49's inverse.
    test "names a type an inverse of a policied type leads to", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule18], call_graph, module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, Entity48)
    end

    test "names the global roles", %{sync_constants: sync_constants} do
      assert sync_constants.role_modules == [RoleModule1, RoleModule2]
    end

    test "records no data model digest when the module info PLT records no entity type" do
      assert build_sync_constants(%{}, PLT.start(), []) == %{
               data_model_digest: nil,
               entity_types: MapSet.new(),
               lazy_types: [],
               page_types: %{},
               policy_digest: nil,
               role_modules: [],
               synced_types: [],
               user_entity: nil
             }
    end

    # Whatever the pages reach: the digest is of the project's whole data model, the one the running
    # app answers a client's greeting by.
    test "records the digest of the data model the module info PLT records", %{
      sync_constants: sync_constants
    } do
      expected =
        Reflection.list_entities()
        |> Model.from_modules(Reflection.list_roles())
        |> Model.digest()

      assert sync_constants.data_model_digest == expected
    end

    # A migration that leaves the model's digest as it was still sets a tab of the build before it
    # apart, so the bundle carries the digest the running build answers a greeting by.
    test "records the client digest of the data model with the given migration versions", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach([PageModule18], call_graph, module_info_plt, [])

      sync_constants =
        build_sync_constants(reach_by_page, module_info_plt, ["20260813091522000"])

      model_digest =
        Reflection.list_entities()
        |> Model.from_modules(Reflection.list_roles())
        |> Model.digest()

      expected = History.client_digest(model_digest, ["20260813091522000"])

      assert expected != model_digest
      assert sync_constants.data_model_digest == expected
    end

    # Whatever the pages reach, like the data model digest: the running app compares it with the
    # rules of every entity type it enforces.
    test "records the digest of every entity type's rules", %{sync_constants: sync_constants} do
      assert sync_constants.policy_digest == Policy.digest(Reflection.list_entities())
    end

    # No page's client code mentions Entity1, so only the queries can put it here.
    test "syncs the types the queries the given pages reach read", %{
      sync_constants: sync_constants
    } do
      assert Entity1 in sync_constants.synced_types
    end

    # Client-side actions read and write the types they name, which no query has to read.
    test "syncs a type the given pages mention without querying", %{
      sync_constants: sync_constants
    } do
      assert Entity4 in sync_constants.synced_types
    end

    # A lazy type stays among the synced types, so a query reading one is not refused.
    test "syncs lazily a synced type declared lazy, and keeps it among the synced types", %{
      module_info_plt: module_info_plt
    } do
      sync_constants =
        [Entity2, Entity62]
        |> mentioning_reach(false)
        |> build_sync_constants(module_info_plt, [])

      assert sync_constants.synced_types == [Entity2, Entity62]
      assert sync_constants.lazy_types == [Entity62]
    end

    test "syncs lazily no type declared lazy that no page reaches", %{
      module_info_plt: module_info_plt
    } do
      sync_constants =
        [Entity2]
        |> mentioning_reach(false)
        |> build_sync_constants(module_info_plt, [])

      assert sync_constants.lazy_types == []
    end

    test "leaves out of the synced types a type no query reads and no page mentions", %{
      sync_constants: sync_constants
    } do
      refute Entity10 in sync_constants.synced_types
    end

    # From the page's real code: the include's name is an atom in the derived field's function. The
    # page's own types hold them too, which a session fills first.
    test "syncs the type a page's query includes, read from the page's code", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      sync_constants = derive_sync_constants([PageModule24], call_graph, module_info_plt, [])

      for entity_type <- [Entity15, Entity16] do
        assert entity_type in sync_constants.synced_types
        assert entity_type in sync_constants.page_types[PageModule24]
      end
    end

    test "syncs a type a page reaches only through a relationship its code names", %{
      module_info_plt: module_info_plt
    } do
      named = mentioning_reach([Entity16], false, false, [:secrets])
      unnamed = mentioning_reach([Entity16], false)

      assert Entity15 in build_sync_constants(named, module_info_plt, []).synced_types
      refute Entity15 in build_sync_constants(unnamed, module_info_plt, []).synced_types
    end

    test "follows the names a page's code spells from type to type", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([Entity37], false, false, [:messages, :author])

      assert build_sync_constants(reach_by_page, module_info_plt, []).synced_types == [
               Entity1,
               Entity37,
               Entity38
             ]
    end

    test "syncs the types a derived field a page's code names is computed from", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([Entity37], false, false, [:member_count])

      assert build_sync_constants(reach_by_page, module_info_plt, []).synced_types == [
               Entity2,
               Entity37
             ]
    end

    test "follows the names from the user type of a page reading the session user", %{
      module_info_plt: module_info_plt
    } do
      plt_with_holder_user_entity = with_user_entity(module_info_plt, Entity16)

      named = mentioning_reach([], false, true, [:secrets])
      unnamed = mentioning_reach([], false, true)

      assert Entity15 in build_sync_constants(named, plt_with_holder_user_entity, []).synced_types

      refute Entity15 in build_sync_constants(unnamed, plt_with_holder_user_entity, []).synced_types
    end

    # A name means something only on the types the page that spells it reaches.
    test "follows a page's names from that page's types only", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        Map.merge(
          %{PageModule19 => mentioning_reach([Entity16], false)[PageModule18]},
          mentioning_reach([Entity2], false, false, [:secrets])
        )

      refute Entity15 in build_sync_constants(reach_by_page, module_info_plt, []).synced_types
    end

    # Like an audit log: a type with rules ships them to every client, but no browser code reads
    # its rows, so no browser gets any.
    test "leaves out of the synced types a policied type nothing reads", %{
      module_info_plt: module_info_plt
    } do
      sync_constants =
        build_sync_constants(mentioning_reach([Entity4], false), module_info_plt, [])

      assert MapSet.member?(sync_constants.entity_types, PolicyEntity)
      refute PolicyEntity in sync_constants.synced_types
    end

    # With no page checking permissions the browser decides no rule, so the rows the rules read are
    # no use to it.
    test "syncs none of the types the rules read when no page checks permissions", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([PathPolicyEntity], false)

      assert build_sync_constants(reach_by_page, module_info_plt, []).synced_types == [
               PathPolicyEntity
             ]
    end

    # A checking browser answers every rule of the types it holds over the rows it holds. The
    # path's rules read Entity17 through `link`, DelegationPolicyEntity through `parent`,
    # PolicyEntity through `parent.parent` and ParentPolicyEntity through the `publish` rule
    # PolicyEntity delegates to its own parent. A checking browser holds grant rows too.
    test "syncs the types every rule reads and the grant type when a page checks permissions", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([PathPolicyEntity], true)

      assert build_sync_constants(reach_by_page, module_info_plt, []).synced_types == [
               RoleGrant,
               Entity17,
               PolicyEntity,
               PathPolicyEntity,
               ParentPolicyEntity,
               DelegationPolicyEntity
             ]
    end

    # Client code checks only rows of the types it queries or mentions, so a project the task's
    # update rule reads is synced, while the members only the project's own rules read are not.
    test "syncs the types the rules read one step out", %{module_info_plt: module_info_plt} do
      reach_by_page = mentioning_reach([TaskPolicyEntity], true)

      synced_types = build_sync_constants(reach_by_page, module_info_plt, []).synced_types

      assert ProjectPolicyEntity in synced_types
      refute MemberPolicyEntity in synced_types
    end

    # The parcel's read rule reads `shelf.vault.owner`, and no rule lets anyone read a vault. No
    # browser holds a vault row, so neither it nor the owner past it is synced: the server's
    # verdict answers the rule. The crate before the vault is.
    test "syncs no type of a rule's chain from the first one nobody may read", %{
      module_info_plt: module_info_plt
    } do
      sync_constants =
        build_sync_constants(mentioning_reach([ParcelPolicyEntity], true), module_info_plt, [])

      assert CratePolicyEntity in sync_constants.synced_types
      refute VaultPolicyEntity in sync_constants.synced_types
      refute OwnerPolicyEntity in sync_constants.synced_types
    end

    # The cut drops only what the chain alone would add: a type the page reaches itself is synced,
    # readable or not.
    test "syncs a type past a rule's cut chain that the page reaches itself", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        mentioning_reach([ParcelPolicyEntity, VaultPolicyEntity, OwnerPolicyEntity], true)

      synced_types = build_sync_constants(reach_by_page, module_info_plt, []).synced_types

      assert VaultPolicyEntity in synced_types
      assert OwnerPolicyEntity in synced_types
    end

    # Entity51's read rule delegates to Entity50, which declares no rule, so no one may read an
    # Entity50 row and the client's model leaves the type out - a row of it could not be read back.
    test "syncs only types of the client's model", %{module_info_plt: module_info_plt} do
      sync_constants =
        build_sync_constants(mentioning_reach([Entity51], true), module_info_plt, [])

      refute MapSet.member?(sync_constants.entity_types, Entity50)
      assert sync_constants.synced_types == [RoleGrant, Entity51]
    end

    # The page names no user type, and answers the session user from the browser's database - so
    # the user's row has to be there, and kept current.
    test "syncs the user type when a page reads the session user from the context", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([Entity4], false, true)

      assert build_sync_constants(reach_by_page, module_info_plt, []).synced_types == [
               UserEntity,
               Entity4
             ]
    end

    # A user type declaring no rule is one nobody may read, so it syncs no row - but the page reads
    # it, so it is held and named like a type a page mentions.
    test "syncs a user type declaring no rule when a page reads the session user", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([Entity4], false, true)
      plt_with_unreached_user_entity = with_user_entity(module_info_plt, Entity10)

      sync_constants = build_sync_constants(reach_by_page, plt_with_unreached_user_entity, [])

      assert MapSet.member?(sync_constants.entity_types, Entity10)
      assert Entity10 in sync_constants.synced_types
      assert sync_constants.user_entity == Entity10
    end

    # A checking browser answers the user type's rules over the rows they read, as for any type it
    # holds.
    test "syncs the types the user type's rules read when a page checking permissions reads the session user",
         %{module_info_plt: module_info_plt} do
      reach_by_page = mentioning_reach([Entity4], true, true)
      plt_with_path_user_entity = with_user_entity(module_info_plt, PathPolicyEntity)

      synced_types =
        build_sync_constants(reach_by_page, plt_with_path_user_entity, []).synced_types

      for synced_type <- [
            RoleGrant,
            Entity17,
            PolicyEntity,
            PathPolicyEntity,
            ParentPolicyEntity,
            DelegationPolicyEntity
          ] do
        assert synced_type in synced_types
      end
    end

    test "leaves the user type out of the synced types when no page reads the session user", %{
      module_info_plt: module_info_plt
    } do
      reach_by_page = mentioning_reach([Entity4], false)

      refute UserEntity in build_sync_constants(reach_by_page, module_info_plt, []).synced_types
    end

    test "syncs no user type for a page reading the session user when the data model designates none",
         %{module_info_plt: module_info_plt} do
      reach_by_page = mentioning_reach([Entity4], false, true)
      plt_without_user_entity = without_user_entity(module_info_plt)

      assert build_sync_constants(reach_by_page, plt_without_user_entity, []).synced_types == [
               Entity4
             ]
    end

    # No user entity type, no grant store, but a page checking permissions still reads the rules'
    # rows.
    test "syncs the types the rules read, without the grant type, when the data model designates no user entity type",
         %{module_info_plt: module_info_plt} do
      reach_by_page = mentioning_reach([PathPolicyEntity], true)
      plt_without_user_entity = without_user_entity(module_info_plt)

      assert build_sync_constants(reach_by_page, plt_without_user_entity, []).synced_types == [
               Entity17,
               PolicyEntity,
               PathPolicyEntity,
               ParentPolicyEntity,
               DelegationPolicyEntity
             ]
    end
  end

  describe "the data layer's reach through protocol implementations" do
    test "syncs a type only an implementation the page dispatches to names", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage1], call_graph, module_info_plt)
      constants = build_sync_constants(reach_by_page, module_info_plt, [])

      assert ImplEntity3 in constants.synced_types
      assert ImplEntity3 in constants.page_types[ImplPage1]
    end

    test "follows a relationship name only an implementation spells", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage1], call_graph, module_info_plt)
      constants = build_sync_constants(reach_by_page, module_info_plt, [])

      assert ImplEntity4 in constants.page_types[ImplPage1]
    end

    test "an implementation doesn't name the type it's written for", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage3], call_graph, module_info_plt)
      constants = build_sync_constants(reach_by_page, module_info_plt, [])

      refute ImplEntity1 in constants.synced_types
    end

    test "a query written in one piece in an implementation names its own type", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage4], call_graph, module_info_plt)
      constants = build_sync_constants(reach_by_page, module_info_plt, [])

      assert ImplEntity2 in constants.synced_types
    end

    test "a protocol an implementation calls doesn't name the types implementing it", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage5], call_graph, module_info_plt)
      constants = build_sync_constants(reach_by_page, module_info_plt, [])

      refute ImplEntity5 in constants.synced_types
    end

    test "reads nothing from the generated dispatch functions", %{
      module_info_plt: module_info_plt
    } do
      impl = Module.safe_concat(ImplProtocol, ImplStruct1)

      reach = %{
        mfas: [{ImplProtocol, :impl_for!, 1}],
        types: [],
        impl_mfas: [{impl, :__impl__, 1}]
      }

      reach_by_page =
        build_kept_page_reach([{ImplPage1, reach}], [], module_info_plt, PLT.start())

      assert reach_by_page[ImplPage1].atoms == MapSet.new()
    end

    test "counts a component only an implementation reaches for reading the session user", %{
      module_info_plt: module_info_plt
    } do
      reach = %{mfas: [], types: [], impl_mfas: [{SessionUserComponent, :template, 0}]}

      reach_by_page =
        build_kept_page_reach([{ImplPage1, reach}], [], module_info_plt, PLT.start())

      assert reach_by_page[ImplPage1].reads_session_user?
    end

    test "keeps the modules an implementation reaches apart from the ones the page names", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage3], call_graph, module_info_plt)
      impl = Module.safe_concat(ImplProtocol, ImplEntity1)

      assert impl in reach_by_page[ImplPage3].impl_modules
      refute ImplEntity1 in reach_by_page[ImplPage3].modules
    end

    test "makes a page whose only permission check is in an implementation a checking one", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage2], call_graph, module_info_plt)

      assert reach_by_page[ImplPage2].checks_permissions?
    end

    test "keeps the query an implementation writes", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage1], call_graph, module_info_plt)
      impl = Module.safe_concat(ImplProtocol, ImplStruct1)

      assert [%{line: 14, mfa: {^impl, :run, 1}, root: ImplEntity3}] =
               reach_by_page[ImplPage1].query_chains
    end

    test "passes a valid query an implementation writes", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page = derive_impl_reach([ImplPage1, ImplPage4], call_graph, module_info_plt)

      assert validate_query_chains!(reach_by_page, module_info_plt) == :ok
    end

    test "a refused query in an implementation fails the check", %{
      module_info_plt: module_info_plt
    } do
      reach = %{mfas: [], types: [], impl_mfas: [{QueryChainsModule1, :unknown_attribute, 0}]}

      reach_by_page =
        build_kept_page_reach([{ImplPage1, reach}], [], module_info_plt, PLT.start())

      assert_raise Hologram.CompileError, ~r/nonexistent/, fn ->
        validate_query_chains!(reach_by_page, module_info_plt)
      end
    end
  end

  describe "read_impl_mfas/3" do
    test "reads nothing for no MFAs" do
      assert read_impl_mfas(%{}, nil, nil) == %{}
    end

    test "leaves an implementation's own type out of what it names", %{
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      impl = Module.safe_concat(ImplProtocol, ImplEntity1)

      result = read_impl_mfas(%{key: [{impl, :run, 1}]}, call_graph, ir_plt)

      refute ImplEntity1 in result.key.names
      assert :label in result.key.atoms
    end

    test "names the root of a query written in one piece, its own type included", %{
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      impl = Module.safe_concat(ImplProtocol, ImplEntity2)

      result = read_impl_mfas(%{key: [{impl, :run, 1}]}, call_graph, ir_plt)

      assert ImplEntity2 in result.key.names
      assert [%{root: ImplEntity2}] = result.key.query_chains
    end

    test "reads the functions erlc inlined", %{
      module_info_plt: module_info_plt
    } do
      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      result = read_impl_mfas(%{key: [{Module52, :my_fun_1, 1}]}, call_graph, PLT.start())

      assert :first_helper in result.key.atoms
      assert :second_helper in result.key.atoms
      assert Entity2 in result.key.names
      assert [%{root: Entity2}] = result.key.query_chains
    end

    test "tells code that checks permissions", %{call_graph: call_graph, ir_plt: ir_plt} do
      impl = Module.safe_concat(ImplProtocol, ImplStruct2)

      result = read_impl_mfas(%{key: [{impl, :run, 1}]}, call_graph, ir_plt)

      assert result.key.checks_permissions?
    end

    test "tells code that doesn't check permissions", %{call_graph: call_graph, ir_plt: ir_plt} do
      impl = Module.safe_concat(ImplProtocol, ImplEntity1)

      result = read_impl_mfas(%{key: [{impl, :run, 1}]}, call_graph, ir_plt)

      refute result.key.checks_permissions?
    end

    test "tells code reaching a component that reads the session user", %{
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      result = read_impl_mfas(%{key: [{SessionUserComponent, :template, 0}]}, call_graph, ir_plt)

      assert result.key.reads_session_user?
    end
  end

  describe "fold_held_impls/5" do
    setup %{call_graph: call_graph} do
      split_graph =
        call_graph
        |> CallGraph.clone()
        |> CallGraph.remove_manually_ported_mfas()

      [split_graph: split_graph]
    end

    test "syncs what the implementation of a type reached only by a relationship name names", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)
      refute ImplEntity8 in build_sync_constants(base_reach, module_info_plt, []).synced_types

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)
      constants = build_sync_constants(reach, module_info_plt, [])

      assert ImplEntity8 in constants.synced_types
      assert ImplEntity8 in constants.page_types[ImplPage7]
    end

    test "syncs what an app's implementation for the struct of a held row's field names", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage9], call_graph, module_info_plt)

      {reach, walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      # This app's fixtures name Date in code every page gets, so the page's own walk enters the
      # implementation too. The walk's types are what an app without that relies on.
      for {types, _walk} <- walks[ImplPage9] do
        assert Date in types
      end

      assert ImplEntity15 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "reads nothing of an implementation Hologram ships for its own type", %{
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      mfa = {Inspect.Hologram.Entity.Metadata, :inspect, 2}

      assert %{key: read} = read_impl_mfas(%{key: [mfa]}, call_graph, ir_plt)

      assert read.atoms == MapSet.new()
      assert read.names == MapSet.new()
    end

    test "follows implementations until nothing new is named", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      assert ImplEntity11 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "an implementation doesn't sync the type it's written for", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage3], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      refute ImplEntity1 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "doesn't count a function of a protocol no code calls", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      refute ImplEntity9 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "doesn't count a protocol only the implementation of a type the page doesn't hold calls",
         %{
           call_graph: call_graph,
           ir_plt: ir_plt,
           module_info_plt: module_info_plt,
           split_graph: split_graph
         } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      refute ImplEntity10 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "counts a protocol only a plain struct's implementation calls on a held type", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage8], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      assert ImplEntity10 in build_sync_constants(reach, module_info_plt, []).synced_types
    end

    test "keeps the queries the implementations write", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      roots = MapSet.new(reach[ImplPage7].query_chains, & &1.root)

      assert ImplEntity8 in roots
      assert ImplEntity11 in roots
    end

    test "leaves the given reach without what it folded", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)

      {reach, _walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      refute ImplEntity8 in base_reach[ImplPage7].modules
      assert ImplEntity8 in reach[ImplPage7].modules
    end

    test "holds no type only the rules of a checking page read", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      reach_by_page = mentioning_reach([PathPolicyEntity], true)

      assert Entity17 in build_sync_constants(reach_by_page, module_info_plt, []).page_types[
               PageModule18
             ]

      {_reach, walks} = fold_held_impls(reach_by_page, %{}, split_graph, call_graph, ir_plt)

      refute walks[PageModule18]
             |> Map.keys()
             |> Enum.any?(&MapSet.member?(&1, Entity17))
    end

    test "holds no type no session may read", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      reach_by_page = mentioning_reach([ImplEntity6], false, false, [:hidden])

      assert ImplEntity12 in build_sync_constants(reach_by_page, module_info_plt, []).page_types[
               PageModule18
             ]

      {_reach, walks} = fold_held_impls(reach_by_page, %{}, split_graph, call_graph, ir_plt)

      refute walks[PageModule18]
             |> Map.keys()
             |> Enum.any?(&MapSet.member?(&1, ImplEntity12))
    end

    test "puts what a kept walk read on the page without walking it", %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      split_graph: split_graph
    } do
      base_reach = derive_impl_reach([ImplPage7], call_graph, module_info_plt)
      {_reach, walks} = fold_held_impls(base_reach, %{}, split_graph, call_graph, ir_plt)

      kept_walks =
        Map.new(walks, fn {page_module, walks_by_types} ->
          marked =
            Map.new(walks_by_types, fn {types, walk} ->
              read = %{walk.read | checks_permissions?: true}

              {types, %{walk | read: read}}
            end)

          {page_module, marked}
        end)

      {reach, returned} = fold_held_impls(base_reach, kept_walks, split_graph, call_graph, ir_plt)

      assert reach[ImplPage7].checks_permissions?
      assert returned == kept_walks
    end
  end

  describe "validate_query_chains!/2" do
    test "passes every page of the suite", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach(Reflection.list_pages(), call_graph, module_info_plt, [])

      assert validate_query_chains!(reach_by_page, module_info_plt) == :ok
    end

    test "checks the query a page's derived field writes, kept with the page", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach([PageModule24], call_graph, module_info_plt, [])

      assert [%{mfa: {PageModule24, :__derived_holders__, 0}, root: Entity16}] =
               reach_by_page[PageModule24].query_chains
    end

    test "leaves out the queries server code writes", %{
      call_graph: call_graph,
      module_info_plt: module_info_plt
    } do
      reach_by_page =
        derive_kept_reach([PageModule25], call_graph, module_info_plt, [])

      assert reach_by_page[PageModule25].query_chains == []
    end

    test "refuses a kept page's query", %{module_info_plt: module_info_plt} do
      chain = %{
        bare?: false,
        db_read: nil,
        final_sort?: false,
        line: 1,
        mfa: {PageModule18, :template, 0},
        root: Entity1,
        start: Entity1,
        steps: []
      }

      reach_by_page =
        update_in(mentioning_reach([], false)[PageModule18].query_chains, &[chain | &1])

      assert_raise Hologram.CompileError,
                   ~r/reads Hologram\.Test\.Fixtures\.Entity\.Module1, which declares no allow lines/,
                   fn ->
                     validate_query_chains!(reach_by_page, module_info_plt)
                   end
    end
  end

  describe "build_sync_constants_js/1" do
    test "renders the policy digest the sync constants carry" do
      sync_constants = %{@empty_sync_constants | policy_digest: "my_policy_digest"}

      assert build_sync_constants_js(sync_constants) ==
               ~s/globalThis.Hologram.sync = {dataModelDigest: "my_data_model_digest", expandedRoles: {}, lazyTypes: [], model: {}, policyDigest: "my_policy_digest", protocolVersion: #{Frame.protocol_version()}, syncedTypes: [], userEntity: null};/
    end

    test "renders the data model digest the sync constants carry" do
      assert build_sync_constants_js(@empty_sync_constants) ==
               ~s/globalThis.Hologram.sync = {dataModelDigest: "my_data_model_digest", expandedRoles: {}, lazyTypes: [], model: {}, policyDigest: null, protocolVersion: #{Frame.protocol_version()}, syncedTypes: [], userEntity: null};/
    end

    # Spelled as the model's keys are, which is how a query term names its entity type.
    test "renders the entity types sync sends rows of" do
      sync_constants = %{@empty_sync_constants | synced_types: [Entity15, Entity16]}

      assert build_sync_constants_js(sync_constants) =~
               ~s/syncedTypes: ["Hologram.Test.Fixtures.Entity.Module15","Hologram.Test.Fixtures.Entity.Module16"], /
    end

    # Spelled as the model's keys are, which is how a query term names its entity type.
    test "renders the entity types sync sends only the rows queries read" do
      sync_constants = %{
        @empty_sync_constants
        | lazy_types: [Entity16],
          synced_types: [Entity15, Entity16]
      }

      assert build_sync_constants_js(sync_constants) =~
               ~s/lazyTypes: ["Hologram.Test.Fixtures.Entity.Module16"], /
    end

    # Spelled as the model's keys are, which is how a query term names its entity type.
    test "renders the user entity type the sync constants carry" do
      sync_constants = %{@empty_sync_constants | user_entity: UserEntity}

      assert build_sync_constants_js(sync_constants) =~
               ~s/userEntity: "Hologram.Test.Fixtures.Entity.Module14"};/
    end

    # A client asked whether a user holds a global role refuses an unknown one by these keys and
    # looks for every module carrying the one asked about.
    test "renders the global roles with the modules carrying each" do
      sync_constants = %{@empty_sync_constants | role_modules: [RoleModule1, RoleModule2]}

      assert build_sync_constants_js(sync_constants) ==
               ~s/globalThis.Hologram.sync = {dataModelDigest: "my_data_model_digest", expandedRoles: {"Hologram.Test.Fixtures.Role.Module1":["Hologram.Test.Fixtures.Role.Module1","Hologram.Test.Fixtures.Role.Module2"],"Hologram.Test.Fixtures.Role.Module2":["Hologram.Test.Fixtures.Role.Module2"]}, lazyTypes: [], model: {}, policyDigest: null, protocolVersion: #{Frame.protocol_version()}, syncedTypes: [], userEntity: null};/
    end

    defmodule BigFloatLiteral do
      use Hologram.Entity

      derived :cap, :float, fn -> 28_097_012_775_158_772_737 end
    end

    defmodule BigIntegerBoard do
      use Hologram.Entity

      attribute :n, :integer, in: 0..9_007_199_254_740_993

      relationship :cards, [Hologram.CompilerTest.BigIntegerCard], inverse: board

      derived :cap, :integer, fn -> 9_007_199_254_740_993 end

      derived :many_cards, [Hologram.CompilerTest.BigIntegerCard], fn cards ->
        take(cards, 9_007_199_254_740_993)
      end

      derived :over, :boolean, fn n -> query(n > 9_007_199_254_740_993) end

      allow :read, when: n == 9_007_199_254_740_993
    end

    defmodule BigIntegerCard do
      use Hologram.Entity

      relationship :board, BigIntegerBoard, optional: true

      allow :read
    end

    @tag :tmp_dir
    test "renders a model that gives the client an entity type's field names in the server's order",
         %{tmp_dir: tmp_dir} do
      put_derived_definitions([Entity32, Entity33])

      # The first has an inverse, the second a to-one relationship, and both have derived fields.
      entity_types = [Entity32, Entity33]
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new(entity_types)}

      data_layer_url = import_url("assets/js/data_layer.mjs")

      setup_js = """
      const {default: DataLayer} = await import("#{data_layer_url}");
      #{build_sync_constants_js(sync_constants)}
      DataLayer.prepareRuntime();
      """

      caller =
        compile_erlang("""
        -module(compiler_test_entity_field_names).
        -export([run/1]).
        run(X) -> X.
        """)

      calls =
        for type <- entity_types do
          type_js = "Type.alias(#{inspect(inspect(type))})"
          {:run, [{:js, ~s/Type.bitstring(ERTS.structFieldNames(#{type_js}).join(","))/}]}
        end

      expected = Enum.map(entity_types, &{:ok, Enum.join(struct_fields(&1), ",")})

      assert run_js(caller, calls, tmp_dir, setup_js: setup_js) == expected
    end

    test "marks a big integer literal wherever a rule or a derived field holds one" do
      put_derived_definitions([BigIntegerBoard])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BigIntegerBoard, BigIntegerCard])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"cap":{"definition":{"value":{"$integer":"9007199254740993"}}/
             )

      assert String.contains?(js, ~s/["n",">",{"$integer":"9007199254740993"}]/)
      assert String.contains?(js, ~s/"take":{"$integer":"9007199254740993"}/)
      assert String.contains?(js, ~s/["n","==",{"$integer":"9007199254740993"}]/)
    end

    test "spells a big integer bound of an in constraint as text" do
      put_derived_definitions([BigIntegerBoard])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BigIntegerBoard, BigIntegerCard])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"n":{"in":{"first":0,"last":"9007199254740993","step":1}/)
    end

    # The build hands over the float the server compares with rather than the integer's digits.
    test "renders an integer a float derived field holds as the server's float" do
      put_derived_definitions([BigFloatLiteral])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([BigFloatLiteral])}

      float_js = Jason.encode!(2.809_701_277_515_877e19)

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"cap":{"definition":{"value":#{float_js}},/)
    end

    # A client computes a derived field itself, from the definition the build resolved - spelled in
    # the shapes its query kernel reads, values as the wire spells them.
    test "renders a derived field holding a value with its declared type and its definition" do
      put_derived_definitions([Entity32, Entity34])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity34])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"active":{"definition":{"condition":[["score",">",0],["score","<",3]]},/ <>
                 ~s/"kind":"scalar","type":"boolean","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"badge":{"definition":{"else":{"value":null},"if":[["score",">=",3]],/ <>
                 ~s/"then":{"value":"top"}},"kind":"scalar","type":"string","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"display_name":{"definition":{"concat":[{"name":"nickname"},{"value":" ("},/ <>
                 ~s/{"name":["channel","name"]},{"value":")"}]},"kind":"scalar","type":"string","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"featured":{"definition":{"condition":[{"or":[[["score","not_in",[0]]],/ <>
                 ~s/[["nickname","==","lead"]]]}]},"kind":"scalar","type":"boolean","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"ranked":{"definition":{"condition":[{"or":[[["score","in",[1,2]]],/ <>
                 ~s/[[["channel","name"],"in",["general"]],["score",">",-1]]]}]},/ <>
                 ~s/"kind":"scalar","type":"boolean","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"top_score":{"definition":{"value":10},"kind":"scalar","type":"integer","values":null}/
             )
    end

    test "renders a derived enum with its labels, its values and the values compared with it spelled as labels" do
      put_derived_definitions([Entity34, Entity39])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity39])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"tier":{"definition":{"else":{"else":{"value":"bronze"},"if":[["score",">",5]],/ <>
                 ~s/"then":{"value":"silver"}},"if":[["score",">",10]],"then":{"value":"gold"}},/ <>
                 ~s/"kind":"scalar","type":"enum","values":["gold","silver","bronze"]}/
             )

      assert String.contains?(
               js,
               ~s/"gold":{"definition":{"condition":[["tier","==","gold"]]},/ <>
                 ~s/"kind":"scalar","type":"boolean","values":null}/
             )
    end

    test "renders a derived field's query with the owner and the chain its rows are read from" do
      put_derived_definitions([Entity37, Entity38])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity37])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"unread_count":{"definition":{"query":{"cardinality":"count",/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module38",/ <>
                 ~s/"filter":[["created_at",">",{"attribute":{"name":"last_read_at","outer":1}}]],/ <>
                 ~s/"include":{},"skip":null,"sort":[],/ <>
                 ~s/"source":{"chain":["messages"],"owner":"Hologram.Test.Fixtures.Entity.Module37"},/ <>
                 ~s/"take":null}},"kind":"scalar","type":"integer","values":null}/
             )

      assert String.contains?(
               js,
               ~s/"authored_messages":{"definition":{"query":{"cardinality":"set",/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module38","filter":[],/ <>
                 ~s/"include":{"author":{"cardinality":"set","entity":"Hologram.Test.Fixtures.Entity.Module1",/ <>
                 ~s/"filter":[],"include":{},"skip":null,"sort":[],"take":null}},/ <>
                 ~s/"skip":null,"sort":[["id","asc"]],/ <>
                 ~s/"source":{"chain":["messages"],"owner":"Hologram.Test.Fixtures.Entity.Module37"},/ <>
                 ~s/"take":null}},"entity":"Hologram.Test.Fixtures.Entity.Module38","kind":"set"}/
             )
    end

    test "renders a derived set's order and bounds" do
      put_derived_definitions([Entity37, Entity38])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity37])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"recent_messages":{"definition":{"query":{"cardinality":"set",/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module38","filter":[],"include":{},/ <>
                 ~s/"skip":null,"sort":[["created_at","desc"],["id","asc"]],/ <>
                 ~s/"source":{"chain":["messages"],"owner":"Hologram.Test.Fixtures.Entity.Module37"},/ <>
                 ~s/"take":3}},"entity":"Hologram.Test.Fixtures.Entity.Module38","kind":"set"}/
             )
    end

    test "renders a derived set an if chooses and one holding nil" do
      put_derived_definitions([Entity37, Entity38])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity37])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"nothing":{"definition":{"value":null},/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module38","kind":"set"}/
             )

      assert String.contains?(
               js,
               ~s/"picked":{"definition":{"else":{"query":{"cardinality":"set",/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module38","filter":[],"include":{},/ <>
                 ~s/"skip":null,"sort":[["id","asc"]],/ <>
                 ~s/"source":{"chain":["messages","channel","messages"],/ <>
                 ~s/"owner":"Hologram.Test.Fixtures.Entity.Module37"},"take":null}},/ <>
                 ~s/"if":[["name","==","general"]],/ <>
                 ~s/"then":{"query":{"cardinality":"set","entity":"Hologram.Test.Fixtures.Entity.Module38",/ <>
                 ~s/"filter":[],"include":{},"skip":null,"sort":[["id","asc"]],/ <>
                 ~s/"source":{"chain":["messages"],"owner":"Hologram.Test.Fixtures.Entity.Module37"},/ <>
                 ~s/"take":1}}},"entity":"Hologram.Test.Fixtures.Entity.Module38","kind":"set"}/
             )
    end

    test "renders a derived row and a quantifier reaching the owner from inside a query" do
      put_derived_definitions([Entity32, Entity40])

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity32, Entity40])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"first_message":{"definition":{"query":{"cardinality":"one",/ <>
                 ~s/"entity":"Hologram.Test.Fixtures.Entity.Module33","filter":[],"include":{},/ <>
                 ~s/"skip":null,"sort":[["position","asc"],["id","asc"]],/ <>
                 ~s/"source":{"chain":["messages"],"owner":"Hologram.Test.Fixtures.Entity.Module32"},/ <>
                 ~s/"take":null}},"entity":"Hologram.Test.Fixtures.Entity.Module33","kind":"one"}/
             )

      assert String.contains?(
               js,
               ~s/"filter":[{"filter":[["c","==",{"attribute":{"name":"name","outer":2}}]],/ <>
                 ~s/"quantifier":"any","source":["tags"]}]/
             )
    end

    # A build declaring no entity type says null, so no client of it asks to sync.
    test "renders null when the sync constants carry no data model digest" do
      sync_constants = %{@empty_sync_constants | data_model_digest: nil}

      assert build_sync_constants_js(sync_constants) == "globalThis.Hologram.sync = null;"
    end

    # The verdict entry the build bakes for the given operation, reading the given types.
    defp verdict_entry_js(entity_type, operation, read_types) do
      reads_js = Enum.map_join(read_types, ",", &~s/"#{inspect(&1)}"/)
      key = Hologram.Policy.verdict_key(entity_type, operation)

      ~s/{"reads":[#{reads_js}],"verdict":"#{key}"}/
    end

    defp sync_constants_js_for(entity_type) do
      build_sync_constants_js(%{@empty_sync_constants | entity_types: MapSet.new([entity_type])})
    end

    defmodule BakedBoard do
      use Hologram.Entity

      relationship :cards, [Hologram.CompilerTest.BakedCard], inverse: board

      derived :top_cards, [Hologram.CompilerTest.BakedCard], fn cards ->
        cards
        |> sort(rank: :desc)
        |> take(2)
      end

      allow :read, when: any(card <- top_cards, card.rank == 1)
    end

    defmodule BakedCard do
      use Hologram.Entity

      attribute :rank, :integer

      relationship :board, BakedBoard, optional: true

      allow :read
    end

    defmodule BakedChangedBoard do
      use Hologram.Entity

      attribute :title, :string

      relationship :cards, [Hologram.CompilerTest.BakedCard]

      derived :top_cards, [Hologram.CompilerTest.BakedCard], fn cards -> take(cards, 2) end

      allow :read
      allow :update, when: any(card <- top_cards, card.rank == 1) and new(title) == "x"
    end

    defmodule BakedProject do
      use Hologram.Entity

      attribute :name, :string
      attribute :starts_at, :datetime

      relationship :members, [Hologram.CompilerTest.BakedMember], inverse: project

      allow :read, when: any(member <- members, member.user_id == user_id())
      allow :update, when: any(member <- members, any(label <- member.labels, label.name == name))

      allow :update,
        as: :archive,
        only: [name],
        when:
          none(
            member <- members,
            member.seat == :full and member.joined_at > ^~U[2026-01-01 00:00:00Z]
          )

      allow :update,
        as: :publish,
        only: [name],
        when:
          any(
            member <- members,
            starts_at > ^~U[2026-01-01 00:00:00Z] and
              member.user.created_at > ^~U[2026-01-01 00:00:00Z]
          )

      allow :update,
        as: :close,
        only: [name],
        when:
          any(
            member <- members,
            any(other <- members, other.joined_at > ^~U[2026-01-01 00:00:00Z])
          )

      allow :delete, when: name == "draft" or none(members)

      allow :update,
        as: :share,
        only: [name],
        when: any(member <- members, none(label <- member.labels, label.name == "x"))
    end

    defmodule BakedMember do
      use Hologram.Entity

      attribute :joined_at, :datetime
      attribute :seat, :enum, values: [:viewer, :full]

      relationship :labels, [Hologram.CompilerTest.BakedLabel]
      relationship :project, BakedProject, optional: true
      relationship :user, Hologram.Test.Fixtures.Entity.Module14, optional: true

      allow :read
    end

    defmodule BakedLabel do
      use Hologram.Entity

      attribute :name, :string

      allow :read
    end

    defmodule BakedDefaults do
      use Hologram.Entity

      attribute :big, :integer, default: 9_007_199_254_740_993
      attribute :day, :date, default: ~D[2031-02-03]
      attribute :negative_zero, :float, default: -0.0
      attribute :ratio, :float, default: 5.0
      attribute :small, :integer, default: 5
      attribute :status, :enum, values: [:draft, :"in review"], default: :"in review"
      attribute :text, :string, default: "a\"b\\c\nd<e"
      attribute :time, :time, default: ~T[04:05:06.789]

      attribute :zoned_at, :datetime,
        default: %DateTime{
          year: 2031,
          month: 2,
          day: 3,
          hour: 4,
          minute: 5,
          second: 6,
          microsecond: {0, 0},
          time_zone: "Europe/Warsaw",
          zone_abbr: "CET",
          utc_offset: 3600,
          std_offset: 0
        }

      allow :read
    end

    defmodule BakedReport do
      use Hologram.Entity

      attribute :reviewed, :boolean, server_only: true
      attribute :title, :string

      allow :read, when: reviewed == true or title == "x"
    end

    defmodule BakedReportNote do
      use Hologram.Entity

      relationship :report, BakedReport, optional: true

      allow :read, when: report.reviewed == true
    end

    defmodule BakedServerOnlyDefault do
      use Hologram.Entity

      attribute :label, :string, default: "label-default"
      attribute :note, :string, optional: true, server_only: true
      attribute :token, :string, default: "token-default", server_only: true

      allow :read
    end

    defmodule BakedServerOnlyConstraints do
      use Hologram.Entity

      attribute :code, :string, server_only: true, unique: true
      attribute :label, :string, max_length: 10
      attribute :pin, :string, format: ~r/^[0-9]+$/, min_length: 4, server_only: true
      attribute :rank, :integer, max: 9, min: 1, optional: true, server_only: true
      attribute :slug, :string
      attribute :suffix, :string, server_only: true

      unique [slug, suffix]

      allow :read
    end

    defmodule BakedFormats do
      use Hologram.Entity

      attribute :callout, :string, format: ~r/a(?C1)b/
      attribute :exported, :string, format: ~r/x/E
      attribute :unicode, :string, format: ~r/é\d+/u

      allow :read
    end

    defmodule BakedDefaultMinLength do
      use Hologram.Entity

      attribute :code, :string, length: 3
      attribute :count, :integer
      attribute :note, :string, min_length: 0
      attribute :secret, :string, server_only: true
      attribute :title, :string

      allow :read
    end

    defmodule BakedSharedProject do
      use Hologram.Entity

      attribute :name, :string
      attribute :title, :string

      relationship :labels, [Hologram.CompilerTest.BakedLabel]

      allow :read
      allow :update, except: [name], when: none(labels)
    end

    defmodule BakedSecretBoard do
      use Hologram.Entity

      attribute :code, :string, server_only: true

      relationship :notes, [Hologram.CompilerTest.BakedSecretNote], inverse: board

      allow :read, as: :peek_note, when: any(note <- notes, note.secret == "secret-x")

      allow :read,
        as: :peek_tag,
        when: any(note <- notes, any(tag <- note.tags, tag.label == "secret-y"))

      allow :read, as: :peek_code, when: any(note <- notes, code == "secret-w")

      allow :read,
        as: :peek_title,
        when: any(note <- notes, note.title == "t" or note.secret == "secret-z")

      allow :read, as: :peek_path, when: any(note <- notes, note.board.code != "secret-v")

      allow :read,
        as: :peek_name,
        when: any(note <- notes, any(tag <- note.tags, tag.name == code))
    end

    defmodule BakedSecretNote do
      use Hologram.Entity

      attribute :secret, :string, server_only: true
      attribute :title, :string

      relationship :board, BakedSecretBoard, optional: true
      relationship :tags, [Hologram.CompilerTest.BakedSecretTag], inverse: note

      allow :read
    end

    defmodule BakedSecretTag do
      use Hologram.Entity

      attribute :label, :string, server_only: true
      attribute :name, :string

      relationship :note, BakedSecretNote, optional: true

      allow :read
    end

    defmodule BakedHiddenProject do
      use Hologram.Entity

      attribute :archived, :boolean

      allow :update
    end

    defmodule BakedHiddenTask do
      use Hologram.Entity

      relationship :project, BakedHiddenProject, optional: true

      allow :read, when: project.archived == false
    end

    # Every admitted attribute type in one entry, since a value's type is not recoverable from
    # the value itself - the client reads a date, an enum and a uuid apart only by what this says.
    test "injects the attribute types the client reads rows by" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity4])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/model: {"Hologram.Test.Fixtures.Entity.Module4":{"attributes":{"a":"date",/ <>
                 ~s/"b":"datetime","c":"enum","created_at":"datetime","d":"float","id":"id",/ <>
                 ~s/"server_created_at":"datetime","server_created_seq":"integer","server_updated_at":"datetime","server_updated_seq":"integer",/ <>
                 ~s/"updated_at":"datetime"},"constraints":{},"creatorRoles":[],/ <>
                 ~s/"defaults":{"c":Type.atom("x")},"derived":{},/ <>
                 ~s/"enumValues":{"c":["x","y"]},"expandedRoles":{},"frameworkFields":[],"inverses":{},/ <>
                 ~s/"operations":["create","delete","grant_role","read","read_roles",/ <>
                 ~s/"revoke_role","update"],"policy":{},/ <>
                 ~s/"relationships":{},"roles":[],"serverOnly":[],"verdicts":{}}}/
             )
    end

    # The client refuses an undeclared role with the server's own sentence, from this list.
    test "names a type's declared roles, sorted" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([PolicyEntity])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"roles":["editor","maintainer","owner","viewer"],/)
    end

    # A role check looks for every role carrying the one asked about, from this map - owner
    # extends editor, so an owner holds editor and not the other way round.
    test "names the roles carrying each declared role, sorted" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([PolicyEntity])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"expandedRoles":{"editor":["editor","owner"],"maintainer":["maintainer"],/ <>
                 ~s/"owner":["owner"],"viewer":["viewer"]},/
             )
    end

    # The client refuses an operation nothing declares with the server's own sentence, from this
    # list - the framework's seven and the type's own, whether or not the build checks permissions
    # (a type declaring nothing renders the seven alone, asserted with the whole entry in "injects
    # the attribute types the client reads rows by").
    test "names the operations a type can be asked about, sorted" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([PolicyEntity])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"operations":["archive","create","delete","grant_role","publish","read",/ <>
                 ~s/"read_roles","revoke_role","update"],/
             )
    end

    # A name is a key of the policy, as an operation is, so the client asks it the same way and
    # refuses a name nothing carries with the same sentence.
    test "bakes a named line under its name and names it among the operations" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([NamedChannel])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"operations":["archive","create","delete","grant_role","read","read_roles",/ <>
                 ~s/"revoke_role","update"],/
             )

      assert String.contains?(
               js,
               ~s/"policy":{"archive":[{"predicates":[["owner_id","==",{"actor":true}]]/
             )
    end

    test "bakes a rule reading the row after the change with its clauses as written" do
      js = sync_constants_js_for(ChangedTask)

      assert String.contains?(
               js,
               ~s/{"new":{"predicates":[["status","==","pending"],/ <>
                 ~s/[{"name":"status","outer":1},"==","approved"]]},/ <>
                 ~s/"predicates":[["status","==","pending"]],"to":/
             )
    end

    test "bakes a role asked of the row after the change" do
      js = sync_constants_js_for(ChangedTask)

      assert String.contains?(
               js,
               ~s/{"new":{"predicates":[{"hasRole":[["project"],/ <>
                 ~s/"#{inspect(ChangedProject)}",["member"]]}]},"predicates":[]/
             )
    end

    test "bakes both parents' role checks under a move's name" do
      js = sync_constants_js_for(ChangedTask)
      role = ~s/["project"],"#{inspect(ChangedProject)}",["member"]/

      assert String.contains?(
               js,
               ~s/"move":[{"new":{"predicates":[{"hasRole":[#{role}]}]},"predicates":[],/ <>
                 ~s/"to":[["rel",#{role}]],"via":null}]/
             )
    end

    test "bakes an operation asked of the row the row after the change leads to" do
      js = sync_constants_js_for(ChangedTask)

      assert String.contains?(
               js,
               ~s/{"new":{"predicates":[{"can":["read",["project"]]}]},"predicates":[]/
             )
    end

    test "bakes the names update lines carry" do
      js = sync_constants_js_for(ChangedTask)

      assert String.contains?(js, ~s/"updateNames":["approve","move"]/)
    end

    test "bakes no update names for a type with none" do
      js = sync_constants_js_for(ChangedProject)

      refute String.contains?(js, ~s/"updateNames"/)
    end

    # A field key is spelled the way a per-role key is, so the client asks a field the way it asks a
    # role.
    test "bakes a field-limited line under each field it covers" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([LimitedChannel])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"update:tags":[{"predicates":[["archived","==",false]]/)
      assert String.contains?(js, ~s/"update:topic":[{"predicates":[["archived","==",false]]/)
    end

    # The client writes a creator's grants itself as it creates the row, so the build names which
    # roles those are - a type declaring none renders an empty list, asserted with the whole entry
    # in "injects the attribute types the client reads rows by".
    test "names the roles a creator takes, sorted" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([PolicyEntity])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"creatorRoles":["maintainer","owner"],/)
    end

    # The client judges a written value by these, so the name a violation is reported under is the
    # name the build writes - min_length, not the camelCase of its neighbours.
    test "injects the declared constraints under the option names a violation names" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"bio":{"max_length":10,"min_length":1,"optional":true},/)
      assert String.contains?(js, ~s/"country_code":{"length":2,"optional":true},/)
      assert String.contains?(js, ~s/"username":{"max_length":8,"min_length":3,"optional":true}/)
    end

    # A bound is the literal the declaration wrote, and rating declares both spellings of the same
    # number on one attribute - a float attribute takes `min: 0` beside `max: 5.0`, which the wire
    # would spell alike and the term encoder keeps apart.
    test "injects a numeric bound as the encoded term its literal builds" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"count":{"max":10,"min":1},/
             )

      assert String.contains?(
               js,
               ~s/"rating":{"max":Type.float(5.0),"min":0,"optional":true},/
             )
    end

    test "injects a temporal bound as the encoded struct its literal builds" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"released_on":{"max":Type.map([[Type.atom("__struct__"), Type.atom("Elixir.Date")], / <>
                 ~s/[Type.atom("calendar"), Type.atom("Elixir.Calendar.ISO")], / <>
                 ~s/[Type.atom("day"), 31], [Type.atom("month"), 12], / <>
                 ~s/[Type.atom("year"), 2030]]),"optional":true}/
             )
    end

    # A compiled pattern exists only inside the runtime that compiled it, so what travels is what
    # compiles into one - the source, the options it was written with and the parsed pattern.
    test "injects a declared format as its source, its options and its parsed form" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"handle":{"format":{"opts":Type.list([]),"parsed":[0,[[8,0],[2,1,null,0,[3,0,[[4,97,122],"_"]]],[8,1]]],"source":"^[a-z_]+$"},"min_length":3,"optional":true},/
             )
    end

    # Not every compile option is a NAME: ~r/@/s reads back as [:dotall, {:newline, :anycrlf}],
    # and a tuple has none to write - which is why the options travel as the term they are.
    test "injects a declared format's options as the term the declaration held" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"email":{"format":{"opts":Type.list([Type.atom("dotall"), / <>
                 ~s/Type.tuple([Type.atom("newline"), Type.atom("anycrlf")])]),/ <>
                 ~s/"parsed":[0,[[25,"skipsStartInsideCrlf"],"@"]],"source":"@"},/ <>
                 ~s/"min_length":1,"optional":true},/
             )
    end

    test "injects the parsed form of a declared format with the E modifier" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([BakedFormats])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"exported":{"format":{"opts":Type.list([Type.atom("export")]),"parsed":"x","source":"x"},/
             )
    end

    # The build goes on, since the server still checks the attribute.
    test "leaves out the parsed form of a declared format the parser doesn't handle" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([BakedFormats])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"callout":{"format":{"opts":Type.list([]),"source":"a(?C1)b"},/
             )
    end

    # The step travels with the ends: 0..100//5 admits 5 and refuses 7, so a client told only
    # where the range starts and stops would answer differently from the server.
    test "injects a declared range as its ends and its step" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity10])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"percent":{"in":{"first":0,"last":100,"step":5},"optional":true},/
             )

      assert String.contains?(
               js,
               ~s/"priority":{"in":{"first":1,"last":5,"step":1},"optional":true},/
             )
    end

    test "injects the uniqueness a declaration asks for" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity19])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"constraints":{"code":{"max_bytes":2692,"min_length":1,"optional":true,"unique":true},/ <>
                 ~s/"slug":{"max_bytes":2692,"min_length":1,"unique":true}}/
             )
    end

    # The bound is no declaration option: the server works it out from the keys the type
    # declares, so a key's string carries it whether or not it declares anything else.
    test "injects the byte bound a key puts on its strings" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity52])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"constraints":{"position":{"optional":true},"slug":{"max_bytes":2665,"min_length":1}}/
             )
    end

    # A key's bound on the string beside a server-only one stays the bound the server judges it by.
    test "leaves out the constraints of a server-only attribute" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedServerOnlyConstraints])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"constraints":{"label":{"max_length":10,"min_length":1},"slug":{"max_bytes":1335,"min_length":1}}/
             )
    end

    # A text attribute declaring no length rule is judged by the validator's min_length of 1, so the
    # client is handed that bound as if it were declared. An attribute holding no option at all, a
    # server-only one included, is left out.
    test "injects the min_length a text attribute is judged by when it declares none" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedDefaultMinLength])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"constraints":{"code":{"length":3},"note":{"min_length":0},"title":{"min_length":1}}/
             )
    end

    # A default is the literal the declaration wrote, so it travels as the term that literal
    # becomes in transpiled code rather than as the way the wire spells the same value - a struct
    # built on the client holds what was declared, and `default: 5` and `default: 5.0` are two
    # different things to hold.
    test "injects the declared defaults as encoded terms" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity4])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"defaults":{"c":Type.atom("x")}/)
    end

    test "injects a default of every type" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([BakedDefaults])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"defaults":{"big":9007199254740993n,/ <>
                 ~s/"day":Type.map([[Type.atom("__struct__"), Type.atom("Elixir.Date")], / <>
                 ~s/[Type.atom("calendar"), Type.atom("Elixir.Calendar.ISO")], / <>
                 ~s/[Type.atom("day"), 3], [Type.atom("month"), 2], [Type.atom("year"), 2031]]),/ <>
                 ~s/"negative_zero":Type.float(-0.0),"ratio":Type.float(5.0),"small":5,/ <>
                 ~s/"status":Type.atom("in review"),/ <>
                 ~S/"text":Type.bitstring("a\"b\\c\nd\u{3C}e"),/ <>
                 ~s/"time":Type.map([[Type.atom("__struct__"), Type.atom("Elixir.Time")], / <>
                 ~s/[Type.atom("calendar"), Type.atom("Elixir.Calendar.ISO")], / <>
                 ~s/[Type.atom("hour"), 4], [Type.atom("microsecond"), Type.tuple([789000, 3])], / <>
                 ~s/[Type.atom("minute"), 5], [Type.atom("second"), 6]]),/ <>
                 ~s/"zoned_at":Type.map([[Type.atom("__struct__"), Type.atom("Elixir.DateTime")], / <>
                 ~s/[Type.atom("calendar"), Type.atom("Elixir.Calendar.ISO")], / <>
                 ~s/[Type.atom("day"), 3], [Type.atom("hour"), 4], / <>
                 ~s/[Type.atom("microsecond"), Type.tuple([0, 0])], [Type.atom("minute"), 5], / <>
                 ~s/[Type.atom("month"), 2], [Type.atom("second"), 6], [Type.atom("std_offset"), 0], / <>
                 ~s/[Type.atom("time_zone"), Type.bitstring("Europe\/Warsaw")], / <>
                 ~s/[Type.atom("utc_offset"), 3600], [Type.atom("year"), 2031], / <>
                 ~s/[Type.atom("zone_abbr"), Type.bitstring("CET")]])}/
             )
    end

    test "leaves out the default of a server-only attribute" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedServerOnlyDefault])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"defaults":{"label":Type.bitstring("label-default")}/)
      refute String.contains?(js, "token-default")
    end

    # A construction naming two of them reports the FIRST, so the order is the refusal's rather
    # than sorted - a client reporting the other would answer a question the server never got.
    test "injects the framework-owned attribute names of a job type, in the order they are refused" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([JobModule1])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"frameworkFields":["actor","actor_id","actor_kind","attempt","ended_at","error","node","scheduled_at","started_at","status"]/
             )
    end

    test "names the operations a job type can be asked about, the job ones among them" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([JobModule1])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"operations":["cancel","create","delete","grant_role","read","read_roles",/ <>
                 ~s/"revoke_role","update"],/
             )
    end

    test "injects a job type's actor relationship to the user entity type, and its inverse there" do
      put_derived_definitions([JobModule5, UserEntity])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([JobModule5, UserEntity])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"relationships":{"actor":{"optional":true,"toMany":false,"type":"Hologram.Test.Fixtures.Entity.Module14"}}/
             )

      assert String.contains?(
               js,
               ~s/"inverses":{"jobs":{"forward":"actor","reference":true,"sort":[],"toMany":true,"type":"Hologram.Test.Fixtures.Job.Module5"}}/
             )
    end

    test "injects the relationships with their target types, cardinality and optionality" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity3])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"relationships":{"a":{"optional":false,"sort":[],"toMany":true,"type":"Hologram.Test.Fixtures.Entity.Module2"},/ <>
                 ~s/"b":{"optional":true,"toMany":false,"type":"Hologram.Test.Fixtures.Entity.Module2"},/ <>
                 ~s/"c":{"optional":false,"toMany":false,"type":"Hologram.Test.Fixtures.Entity.Module1"}}/
             )
    end

    test "injects a to-many's declared order" do
      defmodule SortedToManyFixture do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module28

        relationship :messages, [Module28], sort: [position: :desc, body: :asc]
      end

      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([SortedToManyFixture])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"relationships":{"messages":{"optional":false,"sort":[["position","desc"],["body","asc"]],"toMany":true,"type":"Hologram.Test.Fixtures.Entity.Module28"}}/
             )
    end

    test "injects the inverses with what they reverse, their cardinality and their order" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([Entity26, Entity29])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"inverses":{"messages":{"forward":"channel","reference":true,"sort":[["position","asc"]],"toMany":true,"type":"Hologram.Test.Fixtures.Entity.Module28"},/ <>
                 ~s/"topic":{"forward":"channel","reference":true,"sort":[],"toMany":false,"type":"Hologram.Test.Fixtures.Entity.Module27"}}/
             )

      assert String.contains?(
               js,
               ~s/"inverses":{"messages":{"forward":"labels","reference":false,"sort":[],"toMany":true,"type":"Hologram.Test.Fixtures.Entity.Module28"}}/
             )
    end

    # The NAME travels while the value never does: a client that knows the attribute exists and
    # is not for it can say so, where one that never heard of it would answer nil.
    test "injects the names of the attributes a client may not have" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity15])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"serverOnly":["secret_note","token"]/)
    end

    # A bundle carries the model of the types its own queries reach and no others: a type a
    # client can never hold is one it is told nothing about, its attribute names included.
    test "injects nothing about a type the client can never hold" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity4])}

      js = build_sync_constants_js(sync_constants)

      refute String.contains?(js, "Hologram.Test.Fixtures.Entity.Module15")
      refute String.contains?(js, "secret_note")
    end

    # The rules a client checks permissions by, spelled the way the rows it checks them against
    # are spelled - a predicate value travels as the wire spells it.
    test "injects the rules a client checks permissions by" do
      entity_types = MapSet.new([PolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      # A predicate rule, a grant reference on the entity itself, one on its whole type and one on
      # a related row, and a delegating rule - one of each kind the evaluator has to read.
      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[["public","==",true]],"to":null,"via":null}/
             )

      assert String.contains?(
               js,
               ~s/"to":[["own",["viewer"]],["type","Hologram.Test.Fixtures.Policy.Module2",["admin"]]]/
             )

      assert String.contains?(
               js,
               ~s/"delete":[{"predicates":[],"to":[["rel",["parent"],"Hologram.Test.Fixtures.Policy.Module2",["admin"]]],"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"publish":[{"predicates":[],"to":null,"via":["publish",["parent"]]}]/
             )
    end

    # A member and its trailing comma, never a member plus whichever key follows it.
    test "bakes a grant lifecycle rule under its per-role key beside the bare one" do
      entity_types = MapSet.new([PolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      owner_rule = ~s/{"predicates":[],"to":[["own",["owner"]]],"via":null}/

      assert String.contains?(js, ~s/"grant_role":[#{owner_rule},#{owner_rule}],/)
      assert String.contains?(js, ~s/"grant_role:editor":[#{owner_rule}],/)
      assert String.contains?(js, ~s/"grant_role:owner":[#{owner_rule}],/)
    end

    # The acting user is named rather than carried: the client binds its own id when it evaluates
    # the rule.
    test "names the acting user in a rule that references them" do
      entity_types = MapSet.new([PolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"archive":[{"predicates":[["author_id","==",{"actor":true}]]/
             )
    end

    # A disjunction rides beside the triples as an object holding its alternatives, which is how
    # the evaluator tells it from a triple.
    test "bakes a condition holding a disjunction as an or clause" do
      entity_types = MapSet.new([DisjunctionPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"or":[[["author_id","==",{"actor":true}]],[["shared","==",true]]]}],"to":null,"via":null}]/
             )
    end

    test "bakes logged_in() as a clause of its own" do
      entity_types = MapSet.new([Hologram.Test.Fixtures.Policy.Module69, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"or":[[["public","==",true]],[{"loggedIn":true}]]}],"to":null,"via":null}]/
             )
    end

    test "bakes quantified conditions in the shape the query kernel's filters take" do
      put_derived_definitions([UserEntity])

      entity_types =
        MapSet.new([
          BakedProject,
          BakedMember,
          BakedLabel,
          Hologram.Test.Fixtures.Entity.Module14,
          RoleGrant
        ])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"filter":[["user_id","==",{"actor":true}]],"quantifier":"any","source":["members"]}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"update":[{"predicates":[{"filter":[{"filter":[["name","==",{"attribute":{"name":"name","outer":2}}]],"quantifier":"any","source":["labels"]}],"quantifier":"any","source":["members"]}],"to":null,"via":null}]/
             )
    end

    # A deciding quantifier renders as any other, since the rows a client holds of its set decide
    # what one row can, and the server's verdict answers its operation whole: the key the verdict is
    # sent under and the types whose unanswered writes make it stale. The read rule's any reads no
    # none or all, and the whole-row update rule none either, and every member and label is read by
    # everyone, so neither operation has a verdict. The publish line reads a member's user, which a
    # reader may not hold, so it has one too.
    test "bakes a deciding quantifier as it is and its operation's verdict key and reads" do
      put_derived_definitions([UserEntity])

      entity_types =
        MapSet.new([
          BakedProject,
          BakedMember,
          BakedLabel,
          Hologram.Test.Fixtures.Entity.Module14,
          RoleGrant
        ])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"delete":[{"predicates":[{"or":[[["name","==","draft"]],[{"filter":[],"quantifier":"none","source":["members"]}]]}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"share":[{"predicates":[{"filter":[{"filter":[["name","==","x"]],"quantifier":"none","source":["labels"]}],"quantifier":"any","source":["members"]}],"to":null,"via":null}]/
             )

      member_types = [BakedMember, BakedProject]
      label_types = [BakedLabel, BakedMember, BakedProject]
      user_types = [BakedMember, BakedProject, Hologram.Test.Fixtures.Entity.Module14]

      field_types = [
        BakedLabel,
        BakedMember,
        BakedProject,
        Hologram.Test.Fixtures.Entity.Module14
      ]

      verdicts_js =
        ~s/"verdicts":{"archive":#{verdict_entry_js(BakedProject, :archive, member_types)},/ <>
          ~s/"delete":#{verdict_entry_js(BakedProject, :delete, member_types)},/ <>
          ~s/"publish":#{verdict_entry_js(BakedProject, :publish, user_types)},/ <>
          ~s/"share":#{verdict_entry_js(BakedProject, :share, label_types)},/ <>
          ~s/"update:name":#{verdict_entry_js(BakedProject, {:update, :name}, field_types)}}/

      assert String.contains?(js, verdicts_js)

      assert String.contains?(
               js,
               ~s/"serverOnly":[],"verdicts":{}},"Hologram.CompilerTest.BakedProject"/
             )
    end

    # Every field but the name is covered by the one line, so each field's entry names one verdict,
    # which a row carries once.
    test "bakes the fields of an update the same lines cover as entries naming one verdict" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedSharedProject, BakedLabel, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      entry_js =
        verdict_entry_js(BakedSharedProject, {:update, :title}, [BakedLabel, BakedSharedProject])

      assert String.contains?(
               js,
               ~s/"verdicts":{"update:labels":#{entry_js},"update:title":#{entry_js}}/
             )

      refute String.contains?(js, ~s/"update:name":/)
    end

    # Only a workshop's owner and members read it, its benches and its tools' permits, so each of
    # the tool's operations reading one has a verdict, a create line only under its name.
    test "bakes the verdicts of operations reading related rows a reader may not hold" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types:
            MapSet.new([
              Hologram.Test.Fixtures.Policy.Module46,
              Hologram.Test.Fixtures.Policy.Module47,
              Hologram.Test.Fixtures.Policy.Module48,
              Hologram.Test.Fixtures.Policy.Module49,
              RoleGrant
            ])
      }

      js = build_sync_constants_js(sync_constants)

      tool = Hologram.Test.Fixtures.Policy.Module49
      workshop_types = [Hologram.Test.Fixtures.Policy.Module46]
      delegation_types = [RoleGrant, Hologram.Test.Fixtures.Policy.Module46]

      permit_types = [
        Hologram.Test.Fixtures.Policy.Module46,
        Hologram.Test.Fixtures.Policy.Module48,
        tool
      ]

      bench_types = [
        RoleGrant,
        Hologram.Test.Fixtures.Policy.Module46,
        Hologram.Test.Fixtures.Policy.Module47
      ]

      verdicts_js =
        ~s/"verdicts":{"delete":#{verdict_entry_js(tool, :delete, delegation_types)},/ <>
          ~s/"draft":#{verdict_entry_js(tool, :draft, workshop_types)},/ <>
          ~s/"read":#{verdict_entry_js(tool, :read, workshop_types)},/ <>
          ~s/"update":#{verdict_entry_js(tool, :update, workshop_types)},/ <>
          ~s/"update:bench":#{verdict_entry_js(tool, {:update, :bench}, permit_types)},/ <>
          ~s/"update:label":#{verdict_entry_js(tool, {:update, :label}, bench_types)}}/

      assert String.contains?(js, verdicts_js)
    end

    # A bounded set computed over the rows a client holds can hold rows the server's doesn't, so an
    # any over one leaves its operation to the verdict, which reads the rows the set is taken from.
    # What its condition compares stays off the bundle, since no client reads it.
    test "bakes the verdict key and the types read of an operation with an any over a derived set" do
      put_derived_definitions([BakedBoard])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedBoard, BakedCard, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"server":true}],"to":null,"via":null}]/
             )

      read_js = verdict_entry_js(BakedBoard, :read, [BakedBoard, BakedCard])

      assert String.contains?(js, ~s/"verdicts":{"read":#{read_js}}/)
    end

    # A rule reading the row after the change bakes its clauses as written under "new", where an any
    # over a derived set is the marker too.
    test "bakes an any over a derived set in a rule reading the row after the change as a marker" do
      put_derived_definitions([BakedChangedBoard])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedCard, BakedChangedBoard, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"update":[{"new":{"predicates":[{"server":true},[{"name":"title","outer":1},"==","x"]]},/ <>
                 ~s/"predicates":[{"server":true}],"to":null,"via":null}]/
             )
    end

    # No client holds a server-only value, so a predicate reading one is a marker the client answers
    # as unknown, its compared value left off the bundle. A stored attribute beside it in an
    # alternative stays a triple. The read verdict reads no type for the row's own attribute, which
    # no write of the client's can move, and the types along a path, without the rule's own.
    test "bakes a predicate on a server-only attribute as a marker" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedReport, BakedReportNote, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"or":[[{"server":true}],[["title","==","x"]]]}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"verdicts":{"read":#{verdict_entry_js(BakedReport, :read, [])}}/
             )

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[{"server":true}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"verdicts":{"read":#{verdict_entry_js(BakedReportNote, :read, [BakedReport])}}/
             )
    end

    # A quantifier's condition is read on the rows of its set, so a predicate in it reading a
    # server-only attribute - of the set's row, of a row a nested quantifier reads, of the row above
    # or of a row a path leads to - is the marker too, which the client answers as unknown on each
    # row, its compared value left off the bundle. So is one comparing a stored attribute with a
    # server-only one, from rows above. A stored attribute beside it in an alternative stays a
    # triple, which decides on a held row.
    test "bakes a quantifier's condition on a server-only attribute as a marker" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedSecretBoard, BakedSecretNote, BakedSecretTag, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      any_notes_js = fn filter_js ->
        ~s/{"predicates":[{"filter":[#{filter_js}],"quantifier":"any","source":["notes"]}],"to":null,"via":null}/
      end

      marker_js = ~s/{"server":true}/

      rules_js =
        Enum.join(
          [
            any_notes_js.(marker_js),
            any_notes_js.(~s/{"filter":[#{marker_js}],"quantifier":"any","source":["tags"]}/),
            any_notes_js.(marker_js),
            any_notes_js.(~s/{"or":[[["title","==","t"]],[#{marker_js}]]}/),
            any_notes_js.(marker_js),
            any_notes_js.(~s/{"filter":[#{marker_js}],"quantifier":"any","source":["tags"]}/)
          ],
          ","
        )

      assert String.contains?(js, ~s/"read":[#{rules_js}]}/)

      # Everyone may read the notes and tags, so an any over them decides nothing by itself, and
      # each line's verdict stands only because its condition reads a server-only attribute.
      notes_types = [BakedSecretBoard, BakedSecretNote]
      tags_types = [BakedSecretBoard, BakedSecretNote, BakedSecretTag]

      verdicts_js =
        Enum.map_join(
          [
            peek_code: notes_types,
            peek_name: tags_types,
            peek_note: notes_types,
            peek_path: notes_types,
            peek_tag: tags_types,
            peek_title: notes_types,
            read: tags_types
          ],
          ",",
          fn {operation, read_types} ->
            ~s/"#{operation}":#{verdict_entry_js(BakedSecretBoard, operation, read_types)}/
          end
        )

      assert String.contains?(js, ~s/"verdicts":{#{verdicts_js}}/)

      refute String.contains?(js, "secret-")
    end

    # No client holds a row of a type nobody may read, so a read rule's predicate reading one is its
    # triple, which the client reads as unknown unless the project reference is empty, and the read
    # verdict answers the rest.
    test "bakes a read rule's predicate reading a type nobody may read as its triple" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([BakedHiddenProject, BakedHiddenTask, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[[["project","archived"],"==",false]],"to":null,"via":null}]/
             )

      read_js = verdict_entry_js(BakedHiddenTask, :read, [BakedHiddenProject])

      assert String.contains?(js, ~s/"verdicts":{"read":#{read_js}}/)
    end

    # Readers.Module24 reads the team's id off its project, a type nobody may read, so the read
    # rule's reference carries a fifth element the client answers as unknown, and the read verdict
    # answers the rest. A reference one relationship away reads the team's id off the task itself.
    test "bakes a read rule's role reference reading a type nobody may read with a marker" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types: MapSet.new([ReadersProject, ReadersTask, ReadersTeam, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      team_js = ~s/"Hologram.Test.Fixtures.Policy.Readers.Module22"/

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[],"to":[["rel",["project","team"],#{team_js},["member"],true]],"via":null},{"predicates":[],"to":[["rel",["team"],#{team_js},["member"]]],"via":null}]/
             )

      read_js = verdict_entry_js(ReadersTask, :read, [RoleGrant, ReadersProject])

      assert String.contains?(js, ~s/"verdicts":{"read":#{read_js}}/)

      assert String.contains?(
               js,
               ~s/"update":[{"predicates":[],"to":[["rel",["team"],#{team_js},["member"]]],"via":null}]/
             )
    end

    # The parcel's vault and shelf have no read rule, so its read rule's delegations through them
    # carry a third element the client answers as unknown, and the read verdict answers the rest.
    # The one to the crate runs through readable types alone.
    test "bakes a read rule's delegation through a type nobody may read with a marker" do
      sync_constants = %{
        @empty_sync_constants
        | entity_types:
            MapSet.new([ReadersCrate, ReadersParcel, ReadersShelf, ReadersVault, RoleGrant])
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"via":["update",["vault"],true]/)
      assert String.contains?(js, ~s/"via":["read",["shelf","crate"],true]/)
      assert String.contains?(js, ~s/"via":["read",["crate"]]}/)

      read_js =
        verdict_entry_js(ReadersParcel, :read, [
          RoleGrant,
          ReadersVault,
          ReadersCrate,
          ReadersShelf
        ])

      assert String.contains?(js, ~s/"verdicts":{"read":#{read_js}}/)
    end

    # Each time is spelled by the type of the attribute it is compared with, on the row that
    # attribute is read on: the members' join time, the project's start through an outer name, the
    # user's creation through a path from a member, and the join time inside a quantifier whose set
    # is read on the row above. Spelled as an id, a time would lose its microseconds.
    test "bakes a value inside a quantifier spelled by the type of the row it is read on" do
      put_derived_definitions([UserEntity])

      entity_types =
        MapSet.new([
          BakedProject,
          BakedMember,
          BakedLabel,
          Hologram.Test.Fixtures.Entity.Module14,
          RoleGrant
        ])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"archive":[{"predicates":[{"filter":[["seat","==","full"],["joined_at",">","2026-01-01T00:00:00.000000Z"]],"quantifier":"none","source":["members"]}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"publish":[{"predicates":[{"filter":[[{"name":"starts_at","outer":1},">","2026-01-01T00:00:00.000000Z"],[["user","created_at"],">","2026-01-01T00:00:00.000000Z"]],"quantifier":"any","source":["members"]}],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"close":[{"predicates":[{"filter":[{"filter":[["joined_at",">","2026-01-01T00:00:00.000000Z"]],"quantifier":"any","source":{"name":["members"],"outer":1}}],"quantifier":"any","source":["members"]}],"to":null,"via":null}]/
             )
    end

    # The other attribute is named rather than carried, which is how the evaluator tells it from a
    # value - the client reads it off the row.
    test "bakes a condition comparing two attributes as an attribute operand" do
      entity_types = MapSet.new([AttributeComparisonPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"update":[{"predicates":[["guests","<=",{"attribute":"capacity"}]],"to":null,"via":null}]/
             )
    end

    test "bakes a delegation and a grant reference through a path" do
      entity_types = MapSet.new([PathPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"publish":[{"predicates":[],"to":null,"via":["publish",["parent","parent"]]}]/
             )

      assert String.contains?(
               js,
               ~s/"update":[{"predicates":[],"to":[["rel",["parent","parent"],"Hologram.Test.Fixtures.Policy.Module1",["viewer"]]],"via":null}]/
             )
    end

    test "bakes a path in a condition" do
      entity_types = MapSet.new([PathPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"read":[{"predicates":[[["parent","parent","public"],"==",true]],"to":null,"via":null}]/
             )

      assert String.contains?(
               js,
               ~s/"archive":[{"predicates":[[["link","priority"],"==","high"]],"to":null,"via":null}]/
             )
    end

    # A datetime spelled by its own type carries microseconds, which a value spelled as an id would
    # not.
    test "encodes a path's literal with the type of the attribute it ends at" do
      entity_types = MapSet.new([PathPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"triage":[{"predicates":[[["parent","parent","created_at"],">=","2026-01-01T00:00:00.000000Z"]],"to":null,"via":null}]/
             )
    end

    test "bakes a path operand" do
      entity_types = MapSet.new([PathPolicyEntity, RoleGrant])

      sync_constants = %{
        @empty_sync_constants
        | entity_types: entity_types
      }

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(
               js,
               ~s/"delete":[{"predicates":[["level","<=",{"attribute":["parent","parent","priority"]}]],"to":null,"via":null}]/
             )
    end

    # The grant type has no server-only attributes and its relationships resolve to the app's
    # designated user entity, so it bakes like any other type once the model names it - by the
    # user entity type or by a query that reads grant rows, the entry being the same either way.
    test "injects the grant type's model entry once the model names it" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([RoleGrant])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/model: {"Hologram.Auth.RoleGrant":{"attributes":{/)

      assert String.contains?(
               js,
               ~s/"user":{"optional":false,"toMany":false,"type":"Hologram.Test.Fixtures.Entity.Module14"}/
             )
    end

    # An attribute declaring no constraint is left out of the map entirely, and a type whose
    # attributes all declare none carries an empty one - the reader fetches the field without
    # asking whether it is there.
    test "injects an empty constraint map for a type declaring no constraint" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity4])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"constraints":{},/)
    end

    # A type declaring no default carries an empty map rather than nothing at all - the reader
    # fetches the field without asking whether it is there.
    test "injects an empty default map for a type declaring no default" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity15])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"defaults":{},/)
    end

    # A type holding no enum attribute carries an empty map rather than nothing at all - the
    # reader fetches the field without asking whether it is there.
    test "injects an empty enum-value map for a type with no enum attributes" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity15])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"enumValues":{},/)
    end

    # Every type carries the list, empty for anything that is not a job - which is what makes it a
    # fact about the type rather than a rule the reader has to know jobs by.
    test "injects an empty framework-attribute list for a type that is not a job" do
      sync_constants = %{@empty_sync_constants | entity_types: MapSet.new([Entity15])}

      js = build_sync_constants_js(sync_constants)

      assert String.contains?(js, ~s/"frameworkFields":[],/)
    end
  end

  test "build_ir_plt/0" do
    assert %PLT{} = ir_plt = build_ir_plt()

    assert %IR.ModuleDefinition{module: %IR.AtomType{value: Hologram.Compiler}} =
             PLT.get!(ir_plt, Hologram.Compiler)
  end

  describe "build_chunk_js/4" do
    test "raises without the Erlang infos", %{ir_plt: ir_plt} do
      assert_raise KeyError, ~r/key :erlang_info_plt not found/, fn ->
        build_chunk_js([], ir_plt, @mfa_sets, js_dir: @js_dir)
      end
    end

    test "has both Erlang and Elixir function defs", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}, {:lists, :reverse, 2}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      assert defined_erlang_functions(result, Module22) == ["my_fun/0"]

      assert String.contains?(result, ~s/Interpreter.defineErlangFunction("lists", "reverse", 2/)
    end

    test "renders the async version of an async ported Erlang function right after it", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{:elixir_erl_pass, :no_parens_remote, 2}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      function_def =
        JsCode.encode_erlang_function(:elixir_erl_pass, :no_parens_remote, 2, @erlang_js_dir)

      async_function_def =
        JsCode.encode_async_erlang_function(
          :elixir_erl_pass,
          :no_parens_remote,
          2,
          @erlang_js_dir
        )

      assert String.contains?(result, function_def <> "\n\n" <> async_function_def)
    end

    test "renders no async version of a ported Erlang function that has none", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{:lists, :reverse, 2}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      refute String.contains?(result, "defineAsyncErlangFunction")
    end

    test "registers the field names of the struct types it defines", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir]
      render = fn mfas -> build_chunk_js(mfas, ir_plt, @mfa_sets, opts) end

      registration = ~s/ERTS.registerStructFields({"Range": ["first", "last", "step"]});/

      assert render.([{Range, :__struct__, 0}]) =~ registration
      refute render.([{Range, :__struct__, 1}]) =~ "registerStructFields"
    end

    test "registers the atoms of its function bodies", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      names = registered_atoms(result)

      assert "put_state" in names

      # The module's constants make this one as the JS loads.
      refute "action_24a" in names
    end

    test "registers the same atoms when it looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module24, :action, 3}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir]

      without_lookup = build_chunk_js(mfas, ir_plt, @mfa_sets, opts)

      with_lookup =
        build_chunk_js([{:erlang, :_existing_atom, 1} | mfas], ir_plt, @mfa_sets, opts)

      # Which atoms the runtime names is no concern of the chunk's: those are in a chunk of their own.
      assert registered_atoms(with_lookup) == registered_atoms(without_lookup)
    end

    test "registers no atoms with a false list_atoms? opt, even when it looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{:erlang, :_existing_atom, 1}, {Module24, :action, 3}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir]

      with_atoms = build_chunk_js(mfas, ir_plt, @mfa_sets, opts)
      without_atoms = build_chunk_js(mfas, ir_plt, @mfa_sets, [{:list_atoms?, false} | opts])

      assert "put_state" in registered_atoms(with_atoms)
      refute without_atoms =~ "registerAtoms"
      assert defined_erlang_functions(without_atoms, Module24) == ["action/3"]
    end

    test "says that it holds code that pages share only with a true shared_page_code? opt", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir]

      shared =
        mfas
        |> build_chunk_js(ir_plt, @mfa_sets, [{:shared_page_code?, true} | opts])
        |> normalize_newlines()

      not_shared =
        mfas
        |> build_chunk_js(ir_plt, @mfa_sets, opts)
        |> normalize_newlines()

      assert shared =~
               ~r/pendingScripts\.push\(\{\n  digest: .+,\n  isSharedPageCode: true,\n  define: /

      refute not_shared =~ "isSharedPageCode"
      assert String.replace(shared, "  isSharedPageCode: true,\n", "") == not_shared
    end

    test "registers nothing when its function bodies name no atom", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{:erlang, :is_atom, 1}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      refute String.contains?(result, "registerAtoms")
    end

    test "has no timing code", %{erlang_info_plt: erlang_info_plt, ir_plt: ir_plt} do
      mfas = [{Module22, :my_fun, 0}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      refute String.contains?(result, "PerformanceTimer")
      refute String.contains?(result, "console.debug")
    end

    test "leaves its function defs for the runtime to define, under its own digest", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      js_fragment_1 = "globalThis.Hologram.pendingScripts ??= [];"
      js_fragment_2 = "globalThis.Hologram.pendingScripts.push({"

      js_fragment_3 =
        ~S"digest: globalThis.document && new URL(document.currentScript.src).pathname.match(/-([^-]+)\.js$/)[1],"

      js_fragment_4 = "define: ((deps) => {"

      js_fragment_5 =
        ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/

      assert String.contains?(result, js_fragment_1)
      assert String.contains?(result, js_fragment_2)
      assert String.contains?(result, js_fragment_3)
      assert String.contains?(result, js_fragment_4)
      assert String.ends_with?(result, js_fragment_5)
    end

    test "single JS import", %{erlang_info_plt: erlang_info_plt, ir_plt: ir_plt} do
      mfas = [{Module18, :my_fun, 0}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets, erlang_info_plt: erlang_info_plt, js_dir: @js_dir)

      js_fixture_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 1
      assert String.contains?(result, ~s'import { export_1a as $1 } from "#{js_fixture_path}";')

      assert String.contains?(
               result,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module18": {"alias_1a": $1}});'
             )
    end

    test "skips the JS imports of the modules the runtime script registers", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]

      result =
        build_chunk_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          runtime_js_binding_modules: MapSet.new([Module18])
        )

      js_fixture_1_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])
      js_fixture_2_path = Path.join([@fixtures_dir, "compiler", "js_fixture_2.mjs"])

      assert length(Regex.scan(~r/import \{/, result)) == 1
      assert String.contains?(result, ~s'import { export_2 as $1 } from "#{js_fixture_2_path}";')

      refute String.contains?(result, js_fixture_1_path)

      assert defined_erlang_functions(result, Module18) == ["my_fun/0"]
    end
  end

  describe "build_chunk_js/4, compiled Erlang functions" do
    setup do
      # Renders a chunk script of the given functions, with the infos of the given Erlang modules.
      render = fn mfas, modules, ir_plt ->
        build_chunk_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt(modules),
          js_dir: @js_dir
        )
      end

      [render: render]
    end

    @tag :tmp_dir
    test "renders the functions with the local ones they call, one IIFE per module", %{
      ir_plt: ir_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_render

      write_erlang_module(
        """
        -module(compiler_test_erlang_render).
        -export([run/1, other/1, unused/1]).
        run(X) -> {helper(X), 1}.
        other(X) -> {helper(X), 2}.
        unused(X) -> {X, 3}.
        helper(X) -> [X].
        """,
        module,
        tmp_dir
      )

      mfas = [{:queue, :peek, 1}, {module, :run, 1}, {module, :other, 1}]
      result = render.(mfas, [module, :queue], ir_plt)

      assert [module_js, queue_js] = erlang_iifes(result)

      for function <- ["run", "other", "helper"] do
        assert compiled_module_js(module_js, module) =~
                 ~s/$Interpreter_defineErlangFunction(m, "#{function}", 1,/
      end

      refute module_js =~ ~s/"unused"/

      assert compiled_module_js(queue_js, :queue) =~
               ~s/$Interpreter_defineErlangFunction(m, "peek", 1,/

      refute result =~ "defineNotImplementedErlangFunction"
    end

    test "renders a hand-ported function as the port", %{ir_plt: ir_plt, render: render} do
      result = render.([{:lists, :reverse, 2}], [:lists], ir_plt)

      assert result =~ JsCode.encode_erlang_function(:lists, :reverse, 2, @erlang_js_dir)
      assert erlang_iifes(result) == []
    end

    @tag :tmp_dir
    test "renders a function that is neither ported nor compiled as not implemented", %{
      ir_plt: ir_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_render_stubs

      write_erlang_module(
        """
        -module(compiler_test_erlang_render_stubs).
        -export([native/0]).
        -nifs([native/0]).
        native() -> ok.
        """,
        module,
        tmp_dir
      )

      mfas = [
        # implemented in C
        {:erlang, :load_nif, 2},
        # implemented in C, in a module with no port file
        {:erl_ddll, :try_load, 3},
        # can be replaced with C code when its module loads
        {module, :native, 0}
      ]

      modules = [:erl_ddll, :erlang, module]
      result = render.(mfas, modules, ir_plt)

      for {stub_module, function, arity} <- mfas do
        assert result =~
                 ~s/Interpreter.defineNotImplementedErlangFunction("#{stub_module}", "#{function}", #{arity});/
      end

      assert erlang_iifes(result) == []
    end

    test "renders a function only the server can run as not implemented", %{
      ir_plt: ir_plt,
      render: render
    } do
      result = render.([{:gen_tcp, :connect, 3}], [:gen_tcp], ir_plt)

      assert result =~
               ~s/Interpreter.defineNotImplementedErlangFunction("gen_tcp", "connect", 3);/

      assert erlang_iifes(result) == []
    end

    test "renders a stub for a function of a module with no Erlang info", %{
      ir_plt: ir_plt,
      render: render
    } do
      result = render.([{:queue, :undefined, 0}], [], ir_plt)

      assert result =~
               ~s/Interpreter.defineNotImplementedErlangFunction("queue", "undefined", 0);/
    end

    test "renders nothing for a function of a module with no BEAM file", %{
      ir_plt: ir_plt,
      render: render
    } do
      module = :compiler_test_erlang_render_no_beam

      refute render.([{module, :run, 0}], [module], ir_plt) =~ ~s/"run"/
    end

    test "renders nothing for a function its module doesn't define", %{
      ir_plt: ir_plt,
      render: render
    } do
      result = render.([{:queue, :peek, 1}, {:queue, :undefined, 0}], [:queue], ir_plt)

      assert defined_erlang_functions(result, :queue) == ["peek/1"]
      refute result =~ ~s/"undefined"/
    end

    test "renders the port of a function its module doesn't define", %{
      ir_plt: ir_plt,
      render: render
    } do
      mfas = [{:binary, :_aho_corasick_search, 3}, {:erlang, :_fun_identity, 1}]
      result = render.(mfas, [:binary, :erlang], ir_plt)

      for {module, function, arity} <- mfas do
        refute function_exported?(module, function, arity)
        assert result =~ JsCode.encode_erlang_function(module, function, arity, @erlang_js_dir)
      end

      refute result =~ "defineNotImplementedErlangFunction"
    end

    @tag :tmp_dir
    test "raises undef for a function its module doesn't define, as on the BEAM", %{
      ir_plt: ir_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_undefined
      other_module = :compiler_test_erlang_undefined_only

      write_erlang_module(
        """
        -module(compiler_test_erlang_undefined).
        -export([run/0]).
        run() -> ok.
        """,
        module,
        tmp_dir
      )

      write_erlang_module(
        """
        -module(compiler_test_erlang_undefined_only).
        -export([unused/0]).
        unused() -> ok.
        """,
        other_module,
        tmp_dir
      )

      # The page holds a function of the first module and none of the second one.
      mfas = [{module, :run, 0}, {module, :missing, 1}, {other_module, :missing, 2}]
      js = render.(mfas, [module, other_module], ir_plt)

      caller =
        compile_erlang("""
        -module(compiler_test_erlang_undefined_caller).
        -export([run/1, run_only/1]).
        run(X) ->
            ok = compiler_test_erlang_undefined:run(),
            try compiler_test_erlang_undefined:missing(X)
            catch C:R:St -> {C, R, hd(St)} end.
        run_only(X) ->
            try compiler_test_erlang_undefined_only:missing(X, b)
            catch C:R:St -> {C, R, hd(St)} end.
        """)

      calls = [run: [:a], run_only: [:a]]
      expected = run_beam(caller, calls)

      assert expected == [
               {:ok, {:error, :undef, {module, :missing, [:a], []}}},
               {:ok, {:error, :undef, {other_module, :missing, [:a, :b], []}}}
             ]

      assert run_js(caller, calls, tmp_dir, setup_js: page_defs_js(js)) == expected
    end

    test "calls a hand-ported local function through the module proxy", %{
      ir_plt: ir_plt,
      render: render
    } do
      assert {:lists, :reverse, 2} in CompiledErlang.info(:lists, @erlang_js_dir).compiled[
               {:umerge, 2}
             ]

      result = render.([{:lists, :umerge, 2}, {:lists, :reverse, 2}], [:lists], ir_plt)

      assert [module_js] = erlang_iifes(result)

      assert compiled_module_js(module_js, :lists) =~
               ~s/$Interpreter_defineErlangFunction(m, "umerge", 2,/

      assert module_js =~ ~s/Erlang_Lists["reverse\/2"](/
      refute compiled_module_js(module_js, :lists) =~ ~s/defineErlangFunction(m, "reverse"/
    end

    test "renders the compiled functions after the ports and the not implemented functions", %{
      ir_plt: ir_plt,
      render: render
    } do
      mfas = [{:queue, :peek, 1}, {:lists, :reverse, 2}, {:erlang, :load_nif, 2}]
      result = render.(mfas, [:erlang, :lists, :queue], ir_plt)

      port_js = JsCode.encode_erlang_function(:lists, :reverse, 2, @erlang_js_dir)
      stub_js = JsCode.encode_erlang_function(:erlang, :load_nif, 2, @erlang_js_dir)
      [compiled_js] = erlang_iifes(result)

      # One line per runtime class and module, after the ports.
      [declarations_js] = Regex.run(~r/^const \{.*(?:\nconst .*)*/m, result)

      assert declarations_js =~ ~s/defineErlangFunction: $Interpreter_defineErlangFunction/

      assert result =~ Enum.join([port_js, stub_js, declarations_js, compiled_js], "\n\n")
    end

    test "declares the names the compiled modules share once", %{ir_plt: ir_plt, render: render} do
      result = render.([{:queue, :peek, 1}, {:lists, :umerge, 2}], [:lists, :queue], ir_plt)

      modules_js = erlang_iifes(result)
      assert [_lists_js, _queue_js] = modules_js

      for module_js <- modules_js do
        assert module_js =~ "$Interpreter_defineErlangFunction("
        refute module_js =~ ~r/\b(?:Interpreter|Type|Bitstring)\./
      end

      assert [[declarations_js]] =
               Regex.scan(~r/^const \{[^}]*\} = Interpreter;$/m, result)

      assert [_before, _after] = String.split(declarations_js, "defineErlangFunction:")

      # Each used name is declared, and nothing else is.
      used_names =
        ~r/\$(?:Interpreter|Type|Bitstring|Number|module)_[\w$]+/
        |> Regex.scan(Enum.join(modules_js))
        |> List.flatten()
        |> Enum.uniq()

      declared_names =
        ~r/(?::|^const) (\$\w+_[\w$]+)/m
        |> Regex.scan(result, capture: :all_but_first)
        |> List.flatten()

      assert Enum.sort(declared_names) == Enum.sort(used_names)
    end

    test "declares no names without compiled modules", %{ir_plt: ir_plt, render: render} do
      result = render.([{:lists, :reverse, 2}], [:lists], ir_plt)

      assert result =~ ~s/Interpreter.defineErlangFunction("lists", "reverse", 2/
      assert erlang_iifes(result) == []
      refute result =~ "$Interpreter_"
      refute result =~ "} = Interpreter;"
    end

    @tag :tmp_dir
    test "calls a skipped local function through the module proxy", %{
      ir_plt: ir_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_render_proxy

      write_erlang_module(
        """
        -module(compiler_test_erlang_render_proxy).
        -export([run/0]).
        -nifs([native/0]).
        run() -> {native()}.
        native() -> ok.
        """,
        module,
        tmp_dir
      )

      result = render.([{module, :run, 0}, {module, :native, 0}], [module], ir_plt)

      assert [module_js] = erlang_iifes(result)
      assert module_js =~ ~s/Erlang_Compiler_Test_Erlang_Render_Proxy["native\/0"]()/
      refute compiled_module_js(module_js, module) =~ ~s/defineErlangFunction(m, "native"/

      assert result =~
               ~s/Interpreter.defineNotImplementedErlangFunction("#{module}", "native", 0);/
    end

    if NativeRecord.supported?() do
      @tag :tmp_dir
      test "renders only the records for a records vertex", %{
        ir_plt: ir_plt,
        render: render,
        tmp_dir: tmp_dir
      } do
        module = :compiler_test_erlang_render_records

        write_erlang_module(
          """
          -module(compiler_test_erlang_render_records).
          -export([run/0]).
          -record #point{x = 0}.
          run() -> #point{x = 1}.
          """,
          module,
          tmp_dir
        )

        result = render.([CallGraph.records_vertex(module)], [module], ir_plt)

        assert [module_js] = erlang_iifes(result)

        assert compiled_module_js(module_js, module) =~
                 ~s/$Interpreter_defineNativeRecord(m, "point"/

        refute result =~ "defineErlangFunction"
        refute result =~ "defineNotImplementedErlangFunction"
      end
    end

    @tag :tmp_dir
    test "renders nothing for the OTP vertex of an Erlang module", %{
      ir_plt: ir_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_render_otp

      write_erlang_module(
        """
        -module(compiler_test_erlang_render_otp).
        -behaviour(supervisor).
        -export([init/1]).
        init(X) -> {ok, X}.
        """,
        module,
        tmp_dir
      )

      result = render.([CallGraph.otp_vertex(module), {module, :init, 1}], [module], ir_plt)

      assert [module_js] = erlang_iifes(result)

      assert compiled_module_js(module_js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "init", 1,/

      refute result =~ "$otp"
      refute result =~ "defineNotImplementedErlangFunction"
    end

    test "compiles nothing of a module the Erlang infos don't hold", %{ir_plt: ir_plt} do
      mfas = [{:queue, :peek, 1}]
      opts = [erlang_info_plt: erlang_info_plt([:lists]), js_dir: @js_dir]
      result = build_chunk_js(mfas, ir_plt, @mfa_sets, opts)

      assert result =~ ~s/Interpreter.defineNotImplementedErlangFunction("queue", "peek", 1);/
      assert erlang_iifes(result) == []
    end

    test "keeps what it compiled in the PLT given for it", %{ir_plt: ir_plt} do
      compiled_erlang_plt = PLT.start()

      render = fn opts ->
        build_chunk_js([{:queue, :peek, 1}], ir_plt, @mfa_sets, [
          {:js_dir, @js_dir} | opts
        ])
      end

      erlang_info_plt = erlang_info_plt([:queue])
      expected = render.(erlang_info_plt: erlang_info_plt)
      opts = [compiled_erlang_plt: compiled_erlang_plt, erlang_info_plt: erlang_info_plt]

      assert compiled_module_js(expected, :queue) =~
               ~s/$Interpreter_defineErlangFunction(m, "peek", 1,/

      assert render.(opts) == expected

      # With no BEAM to read any more, from the disk or the PLT, the compiled code can only come from
      # the PLT.
      PLT.delete(compiled_erlang_plt, {:beam_file, :queue, []})
      info = PLT.get!(erlang_info_plt, :queue)
      PLT.put(erlang_info_plt, :queue, %{info | beam_path: ~c"/nonexistent.beam"})

      assert render.(opts) == expected
    end
  end

  describe "build_chunk_js/4, compiled Erlang functions with client_stacktraces" do
    setup %{ir_plt: ir_plt, tmp_dir: tmp_dir} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      module = :compiler_test_erlang_locations

      write_erlang_module(
        """
        -module(compiler_test_erlang_locations).
        -export([run/1]).
        run([X]) -> last(lists:last(X)).
        last(X) -> X.
        """,
        module,
        tmp_dir
      )

      # Renders the compiled code of the module with the client_stacktraces option set as given.
      render = fn stacktraces? ->
        Application.put_env(:hologram, :client_stacktraces, stacktraces?)

        js =
          build_chunk_js([{module, :run, 1}], ir_plt, @mfa_sets,
            erlang_info_plt: erlang_info_plt([module]),
            js_dir: @js_dir
          )

        assert [module_js] = erlang_iifes(js)

        assert compiled_module_js(module_js, module) =~
                 ~s/$Interpreter_defineErlangFunction(m, "run", 1,/

        module_js
      end

      [render: render]
    end

    @tag :tmp_dir
    test "on writes the source locations", %{render: render} do
      js = render.(true)

      assert js =~ "$Interpreter_setFrameLocation("
      assert js =~ "$Interpreter_markTailCall("
      assert js =~ "compiler_test_erlang_locations.erl"
    end

    @tag :tmp_dir
    test "off leaves out the source locations", %{render: render} do
      js = render.(false)

      refute js =~ "setFrameLocation"
      refute js =~ "markTailCall"
      refute js =~ ".erl"
    end
  end

  describe "Elixir module named without the Elixir prefix" do
    setup %{tmp_dir: tmp_dir} do
      module = :compiler_test_unprefixed

      write_elixir_module(
        """
        defmodule :compiler_test_unprefixed do
          @nifs native: 0

          def run(x), do: {helper(x), :queue.peek(x)}

          def native, do: :ok

          defp helper(x), do: [x]
        end
        """,
        module,
        tmp_dir
      )

      [module: module, mfas: [{module, :run, 1}, {module, :native, 0}]]
    end

    # Asserts that the script holds the compiled code of run/1 and a stub of native/0, which C code
    # can replace.
    defp assert_unprefixed_module_rendered(js, module) do
      assert [module_js] = erlang_iifes(js)

      assert compiled_module_js(module_js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "run", 1,/

      assert compiled_module_js(module_js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "helper", 1,/

      refute module_js =~ ~s/"native"/

      assert js =~ ~s/Interpreter.defineNotImplementedErlangFunction("#{module}", "native", 0);/
    end

    @tag :tmp_dir
    test "is rendered from its BEAM file in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      mfas
      |> build_page_js(ir_plt, @mfa_sets, opts)
      |> assert_unprefixed_module_rendered(module)
    end

    @tag :tmp_dir
    test "is rendered from its BEAM file in the runtime script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir, subsystems: []]

      mfas
      |> build_runtime_js(ir_plt, @mfa_sets, [], opts)
      |> assert_unprefixed_module_rendered(module)
    end

    # Asserts that the script holds run/1, which is in the async set, as an async function, and
    # helper/1, which isn't, as a plain one.
    defp assert_unprefixed_module_async(js, module) do
      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "run", 1, async (x0) => {/

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "helper", 1, (x0) => {/
    end

    @tag :tmp_dir
    test "holds a function in the async set as an async function in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | async_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      mfas
      |> build_page_js(ir_plt, mfa_sets, opts)
      |> assert_unprefixed_module_async(module)
    end

    @tag :tmp_dir
    test "holds a function in the async set as an async function in the runtime script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | async_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir, subsystems: []]

      mfas
      |> build_runtime_js(ir_plt, mfa_sets, [], opts)
      |> assert_unprefixed_module_async(module)
    end

    @tag :tmp_dir
    test "holds the waiting copies of the functions in the copy set in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | copy_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      js = build_page_js(mfas, ir_plt, mfa_sets, opts)

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunctionCopy(m, "run", 1, async (x0) => {/

      refute compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunctionCopy(m, "helper", 1,/
    end

    # The page's MFAs leave helper/1 out, as they do when another bundle owns helper/1, but the page's
    # copy of run/1 calls helper/1's copy in the page's own output.
    @tag :tmp_dir
    test "holds the waiting copy of a local function another bundle owns in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{
        @mfa_sets
        | async_mfas: MapSet.new([{Module1, :action, 3}]),
          copy_mfas: MapSet.new([{module, :helper, 1}, {module, :run, 1}])
      }

      waiting_graph =
        Digraph.add_edges(Digraph.new(), [
          {{Module1, :action, 3}, {module, :run, 1}},
          {{module, :run, 1}, {module, :helper, 1}}
        ])

      page_mfas = List.delete(mfas, {module, :helper, 1})

      copy_mfas =
        list_page_copy_mfas([{Module1, :action, 3} | page_mfas], mfa_sets, waiting_graph)

      opts = [
        copy_mfas: copy_mfas,
        erlang_info_plt: erlang_info_plt([module]),
        js_dir: @js_dir
      ]

      js = build_page_js(page_mfas, ir_plt, mfa_sets, opts)

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunctionCopy(m, "run", 1, async (x0) => {/

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunctionCopy(m, "helper", 1, async (x0) => {/
    end

    @tag :tmp_dir
    test "holds the waiting copies of the given functions only in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | copy_mfas: MapSet.new([{module, :run, 1}])}

      opts = [
        # Shared by the pages of a build, whose copies differ.
        compiled_erlang_plt: PLT.start(),
        erlang_info_plt: erlang_info_plt([module]),
        js_dir: @js_dir
      ]

      copy_js = ~s/$Interpreter_defineErlangFunctionCopy(/

      waiting_js = build_page_js(mfas, ir_plt, mfa_sets, opts)
      assert compiled_module_js(waiting_js, module) =~ copy_js

      not_waiting_opts = [{:copy_mfas, MapSet.new()} | opts]
      not_waiting_js = build_page_js(mfas, ir_plt, mfa_sets, not_waiting_opts)
      refute compiled_module_js(not_waiting_js, module) =~ copy_js
    end

    @tag :tmp_dir
    test "holds the waiting copies of the functions in the copy set in the runtime script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | copy_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir, subsystems: []]

      js = build_runtime_js(mfas, ir_plt, mfa_sets, [], opts)

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunctionCopy(m, "run", 1, async (x0) => {/
    end

    # Asserts that the script holds run/1, which is in the pausable set, as a pausable function, and
    # helper/1, which isn't, as a plain one.
    defp assert_unprefixed_module_pausable(js, module) do
      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_definePausableFunction(m, "run", 1,/

      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "helper", 1, (x0) => {/

      refute compiled_module_js(js, module) =~
               ~s/$Interpreter_definePausableFunction(m, "helper", 1,/
    end

    @tag :tmp_dir
    test "holds a function in the pausable set as a pausable function in a page script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | pausable_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      mfas
      |> build_page_js(ir_plt, mfa_sets, opts)
      |> assert_unprefixed_module_pausable(module)
    end

    @tag :tmp_dir
    test "holds a function in the pausable set as a pausable function in a chunk", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | pausable_mfas: MapSet.new([{module, :run, 1}])}
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      mfas
      |> build_chunk_js(ir_plt, mfa_sets, opts)
      |> assert_unprefixed_module_pausable(module)
    end

    @tag :tmp_dir
    test "holds a function in the pausable set as a pausable function in the runtime script", %{
      ir_plt: ir_plt,
      mfas: mfas,
      module: module
    } do
      mfa_sets = %{@mfa_sets | pausable_mfas: MapSet.new([{module, :run, 1}])}

      opts = [
        erlang_info_plt: erlang_info_plt([module]),
        js_dir: @js_dir,
        subsystems: [:scheduler]
      ]

      js = build_runtime_js(mfas, ir_plt, mfa_sets, [], opts)

      assert_unprefixed_module_pausable(js, module)

      # The compiled module reads the scheduler when it's defined.
      assert [before_definitions, _definitions] = String.split(js, "$Interpreter_scheduler()")
      assert before_definitions =~ "ERTS.scheduler = Scheduler;"
    end

    @tag :tmp_dir
    test "is built into the call graph from its BEAM file", %{
      ir_plt: ir_plt,
      module: module,
      module_info_plt: module_info_plt
    } do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: page_module_info_plt(module_info_plt, page)
        )

      build_graph_modules!(call_graph, ir_plt, [page])
      CallGraph.add_edge(call_graph, {page, :template, 0}, {module, :run, 1})

      build_reach!(call_graph, ir_plt)

      assert CallGraph.has_edge?(call_graph, {module, :run, 1}, {:queue, :peek, 1})

      page_mfas =
        call_graph
        |> CallGraph.get_graph()
        |> CallGraph.list_page_mfas(page, PLT.start(), module_info_plt)

      assert {module, :run, 1} in page_mfas

      js =
        build_page_js(page_mfas, ir_plt, @mfa_sets,
          erlang_info_plt: call_graph.erlang_info_plt,
          js_dir: @js_dir
        )

      assert compiled_module_js(js, module) =~ ~s/$Interpreter_defineErlangFunction(m, "run", 1,/
      assert compiled_module_js(js, :queue) =~ ~s/$Interpreter_defineErlangFunction(m, "peek", 1,/
    end

    # Writes a module that builds a struct of an entity type with a server-only default, and returns
    # its MFAs.
    defp write_unprefixed_entity_module(dir) do
      module = :compiler_test_unprefixed_entity

      write_elixir_module(
        """
        defmodule :compiler_test_unprefixed_entity do
          def build(label), do: %#{inspect(Entity59)}{label: label}
        end
        """,
        module,
        dir
      )

      {module, [{module, :build, 1}]}
    end

    # Asserts that the script holds the module's code with the placeholder in place of the default.
    defp assert_entity_default_hidden(js, module) do
      assert compiled_module_js(js, module) =~
               ~s/$Interpreter_defineErlangFunction(m, "build", 1,/

      assert js =~ ~s/"Elixir.Hologram.Entity.ServerOnly"/
      refute js =~ "token-default"
    end

    @tag :tmp_dir
    test "holds no server-only default in a page script", %{ir_plt: ir_plt, tmp_dir: tmp_dir} do
      {module, mfas} = write_unprefixed_entity_module(tmp_dir)
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      mfas
      |> build_page_js(ir_plt, @mfa_sets, opts)
      |> assert_entity_default_hidden(module)
    end

    @tag :tmp_dir
    test "holds no server-only default or constraint of an entity type's own functions", %{
      ir_plt: ir_plt,
      tmp_dir: tmp_dir
    } do
      module = __MODULE__.BeamRenderedEntity

      write_elixir_module(
        """
        defmodule #{inspect(module)} do
          use Hologram.Entity

          attribute :code, :string, default: "code-default", format: ~r/-(default|format)$/, server_only: true
          attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true
          attribute :label, :string, default: "label-default", max_length: 7001
          attribute :token, :string, max_length: 7002, server_only: true
        end
        """,
        module,
        tmp_dir
      )

      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir]

      for {name, arity} <- [__attributes__: 0, __struct__: 0, __struct__: 1] do
        js =
          [{module, name, arity}]
          |> build_page_js(ir_plt, @mfa_sets, opts)
          |> compiled_module_js(module)

        assert js =~ ~s/$Interpreter_defineErlangFunction(m, "#{name}", #{arity},/
        assert js =~ "label-default"

        for text <- ["code-default", "-(default|format)", "2031", "7002"] do
          refute String.contains?(js, text)
        end
      end
    end

    @tag :tmp_dir
    test "holds no server-only default in the runtime script", %{ir_plt: ir_plt, tmp_dir: tmp_dir} do
      {module, mfas} = write_unprefixed_entity_module(tmp_dir)
      opts = [erlang_info_plt: erlang_info_plt([module]), js_dir: @js_dir, subsystems: []]

      mfas
      |> build_runtime_js(ir_plt, @mfa_sets, [], opts)
      |> assert_entity_default_hidden(module)
    end
  end

  describe "build_page_js/4, Elixir modules rendered from their BEAM files" do
    setup %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      # Renders a page script of the given functions, with the infos of the given Elixir modules.
      # The :mfa_sets option replaces the empty sets.
      render = fn mfas, modules, opts ->
        {mfa_sets, opts} = Keyword.pop(opts, :mfa_sets, @mfa_sets)

        build_page_js(
          mfas,
          ir_plt,
          mfa_sets,
          [
            erlang_info_plt: erlang_info_plt(modules),
            js_dir: @js_dir,
            module_info_plt: module_info_plt
          ] ++ opts
        )
      end

      [render: render]
    end

    test "holds nothing for a function of a module with no Erlang info", %{render: render} do
      mfas = [{CallGraphModule45, :my_fun_2, 1}, {CallGraphModule46, :my_fun, 1}]
      result = render.(mfas, [CallGraphModule45], [])

      assert defined_erlang_functions(result, CallGraphModule45) == ["my_fun_2/1"]
      assert defined_erlang_functions(result, CallGraphModule46) == []
      refute result =~ "defineNotImplementedErlangFunction"
    end

    test "compiles a module's functions once for the pages that share them", %{render: render} do
      compiled_erlang_plt = PLT.start()

      # The pages differ by a function of another module.
      page_1_mfas = [{Module18, :my_fun, 0}]
      page_2_mfas = [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]

      render_page = fn mfas ->
        render.(mfas, [Module18, Module22], compiled_erlang_plt: compiled_erlang_plt)
      end

      assert count_calls({Bytecode, :compile, 3}, fn -> render_page.(page_1_mfas) end) == 1
      assert count_calls({Bytecode, :compile, 3}, fn -> render_page.(page_2_mfas) end) == 1
    end

    test "leaves out a manually ported function and calls it through the module proxy", %{
      render: render
    } do
      mfas = [{Exception, :format, 3}, {Exception, :format_stacktrace, 1}]
      result = render.(mfas, [Exception], [])

      assert "format/3" in defined_erlang_functions(result, Exception)
      assert result =~ ~s/Elixir_Exception["format_stacktrace\/1"](/

      refute "format_stacktrace/1" in defined_erlang_functions(result, Exception)
      refute result =~ "defineNotImplementedErlangFunction"
    end

    @tag :tmp_dir
    test "holds a stub of a function that can't be compiled", %{render: render, tmp_dir: tmp_dir} do
      module = __MODULE__.BeamRenderedStub

      write_elixir_module(
        """
        defmodule #{inspect(module)} do
          @nifs native: 0

          def run(x), do: {x, native()}

          def native, do: :ok
        end
        """,
        module,
        tmp_dir
      )

      result = render.([{module, :run, 1}, {module, :native, 0}], [module], [])

      assert defined_erlang_functions(result, module) == ["run/1"]

      assert result =~
               ~s/Interpreter.defineNotImplementedErlangFunction("#{module}", "native", 0);/
    end

    @tag :tmp_dir
    test "raises in an Ecto repo's own function that calls a database function", %{
      render: render,
      tmp_dir: tmp_dir
    } do
      module = __MODULE__.BeamRenderedRepo

      write_elixir_module(
        """
        defmodule #{inspect(module)} do
          use Ecto.Repo, otp_app: :hologram, adapter: Ecto.Adapters.Postgres

          def active_users(query), do: {:ok, all(query, [])}
        end
        """,
        module,
        tmp_dir
      )

      server_only_mfas = MapSet.put(@mfa_sets.server_only_mfas, {module, :all, 2})
      mfa_sets = %{@mfa_sets | server_only_mfas: server_only_mfas}

      result = render.([{module, :active_users, 1}], [module], mfa_sets: mfa_sets)

      assert defined_erlang_functions(result, module) == ["active_users/1"]

      assert result =~
               ~r/raiseServerOnlyCallError\(c\d+, "all", \[x0, x1\], "#{inspect(module)}\.active_users\/1"\)/
    end

    test "holds a stub of a listed function that only the server can run", %{render: render} do
      result = render.([{EctoRepo, :all, 2}, {EctoRepo, :config, 0}], [EctoRepo], [])

      assert defined_erlang_functions(result, EctoRepo) == ["config/0"]

      assert result =~
               ~s/Interpreter.defineNotImplementedErlangFunction("#{EctoRepo}", "all", 2);/
    end

    test "holds nothing for a function the module doesn't define", %{render: render} do
      mfas = [{CallGraphModule46, :my_fun, 1}, {CallGraphModule46, :undefined, 0}]
      result = render.(mfas, [CallGraphModule46], [])

      assert defined_erlang_functions(result, CallGraphModule46) == ["my_fun/1"]
      refute result =~ ~s/"undefined"/
    end

    test "holds nothing for a module whose BEAM file is gone", %{render: render} do
      module = __MODULE__.BeamRenderedMissing
      result = render.([{module, :run, 0}], [module], [])

      refute result =~ inspect(module)
    end

    test "registers the JS bindings and the metadata of such a module", %{render: render} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{Module18 => %{app: :my_app}}

      result =
        render.([{Module18, :my_fun, 0}], [Module18], module_metadata: module_metadata)

      module_name = inspect(Module18)

      assert defined_erlang_functions(result, Module18) == ["my_fun/0"]
      assert result =~ ~s/import { export_1a as $1 } from/
      assert result =~ ~s/Interpreter.registerJsBindings({"#{module_name}": {"alias_1a": $1}});/

      assert result =~
               ~s/ERTS.registerModuleMetadata({"#{module_name}": {app: "my_app"}});/
    end

    # The definitions a page script leaves for the runtime, to run in a script that has the runtime's
    # classes in its scope. They are in braces, as a page script has them in a function, so that the
    # definitions of two scripts can declare the same names. The script's wrapper has CRLF line
    # endings on a Windows checkout.
    defp page_defs_js(page_js) do
      [_before, rest] = String.split(page_js, "} = deps;", parts: 2)
      [defs_js, _after] = String.split(rest, ~r/\r?\n  \}\),\r?\n\}\);/, parts: 2)

      "{\n#{defs_js}\n}\n"
    end

    @tag :tmp_dir
    test "keeps only a bundle's own implementations in a protocol two bundles share", %{
      render: render,
      tmp_dir: tmp_dir
    } do
      any_impl = FallbackProtocol.Any
      integer_impl = FallbackProtocol.Integer

      protocol_mfas = [
        {FallbackProtocol, :impl_for, 1},
        {FallbackProtocol, :impl_for!, 1},
        {FallbackProtocol, :run, 1},
        {FallbackProtocol, :struct_impl_for, 1}
      ]

      compiled_erlang_plt = PLT.start()

      caller =
        compile_erlang("""
        -module(compiler_test_protocol_caller).
        -export([run/1]).
        run(X) -> {'#{FallbackProtocol}':impl_for(X), '#{FallbackProtocol}':run(X)}.
        """)

      bundles = [{[any_impl], any_impl}, {[any_impl, integer_impl], integer_impl}]

      for {impls, impl_for_integer} <- bundles do
        mfas = protocol_mfas ++ Enum.map(impls, &{&1, :run, 1})
        modules = [FallbackProtocol | impls]
        js = render.(mfas, modules, compiled_erlang_plt: compiled_erlang_plt)

        protocol_js = compiled_module_js(js, FallbackProtocol)

        compiled_impls =
          for impl <- [any_impl, integer_impl],
              protocol_js =~ ~s/"#{impl}"/,
              into: MapSet.new(),
              do: impl

        assert compiled_impls == MapSet.new(impls)

        assert run_js(caller, [run: [5], run: [:a]], tmp_dir, setup_js: page_defs_js(js)) == [
                 {:ok, {impl_for_integer, 5}},
                 {:ok, {any_impl, :a}}
               ]
      end

      # A bundle with a protocol function alone calls the dispatcher of the bundle that has it.
      run_js = render.([{FallbackProtocol, :run, 1}], [FallbackProtocol], [])
      assert defined_erlang_functions(run_js, FallbackProtocol) == ["run/1"]

      full_mfas = protocol_mfas ++ [{any_impl, :run, 1}, {integer_impl, :run, 1}]
      full_js = render.(full_mfas, [FallbackProtocol, any_impl, integer_impl], [])
      setup_js = page_defs_js(full_js) <> page_defs_js(run_js)

      assert run_js(caller, [run: [5]], tmp_dir, setup_js: setup_js) == [
               {:ok, {integer_impl, 5}}
             ]
    end

    test "names in a dispatcher an implementation that only the page's reach has", %{
      render: render
    } do
      mfas = [
        {FallbackProtocol, :impl_for, 1},
        {FallbackProtocol, :struct_impl_for, 1},
        {FallbackProtocol.Any, :run, 1}
      ]

      reach_mfas = [{FallbackProtocol.Integer, :run, 1} | mfas]
      modules = [FallbackProtocol, FallbackProtocol.Any, FallbackProtocol.Integer]
      integer_impl_js = ~s/"#{FallbackProtocol.Integer}"/

      js = render.(mfas, modules, reach_mfas: reach_mfas)

      assert compiled_module_js(js, FallbackProtocol) =~ integer_impl_js
      assert compiled_module_js(js, FallbackProtocol.Integer) == ""

      own_js = render.(mfas, modules, [])

      refute compiled_module_js(own_js, FallbackProtocol) =~ integer_impl_js
      assert render.(mfas, modules, reach_mfas: mfas) == own_js
    end

    # The implementation is in the Erlang info PLT only: neither in the IR PLT nor on the code path.
    @tag :tmp_dir
    test "names in a dispatcher an implementation only the Erlang info PLT has, from the page's reach",
         %{ir_plt: ir_plt, tmp_dir: tmp_dir} do
      protocol = __MODULE__.ReachProtocol
      impl = __MODULE__.ReachProtocol.Integer

      protocol_source = "defprotocol #{inspect(protocol)}, do: def(run(data))"
      write_elixir_module(protocol_source, protocol, tmp_dir)

      impl_dir = Path.join(tmp_dir, "implementation")
      File.mkdir!(impl_dir)

      impl_source = "defimpl #{inspect(protocol)}, for: Integer, do: def(run(data), do: data)"
      write_elixir_module(impl_source, impl, impl_dir)

      impl_infos =
        [impl]
        |> erlang_info_plt()
        |> PLT.get_all()
        |> Map.to_list()

      impl_dir
      |> String.to_charlist()
      |> :code.del_path()

      :code.delete(impl)
      :code.purge(impl)

      {:ok, protocol_binary} = Protocol.consolidate(protocol, [Integer])
      write_beam(protocol_binary, protocol, tmp_dir)
      :code.purge(protocol)

      erlang_info_plt =
        [protocol]
        |> erlang_info_plt()
        |> PLT.put(impl_infos)

      module_info_plt =
        PLT.start(
          items: [
            {protocol, %{protocol?: true, implemented_protocol: nil}},
            {impl, %{protocol?: false, implemented_protocol: protocol}}
          ]
        )

      mfas = [{protocol, :impl_for, 1}, {protocol, :struct_impl_for, 1}]

      render = fn opts ->
        mfas
        |> build_page_js(
          ir_plt,
          @mfa_sets,
          [
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir,
            module_info_plt: module_info_plt
          ] ++ opts
        )
        |> compiled_module_js(protocol)
      end

      refute Reflection.elixir_module?(impl, ir_plt)

      assert render.(reach_mfas: [{impl, :run, 1} | mfas]) =~ ~s/"#{impl}"/
      refute render.([]) =~ ~s/"#{impl}"/
    end

    # The functions of the given modules that can pause, as a build lists them.
    defp pausable_mfas(modules) do
      modules
      |> erlang_info_plt()
      |> PausableFunctions.list(MapSet.new())
    end

    for {protocol, function, arity} = mfa <- [
          {Enumerable, :slice, 1},
          {String.Chars, :to_string, 1}
        ] do
      test "enters the dispatcher another bundle has from pausable #{Exception.format_mfa(protocol, function, arity)}",
           %{render: render} do
        {protocol, function, arity} = mfa = unquote(Macro.escape(mfa))
        mfa_sets = %{@mfa_sets | pausable_mfas: pausable_mfas([protocol])}
        js = render.([mfa], [protocol], mfa_sets: mfa_sets)

        assert defined_pausable_functions(js, protocol) == ["#{function}/#{arity}"]
        assert defined_erlang_functions(js, protocol) == []

        class_name = JsCode.encode_as_class_name(protocol)
        assert js =~ ~s/return #{class_name}["impl_for!\/1"].entry;/
      end
    end

    @tag :tmp_dir
    test "runs a pausable protocol function with the dispatcher another bundle has", %{
      render: render,
      tmp_dir: tmp_dir
    } do
      atom_impl = ImplProtocol2.Atom
      modules = [ImplProtocol2, atom_impl]
      pausable_mfas = pausable_mfas(modules)
      opts = [mfa_sets: %{@mfa_sets | pausable_mfas: pausable_mfas}]

      run_js = render.([{ImplProtocol2, :run, 1}], modules, opts)
      assert defined_pausable_functions(run_js, ImplProtocol2) == ["run/1"]

      dispatcher_mfas = [
        {ImplProtocol2, :impl_for, 1},
        {ImplProtocol2, :impl_for!, 1},
        {ImplProtocol2, :struct_impl_for, 1},
        {atom_impl, :run, 1}
      ]

      dispatcher_js = render.(dispatcher_mfas, modules, opts)
      assert "impl_for!/1" in defined_pausable_functions(dispatcher_js, ImplProtocol2)
      refute "run/1" in defined_pausable_functions(dispatcher_js, ImplProtocol2)

      caller =
        compile_erlang("""
        -module(compiler_test_pausable_protocol_caller).
        -export([run/1]).
        run(X) -> {ran, '#{ImplProtocol2}':run(X)}.
        """)

      caller_mfa = {:compiler_test_pausable_protocol_caller, :run, 1}

      # The dispatcher raises for a value with no implementation, building the error first.
      assert run_js(caller, [run: [:a], run: [5]], tmp_dir,
               missing: [{Protocol.UndefinedError, :exception, 1}],
               pausable: [caller_mfa | MapSet.to_list(pausable_mfas)],
               setup_js: page_defs_js(run_js) <> page_defs_js(dispatcher_js)
             ) == [
               {:ok, {:ran, :a}},
               {:missing, {Protocol.UndefinedError, :exception, 1}}
             ]
    end
  end

  describe "build_page_js/4, clause heads of Elixir modules rendered from their BEAM files" do
    setup %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # Renders a page script of the given functions, with the infos of the given Elixir modules and
      # the client_stacktraces option set as given.
      render = fn mfas, modules, stacktraces? ->
        Application.put_env(:hologram, :client_stacktraces, stacktraces?)

        build_page_js(mfas, ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt(modules),
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        )
      end

      [render: render]
    end

    # The functions of the given Elixir module whose clause heads the script registers, each with its
    # visibility.
    defp clause_head_functions(js, module) do
      ~r/Interpreter\.defineFunctionClauseHeads\("#{inspect(module)}", "([^"]+)", (\d+), "(\w+)",/
      |> Regex.scan(js, capture: :all_but_first)
      |> Enum.map(fn [function, arity, visibility] -> {"#{function}/#{arity}", visibility} end)
    end

    test "are registered for the public and private functions with client stacktraces on", %{
      render: render
    } do
      mfas = [{CallGraphModule50, :my_fun_1, 1}, {CallGraphModule50, :my_fun_2, 1}]
      js = render.(mfas, [CallGraphModule50], true)

      assert defined_erlang_functions(js, CallGraphModule50) == ["my_fun_1/1", "my_fun_2/1"]

      assert clause_head_functions(js, CallGraphModule50) == [
               {"my_fun_1/1", "public"},
               {"my_fun_2/1", "private"}
             ]

      assert js =~ ~s/Erlang["is_number\/1"]/
    end

    test "are the same from library IR as from full IR", %{
      module_info_plt: module_info_plt,
      render: render
    } do
      mfas = [{URI, :encode, 2}, {URI, :merge, 2}, {URI, :parse, 1}, {URI, :unpercent, 3}]
      js = render.(mfas, [URI], true)

      assert clause_head_functions(js, URI) == [
               {"encode/2", "public"},
               {"merge/2", "public"},
               {"parse/1", "public"},
               {"unpercent/3", "private"}
             ]

      library_ir_plt = build_missing_module_defs!(PLT.start(), [URI], module_info_plt)
      assert PLT.keys(library_ir_plt) == [{:library_ir, URI}]

      library_ir_js =
        build_page_js(mfas, library_ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt([URI]),
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        )

      assert library_ir_js == js
    end

    test "aren't registered with client stacktraces off", %{render: render} do
      mfas = [{CallGraphModule50, :my_fun_1, 1}, {CallGraphModule50, :my_fun_2, 1}]
      js = render.(mfas, [CallGraphModule50], false)

      assert defined_erlang_functions(js, CallGraphModule50) == ["my_fun_1/1", "my_fun_2/1"]
      refute js =~ "defineFunctionClauseHeads"
    end

    test "are registered only for the functions the bundle holds", %{render: render} do
      js = render.([{CallGraphModule50, :my_fun_3, 1}], [CallGraphModule50], true)

      assert clause_head_functions(js, CallGraphModule50) == [{"my_fun_3/1", "public"}]
    end

    test "are registered for a function with a computed segment size", %{render: render} do
      js = render.([{CallGraphModule50, :my_fun_5, 1}], [CallGraphModule50], true)

      assert defined_erlang_functions(js, CallGraphModule50) == ["my_fun_5/1"]
      assert clause_head_functions(js, CallGraphModule50) == [{"my_fun_5/1", "public"}]
    end

    test "aren't registered for a manually ported function", %{render: render} do
      js = render.([{String, :capitalize, 2}, {String, :trim, 1}], [String], true)
      functions = clause_head_functions(js, String)

      assert {"capitalize/2", "public"} in functions
      refute {"trim/1", "public"} in functions
    end

    test "name only the bundle's own implementations of a protocol", %{render: render} do
      mfas = [
        {FallbackProtocol, :impl_for, 1},
        {FallbackProtocol, :struct_impl_for, 1},
        {FallbackProtocol.Any, :run, 1}
      ]

      heads_js = fn mfas ->
        mfas
        |> render.([FallbackProtocol], true)
        |> String.split("\n")
        |> Enum.find(
          &(&1 =~ ~s/defineFunctionClauseHeads("#{inspect(FallbackProtocol)}", "impl_for"/)
        )
      end

      refute heads_js.(mfas) =~ "is_integer"
      assert heads_js.([{FallbackProtocol.Integer, :run, 1} | mfas]) =~ "is_integer"
    end

    @tag :tmp_dir
    test "give a clause miss its attempted clauses", %{render: render, tmp_dir: tmp_dir} do
      mfas = [{CallGraphModule50, :my_fun_1, 1}, {CallGraphModule50, :my_fun_2, 1}]
      js = render.(mfas, [CallGraphModule50], true)

      caller =
        compile_erlang("""
        -module(compiler_test_clause_heads_caller).
        -export([run/1]).
        run(X) ->
            try '#{CallGraphModule50}':my_fun_1(X)
            catch error:function_clause:Stacktrace ->
                [{M, F, Args, _} | _] = Stacktrace,
                Error = \#{module => M, function => F, arity => length(Args)},
                {Blamed, _} = 'Elixir.FunctionClauseError':blame(Error, Stacktrace),
                {maps:get(kind, Blamed), maps:get(clauses, Blamed)}
            end.
        """)

      node = fn source, match? -> %{match?: match?, source: source} end

      assert [{:ok, public_miss}, {:ok, private_miss}] =
               run_js(caller, [run: [:a], run: [<<1>>]], tmp_dir,
                 setup_js: page_defs_js(js),
                 stacktraces: true
               )

      assert public_miss ==
               {:def,
                [
                  {[node.("value", true)],
                   [{:or, [node.("is_number(value)", false), node.("is_binary(value)", false)]}]}
                ]}

      assert private_miss ==
               {:defp,
                [
                  {[node.("<<first, _rest::binary>> = value", true)], [node.("first > 9", false)]}
                ]}
    end

    @tag :tmp_dir
    test "give a clause miss of a UTF-16 pattern its attempted clauses", %{
      render: render,
      tmp_dir: tmp_dir
    } do
      js = render.([{CallGraphModule50, :my_fun_6, 1}], [CallGraphModule50], true)

      caller =
        compile_erlang("""
        -module(compiler_test_utf16_clause_heads_caller).
        -export([run/1]).
        run(X) ->
            try '#{CallGraphModule50}':my_fun_6(X)
            catch error:function_clause:Stacktrace ->
                [{M, F, Args, _} | _] = Stacktrace,
                Error = \#{module => M, function => F, arity => length(Args)},
                {Blamed, _} = 'Elixir.FunctionClauseError':blame(Error, Stacktrace),
                {maps:get(kind, Blamed), maps:get(clauses, Blamed)}
            end.
        """)

      # Too few bits for a code point, then a tail that isn't whole bytes.
      results =
        run_js(caller, [run: [<<1>>], run: [<<0, 97, 1::1>>]], tmp_dir,
          setup_js: page_defs_js(js),
          stacktraces: true
        )

      miss =
        {:def, [{[%{match?: false, source: "<<codepoint::utf16, _rest::binary>>"}], []}]}

      assert results == [{:ok, miss}, {:ok, miss}]
    end

    @tag :tmp_dir
    test "give a clause miss of a pattern with a computed size its attempted clauses", %{
      render: render,
      tmp_dir: tmp_dir
    } do
      mfas = [{CallGraphModule50, :my_fun_5, 1}, {CallGraphModule50, :my_fun_8, 1}]
      js = render.(mfas, [CallGraphModule50], true)

      caller =
        compile_erlang("""
        -module(compiler_test_computed_size_clause_heads_caller).
        -export([run/2]).
        run(Fun, X) ->
            try '#{CallGraphModule50}':Fun(X)
            catch error:function_clause:Stacktrace ->
                [{M, F, Args, _} | _] = Stacktrace,
                Error = \#{module => M, function => F, arity => length(Args)},
                {Blamed, _} = 'Elixir.FunctionClauseError':blame(Error, Stacktrace),
                {maps:get(kind, Blamed), maps:get(clauses, Blamed)}
            end.
        """)

      # A size past the end, a size that matches with a guard that doesn't hold, and one that raises.
      calls = [
        run: [:my_fun_5, "abc"],
        run: [:my_fun_8, <<8, "a">>],
        run: [:my_fun_8, <<0, "c">>]
      ]

      results = run_js(caller, calls, tmp_dir, setup_js: page_defs_js(js), stacktraces: true)

      node = fn source, match? -> %{match?: match?, source: source} end
      param_5 = "<<size, data::binary-size(size)>>"
      param_8 = "<<size, data::binary-size(:erlang.div(8, size))>>"
      guard_8 = ~s(data > "b")

      assert results == [
               {:ok, {:def, [{[node.(param_5, false)], []}]}},
               {:ok, {:def, [{[node.(param_8, true)], [node.(guard_8, false)]}]}},
               {:ok, {:def, [{[node.(param_8, false)], [node.(guard_8, false)]}]}}
             ]
    end
  end

  describe "build_chunk_reach!/4" do
    setup %{chunk_reach: chunk_reach} do
      chunk_reach
    end

    test "builds the IR and the vertices of an implementation for a struct type no code names",
         %{call_graph: call_graph, ir_plt: ir_plt, result: result} do
      struct_impl =
        Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1.Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

      assert struct_impl in result.built_modules
      assert PLT.member?(ir_plt, struct_impl)
      assert struct_impl in CallGraph.modules(call_graph)
      assert CallGraph.has_vertex?(call_graph, {struct_impl, :my_fun, 1})
    end

    test "builds the IR and the vertices of a struct type no code names, with no implementation",
         %{call_graph: call_graph, ir_plt: ir_plt, result: result} do
      struct = Hologram.Test.Fixtures.Compiler.CallGraph.Module25

      assert struct in result.built_modules
      assert PLT.member?(ir_plt, struct)
      assert struct in CallGraph.modules(call_graph)
      assert CallGraph.has_vertex?(call_graph, {struct, :__struct__, 0})
      assert CallGraph.has_vertex?(call_graph, {struct, :__struct__, 1})
    end

    test "builds the IR of exactly the Elixir modules it returns, besides the ones built before",
         %{
           ir_plt: ir_plt,
           result: result
         } do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

      elixir_modules = Enum.filter(result.built_modules, &Reflection.alias?/1)
      assert list_ir_modules(ir_plt) == Enum.sort([page, protocol | elixir_modules])
    end

    test "returns the client protocols", %{result: result} do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

      assert result.client_protocols == MapSet.new([protocol])
    end

    test "returns the entry vertices of a struct type by the type", %{result: result} do
      struct = Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

      struct_impl =
        Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1.Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

      assert result.entries_by_type[struct] == [
               {struct_impl, :__impl__, 1},
               {struct_impl, :my_fun, 1},
               {struct, :__struct__, 0},
               {struct, :__struct__, 1}
             ]
    end
  end

  @tag :tmp_dir
  test "build_chunk_reach!/4, Erlang modules", %{
    module_info_plt: module_info_plt,
    tmp_dir: tmp_dir
  } do
    page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
    module = :compiler_test_erlang_chunks

    write_erlang_module(
      """
      -module(compiler_test_erlang_chunks).
      -export([run/1]).
      run(X) -> queue:peek(X).
      """,
      module,
      tmp_dir
    )

    call_graph =
      CallGraph.start(
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: module_info_plt
      )

    protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

    struct_impl =
      Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1.Hologram.Test.Fixtures.Compiler.CallGraph.Struct1

    ir_plt = build_missing_ir!(PLT.start(), [page, protocol])
    build_graph_modules!(call_graph, ir_plt, [page, protocol])

    # Only the implementation's chunk reaches the Erlang module.
    CallGraph.add_edge(call_graph, {page, :action, 3}, {protocol, :my_fun, 1})
    CallGraph.add_edge(call_graph, {struct_impl, :my_fun, 1}, {module, :run, 1})

    result = build_chunk_reach!(call_graph, ir_plt, [page], [])

    assert module in result.built_modules
    assert :queue in result.built_modules
    assert PLT.member?(call_graph.erlang_info_plt, module)
    assert CallGraph.has_edge?(call_graph, {module, :run, 1}, {:queue, :peek, 1})
  end

  # Both structs hold a device their chunks write to with file:write/2.
  test "build_chunk_reach!/4, the chunks of the file and IO streams turn no option rule off", %{
    ir_plt: ir_plt
  } do
    pages = Reflection.list_pages()
    call_graph = build_bundle_call_graph!(ir_plt, pages)

    # Their Collectable implementations do the writing, and the chunks hold those only when a page
    # calls the protocol.
    CallGraph.add_edge(call_graph, {hd(pages), :template, 0}, {Enum, :into, 2})

    %{client_protocols: client_protocols, entries_by_type: entries_by_type} =
      build_chunk_reach!(call_graph, ir_plt, pages, Reflection.list_components())

    CallGraph.remove_manually_ported_mfas(call_graph)

    {mfas_by_type, off_rules} =
      CallGraph.list_chunk_mfas_with_off_rules(
        call_graph,
        [],
        Map.take(entries_by_type, [File.Stream, IO.Stream]),
        client_protocols,
        %{mfas: [], shared_mfas: []}
      )

    assert {:file, :write, 2} in mfas_by_type[File.Stream]
    assert {:file, :write, 2} in mfas_by_type[IO.Stream]
    assert off_rules == %{chunks: MapSet.new(), pages: MapSet.new()}
  end

  describe "build_chunk_registry_plt/4" do
    setup do
      # Date's own code, the code Date and DateTime share, and Time's own code.
      bundle_infos_by_signature = %{
        MapSet.new([Date]) => %{bundle_name: "chunk", digest: "AAAAAAAA", entry_name: "59b80f19"},
        MapSet.new([Date, DateTime]) => %{
          bundle_name: "chunk",
          digest: "BBBBBBBB",
          entry_name: "0a1b2c3d"
        },
        MapSet.new([Time]) => %{bundle_name: "chunk", digest: "CCCCCCCC", entry_name: "a6274391"}
      }

      compiler_bundle_info = %{bundle_name: "chunk", digest: "DDDDDDDD", entry_name: "d0d0d0d0"}
      engine_bundle_info = %{bundle_name: "chunk", digest: "EEEEEEEE", entry_name: "e0e0e0e0"}
      unicode_bundle_info = %{bundle_name: "chunk", digest: "UUUUUUUU", entry_name: "a0a0a0a0"}

      used_unicode_bundle_info = %{
        bundle_name: "chunk",
        digest: "VVVVVVVV",
        entry_name: "b0b0b0b0"
      }

      bundle_infos_with_regex =
        Map.merge(bundle_infos_by_signature, %{
          MapSet.new([:regex_compiler]) => compiler_bundle_info,
          MapSet.new([:regex_engine]) => engine_bundle_info
        })

      bundle_infos_with_unicode =
        Map.merge(bundle_infos_with_regex, %{
          MapSet.new([:regex_unicode]) => unicode_bundle_info,
          MapSet.new([:regex_used_unicode]) => used_unicode_bundle_info
        })

      bundle_infos_with_runtime_atoms =
        Map.put(bundle_infos_by_signature, MapSet.new([:runtime_atoms]), %{
          bundle_name: "chunk",
          digest: "FFFFFFFF",
          entry_name: "f0f0f0f0"
        })

      bundle_infos_with_file_system =
        Map.put(bundle_infos_by_signature, MapSet.new([:file_system]), %{
          bundle_name: "chunk",
          digest: "SSSSSSSS",
          entry_name: "c0c0c0c0"
        })

      bundle_infos_with_code_scripts =
        Map.merge(bundle_infos_by_signature, %{
          MapSet.new([:code_loader]) => %{
            bundle_name: "chunk",
            digest: "SSSSSSSS",
            entry_name: "c1c1c1c1"
          },
          MapSet.new([:code_table]) => %{
            bundle_name: "chunk",
            digest: "TTTTTTTT",
            entry_name: "c0c0c0c0"
          }
        })

      build_dir = Path.join("/", "my_build_dir")

      [
        build_dir: build_dir,
        bundle_infos_by_signature: bundle_infos_by_signature,
        bundle_infos_with_code_scripts: bundle_infos_with_code_scripts,
        bundle_infos_with_file_system: bundle_infos_with_file_system,
        bundle_infos_with_regex: bundle_infos_with_regex,
        bundle_infos_with_runtime_atoms: bundle_infos_with_runtime_atoms,
        bundle_infos_with_unicode: bundle_infos_with_unicode,
        opts: [build_dir: build_dir]
      ]
    end

    test "gives a page that preloads no chunk an empty list", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_by_signature, %{MyPage1 => []}, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, []}
    end

    test "lists for a page the chunks its types and the runtime's types need", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [DateTime], MyPage2 => [Date, Version]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_by_signature, chunk_types_by_page, [Time], opts)

      assert PLT.get(plt, {:page, MyPage1}) ==
               {:ok,
                [
                  "BBBBBBBB",
                  "CCCCCCCC"
                ]}

      assert PLT.get(plt, {:page, MyPage2}) ==
               {:ok,
                [
                  "AAAAAAAA",
                  "BBBBBBBB",
                  "CCCCCCCC"
                ]}
    end

    test "lists for a type every chunk whose signature holds it", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature, %{}, [], opts)

      assert plt
             |> PLT.get_all()
             |> Map.delete(:chunks_digest) == %{
               {:type, Date} => [
                 "AAAAAAAA",
                 "BBBBBBBB"
               ],
               {:type, DateTime} => ["BBBBBBBB"],
               {:type, Time} => ["CCCCCCCC"]
             }
    end

    test "adds only the callbacks' own items for the chunks of exception callbacks",
         %{
           bundle_infos_by_signature: bundle_infos_by_signature,
           opts: opts
         } do
      bundle_infos_with_callbacks =
        Map.merge(bundle_infos_by_signature, %{
          MapSet.new([{:blame, KeyError}]) => %{bundle_name: "chunk", digest: "DDDDDDDD"},
          MapSet.new([{:blame, KeyError}, {:exception, KeyError}]) => %{
            bundle_name: "chunk",
            digest: "EEEEEEEE"
          }
        })

      build_items = fn bundle_infos ->
        {plt, _dump_path} =
          build_chunk_registry_plt(bundle_infos, %{MyPage1 => [Date]}, [Time], opts)

        plt
        |> PLT.get_all()
        |> Map.delete(:chunks_digest)
      end

      expected =
        bundle_infos_by_signature
        |> build_items.()
        |> Map.merge(%{
          {:blame, KeyError} => ["DDDDDDDD", "EEEEEEEE"],
          {:exception, KeyError} => ["EEEEEEEE"]
        })

      assert build_items.(bundle_infos_with_callbacks) == expected
    end

    test "gives an exception callback the scripts its chunks need", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      bundle_infos_with_runtime_atoms: bundle_infos_with_runtime_atoms,
      opts: opts
    } do
      bundle_infos =
        bundle_infos_with_regex
        |> Map.merge(bundle_infos_with_runtime_atoms)
        |> Map.merge(%{
          MapSet.new([KeyError]) => %{bundle_name: "chunk", digest: "IIIIIIII"},
          MapSet.new([{:blame, KeyError}]) => %{bundle_name: "chunk", digest: "GGGGGGGG"},
          MapSet.new([{:exception, KeyError}]) => %{bundle_name: "chunk", digest: "HHHHHHHH"}
        })

      script_opts = [
        atom_lookup_types: [{:blame, KeyError}],
        pattern_making_types: %{{:exception, KeyError} => [:regex_engine]}
      ]

      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos, %{}, [], opts ++ script_opts)

      assert PLT.get!(plt, {:blame, KeyError}) == ["FFFFFFFF", "GGGGGGGG"]
      assert PLT.get!(plt, {:exception, KeyError}) == ["EEEEEEEE", "HHHHHHHH"]
      assert PLT.get!(plt, {:type, KeyError}) == ["IIIIIIII"]
    end

    test "gives a page the regex engine's chunk when its code makes a regex pattern", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [:regex_engine, Time], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_regex, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "EEEEEEEE"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC"]}
    end

    test "gives a page the regex compiler's chunk when its code compiles a string", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [:regex_compiler, :regex_engine, Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_regex, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "DDDDDDDD", "EEEEEEEE"]}
    end

    test "gives every page the regex engine's chunk when it is a shared type", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_with_regex,
          chunk_types_by_page,
          [:regex_engine],
          opts
        )

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["EEEEEEEE"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC", "EEEEEEEE"]}
    end

    test "gives Regex the regex engine's chunk, but not a page that names Regex", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_regex, %{MyPage1 => [Regex]}, [Regex], opts)

      assert PLT.get(plt, {:type, Regex}) == {:ok, ["EEEEEEEE"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, []}
    end

    test "gives Regex the regex engine's chunk next to a chunk of its own", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      bundle_infos =
        Map.put(bundle_infos_with_regex, MapSet.new([Regex]), %{
          bundle_name: "chunk",
          digest: "FFFFFFFF",
          entry_name: "0f0f0f0f"
        })

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos, %{MyPage1 => [Regex]}, [], opts)

      assert PLT.get(plt, {:type, Regex}) == {:ok, ["EEEEEEEE", "FFFFFFFF"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["FFFFFFFF"]}
    end

    test "gives a type whose chunk makes regex patterns, and a page naming it, the regex engine's chunk",
         %{
           bundle_infos_with_regex: bundle_infos_with_regex,
           opts: opts
         } do
      opts = Keyword.put(opts, :pattern_making_types, %{Time => [:regex_engine]})
      chunk_types_by_page = %{MyPage1 => [Time], MyPage2 => [DateTime]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_regex, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "EEEEEEEE"]}
      assert PLT.get(plt, {:type, DateTime}) == {:ok, ["BBBBBBBB"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "EEEEEEEE"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["BBBBBBBB"]}
    end

    test "gives a type whose chunk compiles a string, and a page naming it, both regex chunks", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      opts: opts
    } do
      opts =
        Keyword.put(opts, :pattern_making_types, %{
          DateTime => [:regex_engine],
          Time => [:regex_compiler, :regex_engine]
        })

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_regex, %{MyPage1 => [Time]}, [], opts)

      assert PLT.get(plt, {:type, DateTime}) == {:ok, ["BBBBBBBB", "EEEEEEEE"]}
      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "DDDDDDDD", "EEEEEEEE"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "DDDDDDDD", "EEEEEEEE"]}
    end

    test "gives a page all the regex Unicode data with the compiler, and the used one with only the engine",
         %{
           bundle_infos_with_unicode: bundle_infos_with_unicode,
           opts: opts
         } do
      chunk_types_by_page = %{
        MyPage1 => [:regex_compiler, :regex_engine],
        MyPage2 => [:regex_engine],
        MyPage3 => [Time]
      }

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_unicode, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["DDDDDDDD", "EEEEEEEE", "UUUUUUUU"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["EEEEEEEE", "VVVVVVVV"]}
      assert PLT.get(plt, {:page, MyPage3}) == {:ok, ["CCCCCCCC"]}
    end

    # As when only a format: needs the engine.
    test "gives every page the used regex Unicode data when the engine is a shared type", %{
      bundle_infos_with_unicode: bundle_infos_with_unicode,
      opts: opts
    } do
      {plt, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_with_unicode,
          %{MyPage1 => []},
          [:regex_engine],
          opts
        )

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["EEEEEEEE", "VVVVVVVV"]}
    end

    test "gives a page with only the engine all the regex Unicode data when a shared type has the compiler",
         %{
           bundle_infos_with_unicode: bundle_infos_with_unicode,
           opts: opts
         } do
      opts =
        Keyword.put(opts, :pattern_making_types, %{Time => [:regex_compiler, :regex_engine]})

      {plt, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_with_unicode,
          %{MyPage1 => [:regex_engine]},
          [Time],
          opts
        )

      assert PLT.get(plt, {:page, MyPage1}) ==
               {:ok, ["CCCCCCCC", "DDDDDDDD", "EEEEEEEE", "UUUUUUUU"]}
    end

    test "gives a type and an exception callback the regex Unicode data their scripts need", %{
      bundle_infos_with_unicode: bundle_infos_with_unicode,
      opts: opts
    } do
      bundle_infos =
        Map.merge(bundle_infos_with_unicode, %{
          MapSet.new([{:blame, KeyError}]) => %{bundle_name: "chunk", digest: "GGGGGGGG"},
          MapSet.new([{:exception, KeyError}]) => %{bundle_name: "chunk", digest: "HHHHHHHH"}
        })

      opts =
        Keyword.put(opts, :pattern_making_types, %{
          DateTime => [:regex_engine],
          Time => [:regex_compiler, :regex_engine],
          {:blame, KeyError} => [:regex_compiler, :regex_engine],
          {:exception, KeyError} => [:regex_engine]
        })

      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos, %{}, [], opts)

      assert PLT.get!(plt, {:type, DateTime}) == ["BBBBBBBB", "EEEEEEEE", "VVVVVVVV"]
      assert PLT.get!(plt, {:type, Time}) == ["CCCCCCCC", "DDDDDDDD", "EEEEEEEE", "UUUUUUUU"]
      assert PLT.get!(plt, {:blame, KeyError}) == ["DDDDDDDD", "EEEEEEEE", "GGGGGGGG", "UUUUUUUU"]
      assert PLT.get!(plt, {:exception, KeyError}) == ["EEEEEEEE", "HHHHHHHH", "VVVVVVVV"]
    end

    test "gives Regex all the regex Unicode data, and each regex script its own chunk only", %{
      bundle_infos_with_unicode: bundle_infos_with_unicode,
      opts: opts
    } do
      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos_with_unicode, %{}, [], opts)

      assert PLT.get!(plt, {:type, Regex}) == ["EEEEEEEE", "UUUUUUUU"]
      assert PLT.get!(plt, {:type, :regex_compiler}) == ["DDDDDDDD"]
      assert PLT.get!(plt, {:type, :regex_engine}) == ["EEEEEEEE"]
      assert PLT.get!(plt, {:type, :regex_unicode}) == ["UUUUUUUU"]
      assert PLT.get!(plt, {:type, :regex_used_unicode}) == ["VVVVVVVV"]
    end

    test "gives a page with only the engine no regex Unicode data when no fixed regex uses a property",
         %{
           bundle_infos_with_unicode: bundle_infos_with_unicode,
           opts: opts
         } do
      bundle_infos = Map.delete(bundle_infos_with_unicode, MapSet.new([:regex_used_unicode]))

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos, %{MyPage1 => [:regex_engine]}, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["EEEEEEEE"]}
    end

    test "adds no item while the regex chunks are not built", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      scripts = [:regex_compiler, :regex_engine]
      opts = Keyword.put(opts, :pattern_making_types, %{Time => scripts, Version => scripts})

      {plt, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_by_signature,
          %{MyPage1 => [:regex_compiler, :regex_engine, Time]},
          [],
          opts
        )

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, Regex}) == :error
      assert PLT.get(plt, {:type, Version}) == :error
    end

    test "gives a page the chunk with the runtime's atoms only when its code looks up atoms", %{
      bundle_infos_with_runtime_atoms: bundle_infos_with_runtime_atoms,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [:runtime_atoms, Time], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_runtime_atoms, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "FFFFFFFF"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC"]}
    end

    test "gives a type whose chunk looks up atoms, and a page naming it, the chunk with the runtime's atoms",
         %{
           bundle_infos_with_runtime_atoms: bundle_infos_with_runtime_atoms,
           opts: opts
         } do
      opts = Keyword.put(opts, :atom_lookup_types, [Time])
      chunk_types_by_page = %{MyPage1 => [Time], MyPage2 => [DateTime]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_runtime_atoms, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "FFFFFFFF"]}
      assert PLT.get(plt, {:type, DateTime}) == {:ok, ["BBBBBBBB"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "FFFFFFFF"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["BBBBBBBB"]}
    end

    test "gives a type whose chunk makes regex patterns and looks up atoms both scripts", %{
      bundle_infos_with_regex: bundle_infos_with_regex,
      bundle_infos_with_runtime_atoms: bundle_infos_with_runtime_atoms,
      opts: opts
    } do
      bundle_infos = Map.merge(bundle_infos_with_regex, bundle_infos_with_runtime_atoms)

      opts =
        opts
        |> Keyword.put(:atom_lookup_types, [Time])
        |> Keyword.put(:pattern_making_types, %{Time => [:regex_engine]})

      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos, %{}, [], opts)

      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "EEEEEEEE", "FFFFFFFF"]}
    end

    test "gives a page the file system's chunk only when its code uses the file system", %{
      bundle_infos_with_file_system: bundle_infos_with_file_system,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [:file_system, Time], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_file_system, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "SSSSSSSS"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, :file_system}) == {:ok, ["SSSSSSSS"]}
    end

    test "gives every page the file system's chunk when it's among the shared types", %{
      bundle_infos_with_file_system: bundle_infos_with_file_system,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_with_file_system,
          chunk_types_by_page,
          [:file_system],
          opts
        )

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["SSSSSSSS"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC", "SSSSSSSS"]}
    end

    test "gives a type and an exception callback whose chunk uses the file system, and a page naming the type, the file system's chunk",
         %{bundle_infos_with_file_system: bundle_infos_with_file_system, opts: opts} do
      bundle_infos =
        Map.put(bundle_infos_with_file_system, MapSet.new([{:blame, KeyError}]), %{
          bundle_name: "chunk",
          digest: "GGGGGGGG"
        })

      opts = Keyword.put(opts, :file_system_types, [Time, {:blame, KeyError}])
      chunk_types_by_page = %{MyPage1 => [Time], MyPage2 => [DateTime]}

      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:blame, KeyError}) == {:ok, ["GGGGGGGG", "SSSSSSSS"]}
      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "SSSSSSSS"]}
      assert PLT.get(plt, {:type, DateTime}) == {:ok, ["BBBBBBBB"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "SSSSSSSS"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["BBBBBBBB"]}
    end

    test "adds no item when there is no file system's chunk", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      opts = Keyword.put(opts, :file_system_types, [Time])
      chunk_types_by_page = %{MyPage1 => [:file_system, Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_by_signature, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, :file_system}) == :error
    end

    test "adds no item when there is no chunk with the runtime's atoms", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      opts = Keyword.put(opts, :atom_lookup_types, [Time, Version])
      chunk_types_by_page = %{MyPage1 => [:runtime_atoms, Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_by_signature, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC"]}
      assert PLT.get(plt, {:type, :runtime_atoms}) == :error
      assert PLT.get(plt, {:type, Version}) == :error
    end

    test "gives a page the code table's chunk only when its code or the runtime's needs it", %{
      bundle_infos_with_code_scripts: bundle_infos_with_code_scripts,
      opts: opts
    } do
      chunk_types_by_page = %{MyPage1 => [:code_table, Time], MyPage2 => [Time]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_code_scripts, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "TTTTTTTT"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["CCCCCCCC"]}

      {plt_with_shared_type, _dump_path} =
        build_chunk_registry_plt(
          bundle_infos_with_code_scripts,
          chunk_types_by_page,
          [:code_table],
          opts
        )

      assert PLT.get(plt_with_shared_type, {:page, MyPage2}) == {:ok, ["CCCCCCCC", "TTTTTTTT"]}
    end

    test "gives a type whose chunk needs code scripts, and a page naming it, the chunks of the scripts",
         %{
           bundle_infos_with_code_scripts: bundle_infos_with_code_scripts,
           opts: opts
         } do
      opts = Keyword.put(opts, :code_script_types, %{Time => [:code_loader, :code_table]})
      chunk_types_by_page = %{MyPage1 => [Time], MyPage2 => [DateTime]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_with_code_scripts, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:type, Time}) == {:ok, ["CCCCCCCC", "SSSSSSSS", "TTTTTTTT"]}
      assert PLT.get(plt, {:type, DateTime}) == {:ok, ["BBBBBBBB"]}
      assert PLT.get(plt, {:page, MyPage1}) == {:ok, ["CCCCCCCC", "SSSSSSSS", "TTTTTTTT"]}
      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["BBBBBBBB"]}
    end

    test "holds a digest of the build's chunks", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature, %{}, [], opts)

      assert PLT.get(plt, :chunks_digest) ==
               {:ok, CryptographicUtils.short_digest("AAAAAAAA,BBBBBBBB,CCCCCCCC", 16)}
    end

    test "gives the same chunks the same digest whatever signatures hold them", %{opts: opts} do
      bundle_infos_by_signature_1 = %{
        MapSet.new([Date]) => %{bundle_name: "chunk", digest: "AAAAAAAA", entry_name: "59b80f19"},
        MapSet.new([Time]) => %{bundle_name: "chunk", digest: "CCCCCCCC", entry_name: "a6274391"}
      }

      bundle_infos_by_signature_2 = %{
        MapSet.new([Date]) => %{bundle_name: "chunk", digest: "CCCCCCCC", entry_name: "59b80f19"},
        MapSet.new([Time]) => %{bundle_name: "chunk", digest: "AAAAAAAA", entry_name: "a6274391"}
      }

      {plt_1, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature_1, %{}, [], opts)
      {plt_2, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature_2, %{}, [], opts)

      assert PLT.get!(plt_1, :chunks_digest) == PLT.get!(plt_2, :chunks_digest)
    end

    test "gives the build another digest when a chunk's code changes", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      {plt_1, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature, %{}, [], opts)

      changed = put_in(bundle_infos_by_signature[MapSet.new([Time])].digest, "DDDDDDDD")
      {plt_2, _dump_path} = build_chunk_registry_plt(changed, %{}, [], opts)

      assert PLT.get!(plt_1, :chunks_digest) != PLT.get!(plt_2, :chunks_digest)
    end

    test "lists for a page the chunks of the code it shares, sorted among its other ones", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      opts = Keyword.put(opts, :shared_digests_by_page, %{MyPage1 => ["SSSSSSSS", "BBBBAAAA"]})
      chunk_types_by_page = %{MyPage1 => [Date], MyPage2 => [Date]}

      {plt, _dump_path} =
        build_chunk_registry_plt(bundle_infos_by_signature, chunk_types_by_page, [], opts)

      assert PLT.get(plt, {:page, MyPage1}) ==
               {:ok, ["AAAAAAAA", "BBBBAAAA", "BBBBBBBB", "SSSSSSSS"]}

      assert PLT.get(plt, {:page, MyPage2}) == {:ok, ["AAAAAAAA", "BBBBBBBB"]}
      assert PLT.get(plt, {:type, Date}) == {:ok, ["AAAAAAAA", "BBBBBBBB"]}
    end

    test "counts each chunk of the code pages share once in the digest of the build's chunks", %{
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      shared_digests_by_page = %{MyPage1 => ["SSSSSSSS", "BBBBAAAA"], MyPage2 => ["SSSSSSSS"]}
      opts = Keyword.put(opts, :shared_digests_by_page, shared_digests_by_page)

      {plt, _dump_path} = build_chunk_registry_plt(bundle_infos_by_signature, %{}, [], opts)

      digests = "AAAAAAAA,BBBBAAAA,BBBBBBBB,CCCCCCCC,SSSSSSSS"

      assert PLT.get(plt, :chunks_digest) == {:ok, CryptographicUtils.short_digest(digests, 16)}
    end

    test "gives a build with no chunks a digest", %{opts: opts} do
      {plt, _dump_path} = build_chunk_registry_plt(%{}, %{}, [], opts)

      assert PLT.get(plt, :chunks_digest) == {:ok, CryptographicUtils.short_digest("", 16)}
    end

    test "returns the path of the dump in the build dir", %{
      build_dir: build_dir,
      bundle_infos_by_signature: bundle_infos_by_signature,
      opts: opts
    } do
      expected_dump_path = Path.join(build_dir, "chunk_registry.plt")

      assert {%PLT{}, ^expected_dump_path} =
               build_chunk_registry_plt(bundle_infos_by_signature, %{}, [], opts)
    end
  end

  describe "build_code_loader_js/1" do
    test "hands the loader the runtime's classes" do
      result = build_code_loader_js(@js_dir)

      assert String.contains?(
               result,
               ~s'import CodeLoader from "#{@js_dir}/erts/code_loader.mjs";'
             )

      assert String.contains?(
               result,
               "CodeLoader.install({ERTS, HologramBoxedError, HologramInterpreterError, Interpreter, Type});"
             )
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_code_loader_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    test "its bundle holds the loader's file only, with no second copy of the runtime's classes or the table" do
      opts = bundling_opts("build_code_loader_js_1_bundle")

      entry_file_path = Path.join(opts[:tmp_dir], "chunk-00000001.entry.js")
      File.write!(entry_file_path, build_code_loader_js(@js_dir))

      [%{static_source_map_path: source_map_path}] =
        bundle_chunks([{"00000001", entry_file_path}], opts)

      sources =
        source_map_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("sources")
        |> Enum.map(&Path.basename/1)

      assert Enum.sort(sources) == ["chunk-00000001.entry.js", "code_loader.mjs"]
    end
  end

  describe "build_code_table_js/1" do
    test "hands the table the runtime's classes and the names of the preloaded and the other sticky modules" do
      result =
        @js_dir
        |> build_code_table_js()
        |> normalize_newlines()

      assert String.contains?(
               result,
               ~s'import CodeTable from "#{@js_dir}/erts/code_table.mjs";'
             )

      assert String.contains?(result, "CodeTable.install({ERTS, Interpreter, Type});")

      assert [_match, names] = Regex.run(~r/CodeTable\.preLoadedNames = (\[.*\]);/, result)
      assert Jason.decode!(names) == Enum.map(:erlang.pre_loaded(), &Atom.to_string/1)

      assert [_match, sticky_names] = Regex.run(~r/CodeTable\.stickyNames = (\[.*\]);/, result)

      modules =
        sticky_names
        |> Jason.decode!()
        |> Enum.map(&String.to_existing_atom/1)

      assert length(modules) > 200
      assert Enum.all?([:code_server, :compile, :lists], &(&1 in modules))

      for module <- modules, :erlang.module_loaded(module) do
        assert :code.is_sticky(module)
      end
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_code_table_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    test "its bundle holds the table's file only, with no second copy of the runtime's classes" do
      opts = bundling_opts("build_code_table_js_1_bundle")

      entry_file_path = Path.join(opts[:tmp_dir], "chunk-00000001.entry.js")
      File.write!(entry_file_path, build_code_table_js(@js_dir))

      [%{static_source_map_path: source_map_path}] =
        bundle_chunks([{"00000001", entry_file_path}], opts)

      sources =
        source_map_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("sources")
        |> Enum.map(&Path.basename/1)

      assert Enum.sort(sources) == ["chunk-00000001.entry.js", "code_table.mjs"]
    end
  end

  describe "build_error_bundle_js/4" do
    setup %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      # Renders an error bundle of the given functions, with the infos of their modules.
      render = fn mfas ->
        modules =
          mfas
          |> Enum.map(&elem(&1, 0))
          |> Enum.uniq()

        opts = [
          erlang_info_plt: erlang_info_plt(modules),
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]

        build_error_bundle_js(mfas, ir_plt, @mfa_sets, opts)
      end

      [render: render]
    end

    test "leaves the functions and the hand ports for the runtime to define", %{render: render} do
      js =
        [{Module22, :my_fun, 0}, {:lists, :map, 2}]
        |> render.()
        |> normalize_newlines()

      assert js =~ ~s'import ErrorPorts from "#{@js_dir}/elixir/error_ports.mjs";'
      assert js =~ "\nglobalThis.Hologram.pendingErrorCode = (deps) => {\n"

      ported_functions =
        render_ported_functions(CallGraph.error_manually_ported_elixir_mfas(), @js_dir)

      assert js =~ "\n" <> ported_functions.import_statements <> "\n"

      # The entries come before the functions, so that their strings aren't read as atoms of a port.
      assert [_before_entries, functions_js] =
               String.split(js, "\nErrorPorts.entries = #{ported_functions.entries};\n")

      assert defined_erlang_functions(functions_js, Module22) == ["my_fun/0"]
      assert "map/2" in defined_erlang_functions(functions_js, :lists)

      expected_end =
        normalize_newlines("""
        ErrorPorts.provideDeps({Bitstring, HologramBoxedError, Interpreter, Type});
        ErrorPorts.define();
        };\
        """)

      assert String.ends_with?(js, expected_end)
    end

    # The runtime can run it as an inline script too.
    test "tells nobody that it's loaded and doesn't read its own element", %{render: render} do
      js = render.([{Module22, :my_fun, 0}])

      refute js =~ "document."
      refute js =~ "pendingScripts"
    end

    # A page can hold the same module, with a JavaScript module whose state is already in use.
    test "keeps the JavaScript bindings that are already registered", %{render: render} do
      assert render.([{Module18, :my_fun, 0}]) =~
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module18": {"alias_1a": $1}}, true);'
    end

    test "leaves the field names of its structs to the runtime script", %{render: render} do
      refute render.([{Hologram.Component, :__struct__, 0}]) =~ "registerStructFields"
    end

    test "its bundle holds the hand ports only, with no second copy of the runtime's classes", %{
      render: render
    } do
      opts = bundling_opts("build_error_bundle_js_4_bundle")
      entry_file_path = Path.join(opts[:tmp_dir], "chunk-00000001.entry.js")
      File.write!(entry_file_path, render.([{ArithmeticError, :message, 1}]))

      [%{static_source_map_path: source_map_path}] =
        bundle_chunks([{"00000001", entry_file_path}], opts)

      sources =
        source_map_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("sources")
        |> Enum.map(&Path.basename/1)
        |> Enum.sort()

      assert sources == [
               "chunk-00000001.entry.js",
               "erlang_error.mjs",
               "error_deps.mjs",
               "error_ports.mjs",
               "function_clause_error.mjs",
               "undefined_error.mjs"
             ]
    end

    @tag :tmp_dir
    test "its functions replace the stubs that the runtime script has for them", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      render: render,
      tmp_dir: tmp_dir
    } do
      error_mfas = [{ArithmeticError, :message, 1}, {Exception, :message, 1}]
      error_js = render.(error_mfas)

      runtime_js =
        build_runtime_js([{Module22, :my_fun, 0}], ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt([ArithmeticError, Exception, Module22]),
          error_bundle: %{js: error_js, mfas: error_mfas},
          js_dir: @js_dir,
          module_info_plt: module_info_plt,
          subsystems: []
        )

      [stubs_js] = Regex.run(~r/^ErrorCode\.defineStubs\(.*\);$/m, runtime_js)

      # The imports aren't at the top level of the runner's script.
      pending_js =
        Regex.replace(
          ~r/^import (\* as )?(\w+) from "([^"]+)";\r?$/m,
          error_js,
          fn _import, namespace, name, path ->
            binding = if namespace == "", do: "{default: #{name}}", else: name
            url = import_url(Path.relative_to(path, Reflection.root_dir()))
            ~s/const #{binding} = await import("#{url}");/
          end
        )

      setup_js = """
      const {default: ErrorCode} = await import("#{import_url("assets/js/error_code.mjs")}");
      #{stubs_js}
      const stubs = [Elixir_ArithmeticError["message/1"], Elixir_Exception["message/1"]];
      #{pending_js}
      Interpreter.moduleProxy("compiler_test_error_caller")["replaced/0"] = () => Type.boolean(
        Elixir_ArithmeticError["message/1"] !== stubs[0] && Elixir_Exception["message/1"] !== stubs[1]
      );
      """

      caller =
        compile_erlang("""
        -module(compiler_test_error_caller).
        -export([exported/0, replaced/0, run/1]).
        exported() -> erlang:function_exported('Elixir.Exception', message, 1).
        replaced() -> false.
        run(X) -> 'Elixir.Exception':message(X).
        """)

      error = %ArithmeticError{}

      # A stub gives the same message when the bundle lacks the function, so the functions are compared.
      calls = [exported: [], run: [error], replaced: []]

      assert run_js(caller, calls, tmp_dir, setup_js: setup_js) == [
               {:ok, true},
               {:ok, Exception.message(error)},
               {:ok, true}
             ]
    end
  end

  describe "build_ir_plt/1" do
    test "module has BEAM path" do
      assert %PLT{} = ir_plt = build_ir_plt()

      assert %IR.ModuleDefinition{module: %IR.AtomType{value: Hologram.Compiler}} =
               PLT.get!(ir_plt, Hologram.Compiler)
    end

    test "module doesn't have BEAM path" do
      assert %PLT{} = ir_plt = build_ir_plt()
      assert PLT.get(ir_plt, MyModule) == :error
    end

    test "builds IR for the given modules only" do
      assert %PLT{} = ir_plt = build_ir_plt(modules: [Module1])

      assert %IR.ModuleDefinition{} = PLT.get!(ir_plt, Module1)
      assert PLT.get(ir_plt, Hologram.Reflection) == :error
    end

    test "builds a protocol's IR from its consolidated beam when the VM loaded it from its own beam" do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1
      {own_beam_path, consolidated_beam_path} = load_protocol_from_own_beam(protocol)

      ir_plt = build_ir_plt(modules: [protocol])

      assert PLT.get!(ir_plt, protocol) == IR.for_module(protocol, consolidated_beam_path)
      refute PLT.get!(ir_plt, protocol) == IR.for_module(protocol, own_beam_path)
    end

    test "builds a protocol's IR from its consolidated beam while the consolidated dir is off the code path" do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

      {own_beam_path, consolidated_beam_path} =
        load_protocol_from_own_beam(protocol, off_code_path: true)

      ir_plt = build_ir_plt(modules: [protocol])

      assert PLT.get!(ir_plt, protocol) == IR.for_module(protocol, consolidated_beam_path)
      refute PLT.get!(ir_plt, protocol) == IR.for_module(protocol, own_beam_path)
    end

    test "hides the server-only defaults of an entity type" do
      ir_plt = build_ir_plt(modules: [ReadersReport])

      module_def = IR.for_module(ReadersReport)

      assert PLT.get!(ir_plt, ReadersReport) == hide_server_only_defaults(module_def)
      refute PLT.get!(ir_plt, ReadersReport) == module_def
    end

    test "hides the server-only defaults in the struct literals of any module" do
      ir_plt = build_ir_plt(modules: [StructLiterals])

      for name <- [:attribute_struct, :defaults_struct, :nested_attribute_struct] do
        clause = function_clause_ir(PLT.get!(ir_plt, StructLiterals), name)

        refute inspect(clause, limit: :infinity) =~ ":reviewed"
        refute inspect(clause, limit: :infinity) =~ ":steward_id"
      end
    end

    @tag :tmp_dir
    test "raises for a module without debug info, naming it", %{tmp_dir: tmp_dir} do
      module = Hologram.Test.CompilerTest.NoDebugInfoIR
      write_elixir_module_without_debug_info(module, tmp_dir)

      assert_raise Hologram.CompileError, ~r/#{inspect(module)} has no debug info/, fn ->
        build_ir_plt(modules: [module])
      end
    end

    test "fills the given PLT" do
      plt = PLT.start()

      assert build_ir_plt(plt: plt, modules: [Module1]) == plt

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: Module1}}} =
               PLT.get(plt, Module1)

      PLT.stop(plt)
    end
  end

  describe "build_data_model_js/1" do
    test "leaves a function behind that runs the statement given the runtime's classes" do
      expected = """
      "use strict";

      globalThis.Hologram ??= {};

      globalThis.Hologram.pendingDataModel = ((deps) => {
        const {
          Bitstring,
          ERTS,
          ElementRefRegistry,
          HologramBoxedError,
          HologramInterpreterError,
          Interpreter,
          MemoryStorage,
          Type,
          Utils,
        } = deps;

        globalThis.Hologram.sync = {model: {}};
      });

      globalThis.document?.dispatchEvent(new CustomEvent("hologram:dataModelLoaded"));\
      """

      result = build_data_model_js("globalThis.Hologram.sync = {model: {}};")

      assert normalize_newlines(result) == normalize_newlines(expected)
    end

    @tag :tmp_dir
    test "leaves the function behind in a realm without a document", %{tmp_dir: tmp_dir} do
      js = build_data_model_js("globalThis.Hologram.sync = {model: {}};")

      result =
        run_without_document(js, "typeof globalThis.Hologram.pendingDataModel", tmp_dir)

      assert result == "function"
    end

    # The runtime calls the function with these deps (see scriptDeps() in script_deps.mjs).
    test "takes from the deps the classes the runtime hands every script" do
      [_full_match, deps_body] =
        Regex.run(
          ~r/return \{(.*?)\};/s,
          File.read!(Path.join([@root_dir, "assets", "js", "script_deps.mjs"]))
        )

      runtime_deps = Regex.scan(~r/(\w+),/, deps_body, capture: :all_but_first)

      [_full_match, destructured] =
        Regex.run(~r/const \{(.*?)\} = deps;/s, build_data_model_js(""))

      # A single script takes each of the others: the file system's DroppedFileRegistry (see
      # build_file_system_js/1), and the regex engine's Inspector (see build_regex_engine_js/1).
      assert Regex.scan(~r/(\w+),/, destructured, capture: :all_but_first) ==
               runtime_deps -- [["DroppedFileRegistry"], ["Inspector"]]
    end
  end

  describe "build_digest/1" do
    setup do
      bundle_infos = [
        %{static_bundle_path: "/my_static_dir/runtime-AAAAAAAA.js"},
        %{static_bundle_path: "/my_static_dir/page-my_page_1-BBBBBBBB.js"},
        %{static_bundle_path: "/my_static_dir/page-my_page_2-CCCCCCCC.js"},
        %{static_bundle_path: "/my_static_dir/chunk-DDDDDDDD.js"},
        %{static_bundle_path: "/my_static_dir/data-model-EEEEEEEE.js"}
      ]

      [bundle_infos: bundle_infos]
    end

    test "digests the sorted file names of the bundles", %{bundle_infos: bundle_infos} do
      file_names =
        "chunk-DDDDDDDD.js,data-model-EEEEEEEE.js,page-my_page_1-BBBBBBBB.js,page-my_page_2-CCCCCCCC.js,runtime-AAAAAAAA.js"

      assert build_digest(bundle_infos) == CryptographicUtils.short_digest(file_names, 16)
    end

    test "gives the same digest whatever the order of the bundles", %{bundle_infos: bundle_infos} do
      assert bundle_infos
             |> Enum.reverse()
             |> build_digest() == build_digest(bundle_infos)
    end

    test "counts a bundle given twice once", %{bundle_infos: bundle_infos} do
      assert build_digest([List.last(bundle_infos) | bundle_infos]) == build_digest(bundle_infos)
    end

    for {name, old_file_name, new_file_name} <- [
          {"the runtime", "runtime-AAAAAAAA.js", "runtime-FFFFFFFF.js"},
          {"a page", "page-my_page_1-BBBBBBBB.js", "page-my_page_1-FFFFFFFF.js"},
          {"a chunk", "chunk-DDDDDDDD.js", "chunk-FFFFFFFF.js"},
          {"the data model", "data-model-EEEEEEEE.js", "data-model-FFFFFFFF.js"}
        ] do
      test "gives another digest when the bundle of #{name} changes", %{
        bundle_infos: bundle_infos
      } do
        changed =
          Enum.map(bundle_infos, fn %{static_bundle_path: path} ->
            %{
              static_bundle_path:
                String.replace(path, unquote(old_file_name), unquote(new_file_name))
            }
          end)

        assert changed != bundle_infos
        assert build_digest(changed) != build_digest(bundle_infos)
      end
    end

    test "gives another digest when two pages swap the digests of their bundles" do
      bundle_infos_1 = [
        %{static_bundle_path: "/my_static_dir/page-my_page_1-AAAAAAAA.js"},
        %{static_bundle_path: "/my_static_dir/page-my_page_2-BBBBBBBB.js"}
      ]

      bundle_infos_2 = [
        %{static_bundle_path: "/my_static_dir/page-my_page_1-BBBBBBBB.js"},
        %{static_bundle_path: "/my_static_dir/page-my_page_2-AAAAAAAA.js"}
      ]

      assert build_digest(bundle_infos_1) != build_digest(bundle_infos_2)
    end

    test "gives a build with no bundles a digest" do
      assert build_digest([]) == CryptographicUtils.short_digest("", 16)
    end
  end

  describe "build_graph_modules!/3" do
    setup %{module_info_plt: module_info_plt} do
      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      [call_graph: call_graph]
    end

    test "builds Elixir modules from their BEAM files", %{call_graph: call_graph} do
      ir_plt = PLT.start()

      assert build_graph_modules!(call_graph, ir_plt, [Enum]) == call_graph

      assert CallGraph.has_edge?(call_graph, {Enum, :into, 2}, {Enum, :into_protocol, 2})
      assert PLT.member?(call_graph.erlang_info_plt, Enum)
      assert PLT.keys(ir_plt) == [{:library_ir, Enum}]
    end

    test "builds Erlang modules from their BEAM files", %{call_graph: call_graph} do
      ir_plt = PLT.start()

      build_graph_modules!(call_graph, ir_plt, [:code])

      assert CallGraph.has_edge?(call_graph, {:code, :get_object_code, 1}, {:code, :call, 1})
      assert PLT.member?(call_graph.erlang_info_plt, :code)
      refute PLT.member?(ir_plt, :code)
    end

    test "doesn't build the modules they reach", %{call_graph: call_graph} do
      build_graph_modules!(call_graph, PLT.start(), [Enum])

      assert CallGraph.has_vertex?(call_graph, {Enumerable, :reduce, 3})
      refute PLT.member?(call_graph.erlang_info_plt, Enumerable)
    end

    # Two modules, since a single one is built in the caller and not in a task.
    test "waits until the graph holds the modules", %{call_graph: call_graph} do
      ir_plt = PLT.start()
      modules = [CallGraphModule45, CallGraphModule46]

      change = fn -> build_graph_modules!(call_graph, ir_plt, modules) end
      assert_waits_for_agent(call_graph, change, 2)

      assert CallGraph.modules(call_graph) == MapSet.new(modules)
      assert CallGraph.has_vertex?(call_graph, {CallGraphModule45, :my_fun_3, 0})
      assert CallGraph.has_vertex?(call_graph, {CallGraphModule46, :my_fun, 1})
    end

    for client_stacktraces? <- [false, true] do
      test "builds the same graph from library IR as from full IR with client stacktraces set to #{client_stacktraces?}",
           %{call_graph: call_graph} do
        on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
        Application.put_env(:hologram, :client_stacktraces, unquote(client_stacktraces?))

        modules = [Code, Date, Enum, Enumerable, Hologram.Reflection, Kernel, Module1]
        full_ir_plt = build_missing_ir!(PLT.start(), modules)
        ir_plt = PLT.start()

        full_ir_call_graph =
          CallGraph.start(
            erlang_info_plt: PLT.start(),
            erlang_js_dir: @erlang_js_dir,
            module_info_plt: call_graph.module_info_plt
          )

        build_graph_modules!(full_ir_call_graph, full_ir_plt, modules)
        build_graph_modules!(call_graph, ir_plt, modules)

        assert PLT.member?(ir_plt, {:library_ir, Kernel})
        refute PLT.member?(ir_plt, Kernel)

        edges = CallGraph.edges(call_graph)
        full_ir_edges = CallGraph.edges(full_ir_call_graph)

        # The IR gives this edge, not the compiled code.
        assert Enum.any?(edges, &match?({{Kernel, _, _}, {:indirect_call, _, _, _}}, &1))

        assert Enum.sort(edges) == Enum.sort(full_ir_edges)
      end
    end
  end

  describe "build_index_needs/3" do
    @entity2_table "test_fixtures_entity_module2"
    @entity41_table "test_fixtures_entity_module41"

    defp index_need(table, eq, range \\ nil, order \\ []) do
      %{
        table: table,
        eq: MapSet.new(eq),
        range: range,
        range_sorted: false,
        order: order,
        nulls_first: MapSet.new(),
        null_checked: MapSet.new()
      }
    end

    defp index_needs(query_shapes) do
      mapping = Mapper.derive!([Entity2, Entity34, Entity39, Entity40, Entity41], [])

      build_index_needs([], query_shapes, mapping)
    end

    # A derived field's body is read wherever it is written, like any chain the code writes.
    test "needs what a query the code writes filters on" do
      query_shape = {Entity2, [filter: [[b: {:==, 1}]]]}

      assert index_need(@entity2_table, ["b"]) in index_needs([query_shape])
    end

    test "needs what a derived field's query reads, whether it starts at an alias or a module attribute" do
      module_info_plt = stage_callers_plt([QueryChainsModule11])

      %{QueryChainsModule11 => query_shapes} = list_query_shapes(module_info_plt, PLT.start())

      alias_need = index_need(@entity2_table, ["a"], nil, ["created_at"])
      attribute_need = index_need(@entity2_table, ["b"], nil, ["a"])

      needs = index_needs(query_shapes)
      other_needs = index_needs([])

      assert alias_need in needs
      assert attribute_need in needs

      refute alias_need in other_needs
      refute attribute_need in other_needs
    end

    test "needs what a query a macro's body builds itself reads" do
      module_info_plt = stage_callers_plt([QueryChainsModule12])

      %{QueryChainsModule12 => query_shapes} = list_query_shapes(module_info_plt, PLT.start())

      public_need = index_need(@entity2_table, [], nil, ["b"])
      private_need = index_need(@entity2_table, ["a"])

      needs = index_needs(query_shapes)
      other_needs = index_needs([])

      assert public_need in needs
      assert private_need in needs

      refute public_need in other_needs
      refute private_need in other_needs
    end

    test "needs what an entity type's read rules ask, whatever the code writes" do
      assert index_need(@entity41_table, ["public"]) in index_needs([])
    end

    test "needs what a query the code writes reads, a pinned value standing in" do
      query_shape =
        {Entity2,
         [
           filter: [[a: {:==, %Placeholder{name: :a}}]],
           sort: [:b],
           take: [5]
         ]}

      assert index_need(@entity2_table, ["a"], nil, ["b"]) in index_needs([query_shape])
    end

    test "leaves out a query shape the stages refuse" do
      query_shape = {Entity2, [filter: [[unknown: {:==, 1}]]]}

      assert index_needs([query_shape]) == index_needs([])
    end

    test "leaves out a query shape on a type the mapping doesn't hold" do
      query_shape = {Entity1, [take: [1]]}

      assert index_needs([query_shape]) == index_needs([])
    end

    test "lists each need once" do
      query_shape = {Entity2, [filter: [[b: {:==, 1}]]]}
      needs = index_needs([query_shape, query_shape])

      assert needs == Enum.uniq(needs)
      assert needs == index_needs([query_shape])
    end
  end

  describe "build_index_needs_plt/2" do
    test "holds the needs and dumps beside the other build artifacts" do
      needs = [
        %{
          table: "my_table",
          eq: MapSet.new(["a"]),
          range: nil,
          range_sorted: false,
          order: [],
          nulls_first: MapSet.new(),
          null_checked: MapSet.new()
        }
      ]

      {plt, dump_path} = build_index_needs_plt(needs, build_dir: "/my_build_dir")

      assert PLT.get_all(plt) == %{needs: needs}
      assert dump_path == "/my_build_dir/index_needs.plt"
    end
  end

  describe "build_kept_page_reach/4" do
    setup do
      info = fn component? ->
        %{digest: 1, mtime: 1, size: 1, page?: false, component?: component?}
      end

      module_info_plt =
        PLT.start()
        |> PLT.put(Module1, info.(false))
        |> PLT.put(Module2, info.(true))
        |> PLT.put(Module3, info.(true))
        |> PLT.put(SessionUserComponent, info.(true))
        |> PLT.put(OtherContextComponent, info.(true))

      [module_info_plt: module_info_plt]
    end

    test "keeps the modules a page reaches, the struct types it names included",
         %{module_info_plt: module_info_plt} do
      reach = %{
        mfas: [{Module1, :fun_1, 0}, {Module3, :fun_2, 1}, {Module2, :fun_3, 0}],
        types: [Module4]
      }

      assert build_kept_page_reach([{Module1, reach}], [], module_info_plt, PLT.start()) == %{
               Module1 => %{
                 atoms: MapSet.new(),
                 checks_permissions?: false,
                 modules: MapSet.new([Module1, Module2, Module3, Module4]),
                 query_chains: [],
                 reads_session_user?: false,
                 impl_modules: MapSet.new()
               }
             }
    end

    test "marks the pages given as checking permissions", %{module_info_plt: module_info_plt} do
      reach = %{mfas: [], types: []}

      assert %{
               Module1 => %{checks_permissions?: true},
               Module11 => %{checks_permissions?: false}
             } =
               build_kept_page_reach(
                 [{Module1, reach}, {Module11, reach}],
                 [Module1],
                 module_info_plt,
                 PLT.start()
               )
    end

    test "marks the pages reaching a component that reads the session user from the context", %{
      module_info_plt: module_info_plt
    } do
      reading_reach = %{mfas: [{SessionUserComponent, :template, 0}], types: []}

      # A component taking another key from the context reads no session user.
      other_reach = %{
        mfas: [{Module2, :fun_3, 0}, {OtherContextComponent, :template, 0}],
        types: []
      }

      assert %{
               Module1 => %{reads_session_user?: true},
               Module11 => %{reads_session_user?: false}
             } =
               build_kept_page_reach(
                 [{Module1, reading_reach}, {Module11, other_reach}],
                 [],
                 module_info_plt,
                 PLT.start()
               )
    end

    # What a page's code names of the model, read without walking it: the atom literals of every
    # function it reaches but Elixir's, Hologram's and an entity type's generated ones, which name
    # every relationship it declares.
    test "keeps the atoms the functions a page reaches spell", %{
      module_info_plt: module_info_plt
    } do
      info = %{digest: 1, mtime: 1, size: 1, page?: false, component?: false}

      module_info_plt =
        module_info_plt
        |> PLT.put(Module48, info)
        |> PLT.put(Entity16, Map.put(info, :entity?, true))
        |> PLT.put(Enum, info)
        |> PLT.put(Hologram.Commons.StringUtils, info)

      # Enum.map/2 and StringUtils.starts_with_lowercase?/1 spell atoms of their own: :lists and
      # String among them.
      reach = %{
        mfas: [
          {Module48, :names, 0},
          {Entity16, :__relationships__, 0},
          {Enum, :map, 2},
          {Hologram.Commons.StringUtils, :starts_with_lowercase?, 1}
        ],
        types: []
      }

      assert %{Module1 => %{atoms: atoms}} =
               build_kept_page_reach([{Module1, reach}], [], module_info_plt, PLT.start())

      assert atoms == MapSet.new([:not_a_relationship, :title])
    end

    # A component's generated functions hold what the app wrote, its prop defaults among them.
    test "keeps the atoms a component's generated functions spell", %{
      module_info_plt: module_info_plt
    } do
      info = %{digest: 1, mtime: 1, size: 1, page?: false, component?: true}
      module_info_plt = PLT.put(module_info_plt, Module49, info)

      reach = %{mfas: [{Module49, :__props__, 0}], types: []}

      assert %{Module1 => %{atoms: atoms}} =
               build_kept_page_reach([{Module1, reach}], [], module_info_plt, PLT.start())

      assert :secrets in atoms
    end

    test "keeps what the functions erlc inlined write", %{module_info_plt: module_info_plt} do
      info = %{digest: 1, mtime: 1, size: 1, page?: false, component?: false}
      module_info_plt = PLT.put(module_info_plt, Module52, info)
      ir_plt = PLT.start()

      call_graph = CallGraph.start(erlang_info_plt: PLT.start(), erlang_js_dir: @erlang_js_dir)
      build_graph_modules!(call_graph, ir_plt, [Module52])

      mfas =
        for {Module52, _function, _arity} = mfa <-
              call_graph
              |> CallGraph.get_graph()
              |> Digraph.reachable([{Module52, :my_fun_1, 1}]) do
          mfa
        end

      refute {Module52, :my_fun_2, 1} in mfas

      reach = [{Module1, %{mfas: mfas, types: []}}]

      assert %{Module1 => %{atoms: atoms, query_chains: [_chain]}} =
               build_kept_page_reach(reach, [], module_info_plt, ir_plt)

      assert :first_helper in atoms
      assert :second_helper in atoms
      refute :unrelated in atoms
    end

    # An entity type's generated functions aren't read, but what they call is.
    test "keeps what the functions erlc inlined in a generated function write", %{
      module_info_plt: module_info_plt
    } do
      info = %{digest: 1, mtime: 1, size: 1, page?: false, component?: false, entity?: true}
      module_info_plt = PLT.put(module_info_plt, Module52, info)

      reach = %{mfas: [{Module52, :__my_fun_5__, 1}], types: []}

      assert %{Module1 => %{atoms: atoms}} =
               build_kept_page_reach([{Module1, reach}], [], module_info_plt, PLT.start())

      assert :first_helper in atoms
      refute :generated in atoms
    end

    test "answers for every page it was given", %{module_info_plt: module_info_plt} do
      reach = %{mfas: [], types: []}

      assert build_kept_page_reach(
               [{Module1, reach}, {Module11, reach}],
               [],
               module_info_plt,
               PLT.start()
             ) ==
               %{
                 Module1 => %{
                   atoms: MapSet.new(),
                   checks_permissions?: false,
                   modules: MapSet.new(),
                   query_chains: [],
                   reads_session_user?: false,
                   impl_modules: MapSet.new()
                 },
                 Module11 => %{
                   atoms: MapSet.new(),
                   checks_permissions?: false,
                   modules: MapSet.new(),
                   query_chains: [],
                   reads_session_user?: false,
                   impl_modules: MapSet.new()
                 }
               }
    end
  end

  describe "build_missing_ir!/2" do
    test "builds the IR of modules the PLT doesn't hold" do
      ir_plt = PLT.start()

      build_missing_ir!(ir_plt, [Module1, Module2])

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: Module1}}} =
               PLT.get(ir_plt, Module1)

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: Module2}}} =
               PLT.get(ir_plt, Module2)
    end

    test "leaves the entries it holds alone" do
      ir_plt = PLT.put(PLT.start(), Module1, :ir_1)

      build_missing_ir!(ir_plt, [Module1, Module2])

      assert PLT.get(ir_plt, Module1) == {:ok, :ir_1}
      assert {:ok, %IR.ModuleDefinition{}} = PLT.get(ir_plt, Module2)
    end

    test "lists no consolidated beam when the PLT holds every module" do
      ir_plt = PLT.put(PLT.start(), Module1, :ir_1)

      count =
        count_calls({Reflection, :list_consolidated_beams, 0}, fn ->
          build_missing_ir!(ir_plt, [Module1])
        end)

      assert count == 0
    end

    test "returns the PLT" do
      ir_plt = PLT.start()

      assert build_missing_ir!(ir_plt, [Module1]) == ir_plt
    end

    test "reads a module recompiled in memory from its BEAM file" do
      module = Module26
      {^module, bytecode, _beam_path} = :code.get_object_code(module)
      {:module, ^module} = :code.load_binary(module, [], bytecode)

      on_exit(fn ->
        :code.purge(module)
        {:module, ^module} = :code.load_file(module)
      end)

      ir_plt = build_missing_ir!(PLT.start(), [module])

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: ^module}}} =
               PLT.get(ir_plt, module)
    end

    # Reproduces the state Phoenix's code reloader leaves behind in an umbrella:
    # it compiles with --purge-consolidation-path-if-stale, which removes the
    # umbrella root consolidated dir while the protocol modules stay loaded from
    # it. Resolving such a module through :code.which/1 alone raises, which is
    # what the single-app path would do here - see the removal note on
    # Hologram.Compiler.resolve_beam_source/2.
    # TODO: Remove when resolve_beam_source/2 goes (see the removal note there).
    test "umbrella project, module loaded from a purged consolidated beam" do
      module = Module26
      {^module, bytecode, _beam_path} = :code.get_object_code(module)

      # The module's own beam stays on the code path - only the consolidated copy
      # it gets reloaded from below is gone.
      {:module, ^module} =
        :code.load_binary(module, ~c"/removed/consolidated/#{module}.beam", bytecode)

      on_exit(fn ->
        :code.purge(module)
        {:module, ^module} = :code.load_file(module)
      end)

      ir_plt = PLT.start()
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")

      Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
        build_missing_ir!(ir_plt, [module])
      end)

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: ^module}}} =
               PLT.get(ir_plt, module)
    end
  end

  describe "build_missing_module_defs!/3" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, false)
    end

    test "builds library IR of Elixir's and Hologram's modules, and full IR of the rest", %{
      module_info_plt: module_info_plt
    } do
      library_modules = [Hologram.Reflection, Inspect.Hologram.Query, URI]

      # Enumerable has a consolidated beam.
      full_ir_modules = [Enumerable, Module1]

      ir_plt =
        build_missing_module_defs!(
          PLT.start(),
          library_modules ++ full_ir_modules,
          module_info_plt
        )

      keys = PLT.keys(ir_plt)
      library_keys = Enum.map(library_modules, &{:library_ir, &1})

      assert Enum.sort(keys) == Enum.sort(library_keys ++ full_ir_modules)

      for module <- library_modules do
        {:ok, debug_info} =
          module
          |> :code.which()
          |> BeamFile.debug_info()

        assert PLT.get!(ir_plt, {:library_ir, module}) ==
                 {false, LibraryIR.build(module, debug_info, false)}
      end

      for module <- full_ir_modules do
        assert PLT.get!(ir_plt, module) == IR.for_module(module)
      end
    end

    # A protocol of Elixir's the VM loaded from Elixir's own beam. URI stands in for one, since the VM
    # can't do without the real ones while a test loads them again.
    @tag :tmp_dir
    test "builds full IR of a module of Elixir's with a consolidated beam", %{
      module_info_plt: module_info_plt,
      tmp_dir: tmp_dir
    } do
      consolidated_dir = Path.join(tmp_dir, "consolidated")
      File.mkdir!(consolidated_dir)

      URI
      |> :code.which()
      |> File.cp!(Path.join(consolidated_dir, "#{URI}.beam"))

      on_exit(fn -> Code.delete_path(consolidated_dir) end)
      Code.append_path(consolidated_dir)

      ir_plt = build_missing_module_defs!(PLT.start(), [URI], module_info_plt)

      assert PLT.keys(ir_plt) == [URI]
    end

    test "builds full IR of a module the module info PLT doesn't hold" do
      ir_plt = build_missing_module_defs!(PLT.start(), [URI], PLT.start())

      assert PLT.keys(ir_plt) == [URI]
    end

    test "builds full IR of every module without a module info PLT" do
      ir_plt = build_missing_module_defs!(PLT.start(), [URI], nil)

      assert PLT.keys(ir_plt) == [URI]
    end

    test "builds library IR with clause heads with client stacktraces on", %{
      module_info_plt: module_info_plt
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      ir_plt = build_missing_module_defs!(PLT.start(), [Module1, URI], module_info_plt)

      {:ok, debug_info} =
        URI
        |> :code.which()
        |> BeamFile.debug_info()

      assert PLT.get_all(ir_plt) == %{
               {:library_ir, URI} => {true, LibraryIR.build(URI, debug_info, true)},
               Module1 => IR.for_module(Module1)
             }
    end

    test "reads a protocol's consolidated beam when the VM loaded it from its own beam", %{
      module_info_plt: module_info_plt
    } do
      load_protocol_from_own_beam(FallbackProtocol)

      protocol_info_plt =
        module_info_plt
        |> PLT.clone()
        |> PLT.put(FallbackProtocol, %{})

      ir_plt = build_missing_module_defs!(PLT.start(), [FallbackProtocol], protocol_info_plt)

      consolidated_beam = Reflection.list_consolidated_beams()[FallbackProtocol]

      assert PLT.get_all(ir_plt) == %{
               FallbackProtocol => IR.for_module(FallbackProtocol, consolidated_beam)
             }
    end

    test "leaves the entries it holds alone, without listing the consolidated beams", %{
      module_info_plt: module_info_plt
    } do
      items = [
        {Module1, :full_ir_1},
        {URI, :full_ir_2},
        {{:library_ir, Enum}, {false, :library_ir}}
      ]

      ir_plt = PLT.start(items: items)

      count =
        count_calls({Reflection, :list_consolidated_beams, 0}, fn ->
          assert build_missing_module_defs!(ir_plt, [Enum, Module1, URI], module_info_plt) ==
                   ir_plt
        end)

      assert count == 0
      assert PLT.get_all(ir_plt) == Map.new(items)
    end

    test "rebuilds library IR built with another client stacktraces setting", %{
      module_info_plt: module_info_plt
    } do
      ir_plt = PLT.put(PLT.start(), {:library_ir, URI}, {true, :library_ir})

      build_missing_module_defs!(ir_plt, [URI], module_info_plt)

      assert {false, %IR.ModuleDefinition{}} = PLT.get!(ir_plt, {:library_ir, URI})
    end

    @tag :tmp_dir
    test "builds full IR of a module in the Hologram namespace that isn't Hologram's own", %{
      tmp_dir: tmp_dir
    } do
      module = Hologram.CompilerTestAppModule

      write_elixir_module(
        "defmodule #{inspect(module)}, do: def(run, do: :ok)",
        module,
        tmp_dir
      )

      module_info_plt = PLT.start(items: [{module, %{}}])
      ir_plt = build_missing_module_defs!(PLT.start(), [module], module_info_plt)

      assert PLT.get_all(ir_plt) == %{module => IR.for_module(module)}
    end

    @tag :tmp_dir
    test "hides a default that becomes server-only between two builds in the clause heads of an app's module in the Hologram namespace",
         %{tmp_dir: tmp_dir} do
      Application.put_env(:hologram, :client_stacktraces, true)

      entity = Hologram.CompilerTestAppEntity
      holder = Hologram.CompilerTestAppEntityHolder

      write_entity = fn opts ->
        write_elixir_module(
          """
          defmodule #{inspect(entity)} do
            use Hologram.Entity

            attribute :token, :string, #{opts}
          end
          """,
          entity,
          tmp_dir
        )
      end

      write_entity.(~s/default: "token-default"/)

      write_elixir_module(
        """
        defmodule #{inspect(holder)} do
          @blank %#{inspect(entity)}{}

          def blank?(@blank), do: true
        end
        """,
        holder,
        tmp_dir
      )

      holder_info =
        holder
        |> :code.which()
        |> Reflection.beam_info()

      module_info_plt = PLT.start(items: [{holder, holder_info}])
      ir_plt = PLT.start()

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      # The part of the holder's script that registers its clause heads.
      clause_heads_js = fn ->
        js =
          build_page_js([{holder, :blank?, 1}], ir_plt, @mfa_sets,
            erlang_info_plt: call_graph.erlang_info_plt,
            js_dir: @js_dir,
            module_info_plt: module_info_plt
          )

        [clause_heads_js] =
          Regex.run(
            ~r/Interpreter\.defineFunctionClauseHeads\("#{inspect(holder)}", .*/,
            js
          )

        clause_heads_js
      end

      build_graph_modules!(call_graph, ir_plt, [holder])
      assert clause_heads_js.() =~ "token-default"

      # Compiling a module that is loaded or on the code path warns that it's redefined.
      tmp_dir
      |> Path.join("#{entity}.beam")
      |> File.rm!()

      :code.delete(entity)
      :code.purge(entity)

      # The holder's BEAM file stays the same.
      write_entity.(~s/default: "token-default", server_only: true/)

      # What the compile task does for a changed entity type.
      dependents = CallGraph.list_struct_dependents(call_graph, ir_plt, [entity], [entity])
      delete_module_ir(ir_plt, dependents.callers)
      build_graph_modules!(call_graph, ir_plt, [holder])

      assert dependents.callers == [holder]
      refute clause_heads_js.() =~ "token-default"
    end
  end

  describe "build_module_info_plt!/3" do
    test "adds an entry for every Elixir module that has a BEAM, none for the rest" do
      assert %PLT{} = plt = build_module_info_plt!(PLT.start(), nil)

      assert %{digest: digest, page?: false, component?: false} =
               PLT.get!(plt, Hologram.Reflection)

      assert is_integer(digest)
      assert PLT.get(plt, MyModule) == :error
      assert PLT.get(plt, Kernel.SpecialForms) == :error
    end

    test "marks pages and components" do
      plt = build_module_info_plt!(PLT.start(), nil)

      assert %{page?: true} = PLT.get!(plt, Hologram.Test.Fixtures.Reflection.Module2)
      assert %{component?: true} = PLT.get!(plt, Hologram.Test.Fixtures.Reflection.Module3)
    end

    test "entries match beam_info/1" do
      plt = build_module_info_plt!(PLT.start(), nil)
      beam_path = :code.which(Hologram.Reflection)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reads a protocol from its consolidated beam when the VM loaded it from its own beam" do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1
      {own_beam_path, consolidated_beam_path} = load_protocol_from_own_beam(protocol)

      plt = build_module_info_plt!(PLT.start(), nil)

      assert PLT.get!(plt, protocol) == Reflection.beam_info(consolidated_beam_path)
      refute PLT.get!(plt, protocol) == Reflection.beam_info(own_beam_path)
    end

    test "reads a protocol from its consolidated beam while the consolidated dir is off the code path" do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1

      {own_beam_path, consolidated_beam_path} =
        load_protocol_from_own_beam(protocol, off_code_path: true)

      plt = build_module_info_plt!(PLT.start(), nil)

      assert PLT.get!(plt, protocol) == Reflection.beam_info(consolidated_beam_path)
      refute PLT.get!(plt, protocol) == Reflection.beam_info(own_beam_path)
    end

    test "reuses the old entry when the BEAM is untouched and older than the dump" do
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime} = File.stat!(beam_path, time: :posix)
      old_info = %{Reflection.beam_info(beam_path) | digest: 1, page?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, mtime + 1)

      assert PLT.get!(plt, Hologram.Reflection) == old_info
    end

    test "reads the BEAM when it was written within a second of the dump" do
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
      old_info = %{digest: 1, mtime: mtime, size: size, page?: true, component?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, mtime)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reads the BEAM when its size differs from the old entry" do
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
      old_info = %{digest: 1, mtime: mtime, size: size + 1, page?: true, component?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, mtime + 1)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reads the BEAM when its mtime differs from the old entry" do
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
      old_info = %{digest: 1, mtime: mtime - 1, size: size, page?: true, component?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, mtime + 1)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reads the BEAM when the old entry lacks a key beam_info/1 returns now" do
      # The entry shape a dump written by an older Hologram holds. A path dependency or the
      # project itself keeps its build dir across Hologram changes, so such a dump can be read.
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
      old_info = %{digest: 1, mtime: mtime, size: size, page?: true, component?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, mtime + 1)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reads every BEAM when there is no previous dump" do
      beam_path = :code.which(Hologram.Reflection)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
      old_info = %{digest: 1, mtime: mtime, size: size, page?: true, component?: true}
      old_plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      plt = build_module_info_plt!(old_plt, nil)

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "leaves out the ignored modules, keeps the others" do
      ignored_modules = [Enum, Hologram.Reflection]

      full_plt = build_module_info_plt!(PLT.start(), nil)

      plt = build_module_info_plt!(PLT.start(), nil, ignored_modules: MapSet.new(ignored_modules))

      full_infos = PLT.get_all(full_plt)

      assert Enum.all?(ignored_modules, &Map.has_key?(full_infos, &1))
      assert PLT.get_all(plt) == Map.drop(full_infos, ignored_modules)
    end
  end

  describe "build_module_metadata/1" do
    test "maps each module to its application" do
      module_info_plt = PLT.put(PLT.start(), [{Hologram.Reflection, %{}}, {Enum, %{}}])

      assert build_module_metadata(module_info_plt) == %{
               Enum => %{app: :elixir},
               Hologram.Reflection => %{app: :hologram}
             }
    end

    test "gives nil for the application of a module no loaded application lists" do
      module_info_plt = PLT.put(PLT.start(), Aaa.Bbb, %{})

      assert build_module_metadata(module_info_plt) == %{Aaa.Bbb => %{app: nil}}
    end
  end

  test "build_page_digest_plt/2" do
    build_dir = Path.join("/", "my_build_dir")
    opts = [build_dir: build_dir]

    bundle_info = [
      %{
        bundle_name: "page",
        digest: "my-digest-1",
        entry_name: MyPage1
      },
      %{
        bundle_name: "runtime",
        digest: "my-digest-2",
        entry_name: nil
      },
      %{
        bundle_name: "page",
        digest: "my-digest-3",
        entry_name: MyPage2
      }
    ]

    expected_page_digest_plt_dump_path =
      Path.join(build_dir, Reflection.page_digest_plt_dump_file_name())

    assert {%PLT{} = plt, ^expected_page_digest_plt_dump_path} =
             build_page_digest_plt(bundle_info, opts)

    assert PLT.get_all(plt) == %{MyPage1 => "my-digest-1", MyPage2 => "my-digest-3"}
  end

  describe "build_reach!/2" do
    setup %{module_info_plt: module_info_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: page_module_info_plt(module_info_plt, page)
        )

      ir_plt = build_missing_ir!(PLT.start(), [page])
      build_graph_modules!(call_graph, ir_plt, [page])

      [
        built_modules: build_reach!(call_graph, ir_plt),
        call_graph: call_graph,
        ir_plt: ir_plt
      ]
    end

    test "builds the IR and the vertices of what the page reaches", %{
      built_modules: built_modules,
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      layout = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

      assert layout in built_modules
      assert PLT.member?(ir_plt, layout)
      assert layout in CallGraph.modules(call_graph)
      assert CallGraph.has_vertex?(call_graph, {layout, :template, 0})
    end

    test "builds neither the IR nor the vertices of a module nothing reaches", %{
      built_modules: built_modules,
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      unreached_module = Hologram.Test.Fixtures.Compiler.CallGraph.Module9

      refute unreached_module in built_modules
      refute PLT.member?(ir_plt, unreached_module)
      refute unreached_module in CallGraph.modules(call_graph)
    end

    test "builds the IR of exactly the Elixir modules it returns, besides the page", %{
      built_modules: built_modules,
      ir_plt: ir_plt
    } do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      elixir_modules = Enum.filter(built_modules, &Reflection.alias?/1)
      assert list_ir_modules(ir_plt) == Enum.sort([page | elixir_modules])
    end

    # has_role?/2 is ported to JavaScript. Its Elixir body calls Hologram.DB, whose callbacks start the
    # migrator.
    test "doesn't build what only the Elixir body of a ported function reaches", %{
      module_info_plt: module_info_plt
    } do
      modules =
        Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
        |> grow_page_graph({Hologram.Auth, :has_role?, 2}, module_info_plt)
        |> CallGraph.modules()

      refute Hologram.Migrator in modules
    end

    test "builds nothing on a second walk over the same graph", %{
      call_graph: call_graph,
      ir_plt: ir_plt
    } do
      assert build_reach!(call_graph, ir_plt) == []
    end
  end

  describe "build_reach!/2, Elixir modules" do
    setup %{module_info_plt: module_info_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      # Grows a graph with the page's template calling the given functions.
      build_reach = fn callees ->
        call_graph =
          CallGraph.start(
            erlang_info_plt: PLT.start(),
            erlang_js_dir: @erlang_js_dir,
            module_info_plt: page_module_info_plt(module_info_plt, page)
          )

        ir_plt = build_missing_ir!(PLT.start(), [page])
        build_graph_modules!(call_graph, ir_plt, [page])

        Enum.each(callees, &CallGraph.add_edge(call_graph, {page, :template, 0}, &1))
        build_reach!(call_graph, ir_plt)

        {call_graph, ir_plt}
      end

      [build_reach: build_reach]
    end

    # The compiled code tests the type in place, and nothing else on the page calls the function.
    test "puts the functions the clause heads call on the page only with client stacktraces on",
         %{
           build_reach: build_reach,
           module_info_plt: module_info_plt
         } do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      for stacktraces? <- [true, false] do
        Application.put_env(:hologram, :client_stacktraces, stacktraces?)

        {call_graph, _ir_plt} =
          build_reach.([{CallGraphModule50, :my_fun_1, 1}])

        page_mfas =
          call_graph
          |> CallGraph.get_graph()
          |> CallGraph.list_page_mfas(page, PLT.start(), module_info_plt)

        assert {CallGraphModule50, :my_fun_2, 1} in page_mfas
        assert {:erlang, :is_number, 1} in page_mfas == stacktraces?
      end
    end

    test "builds a module from its BEAM file", %{build_reach: build_reach} do
      {call_graph, ir_plt} =
        build_reach.([{CallGraphModule45, :my_fun_1, 1}])

      lambda = {CallGraphModule45, :"-my_fun_1/1-fun-0-", 1}

      assert CallGraph.has_edge?(call_graph, {CallGraphModule45, :my_fun_1, 1}, lambda)
      assert lambda in reached_vertices(call_graph)
      assert {CallGraphModule46, :my_fun, 1} in reached_vertices(call_graph)
      assert PLT.member?(call_graph.erlang_info_plt, CallGraphModule45)
      assert PLT.member?(ir_plt, CallGraphModule45)
      assert CallGraphModule45 in CallGraph.modules(call_graph)
    end

    test "builds a protocol from its consolidated BEAM file while its dir is off the code path",
         %{
           build_reach: build_reach
         } do
      {_own_beam_path, consolidated_beam_path} =
        load_protocol_from_own_beam(FallbackProtocol, off_code_path: true)

      {call_graph, _ir_plt} = build_reach.([{FallbackProtocol, :run, 1}])

      info = PLT.get!(call_graph.erlang_info_plt, FallbackProtocol)

      assert info.beam_path == consolidated_beam_path
      assert check_erlang_modules(call_graph) == []
    end

    # The caller is an Erlang module, so that its calls are read from its BEAM file.
    @tag :tmp_dir
    test "gives a missing module an info, so that a call of its function can pause", %{
      build_reach: build_reach,
      tmp_dir: tmp_dir
    } do
      caller = :compiler_test_missing_elixir_caller
      missing_module = Hologram.Test.Fixtures.Compiler.NotExisting

      write_erlang_module(
        """
        -module(#{caller}).
        -export([run/1]).
        run(X) -> {'#{missing_module}':my_fun(X)}.
        """,
        caller,
        tmp_dir
      )

      {call_graph, ir_plt} = build_reach.([{caller, :run, 1}])

      assert PLT.get!(call_graph.erlang_info_plt, missing_module).digest == {:missing, []}
      refute PLT.member?(ir_plt, missing_module)
      refute missing_module in CallGraph.modules(call_graph)

      pausable_mfas = PausableFunctions.list(call_graph.erlang_info_plt, MapSet.new())
      assert {caller, :run, 1} in pausable_mfas
      assert {missing_module, :my_fun, 1} in pausable_mfas
    end

    @tag :tmp_dir
    test "gives a module with a BEAM file that isn't in the module info PLT an info without functions",
         %{
           build_reach: build_reach,
           tmp_dir: tmp_dir
         } do
      module = Hologram.Test.Fixtures.Compiler.NotListed

      write_erlang_module(
        "-module('#{module}').\n-export([run/0]).\nrun() -> ok.",
        module,
        tmp_dir
      )

      caller = :compiler_test_unlisted_caller

      write_erlang_module(
        "-module(#{caller}).\n-export([run/1]).\nrun(X) -> {'#{module}':my_fun(X)}.",
        caller,
        tmp_dir
      )

      {call_graph, ir_plt} = build_reach.([{caller, :run, 1}])

      info = PLT.get!(call_graph.erlang_info_plt, module)
      assert CompiledErlang.unlisted?(info)
      assert info.compiled == %{}

      refute PLT.member?(ir_plt, module)
      refute module in CallGraph.modules(call_graph)

      pausable_mfas = PausableFunctions.list(call_graph.erlang_info_plt, MapSet.new())
      refute {module, :my_fun, 1} in pausable_mfas
    end

    test "gives a module the dynamic calls of its IR", %{build_reach: build_reach} do
      {call_graph, _ir_plt} =
        build_reach.([{CallGraphModule47, :my_fun_2, 1}])

      dynamic_call =
        {:dynamic_call, {CallGraphModule47, :my_fun_3, 1}, :__schema__, 1, {:param, 0}}

      assert CallGraph.has_edge?(call_graph, {CallGraphModule47, :my_fun_2, 1}, dynamic_call)
    end
  end

  describe "build_reach!/2, Erlang modules" do
    setup %{module_info_plt: module_info_plt} do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: page_module_info_plt(module_info_plt, page)
        )

      ir_plt = build_missing_ir!(PLT.start(), [page])
      build_graph_modules!(call_graph, ir_plt, [page])

      # Grows the graph with the page's template calling the given functions.
      build_reach = fn callees ->
        Enum.each(callees, &CallGraph.add_edge(call_graph, {page, :template, 0}, &1))

        build_reach!(call_graph, ir_plt)
      end

      [
        build_reach: build_reach,
        call_graph: call_graph,
        erlang_info_plt: call_graph.erlang_info_plt,
        ir_plt: ir_plt
      ]
    end

    @tag :tmp_dir
    test "adds the edges of a compiled function", %{
      build_reach: build_reach,
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_edges

      write_erlang_module(
        """
        -module(compiler_test_erlang_edges).
        -export([run/2]).
        run(F, X) -> {helper(F(X)), lists:reverse(X), 'Elixir.Enum':reverse(X)}.
        helper(X) -> {X}.
        """,
        module,
        tmp_dir
      )

      built_modules = build_reach.([{module, :run, 2}])

      assert module in built_modules
      assert Enum in built_modules
      assert CallGraph.has_vertex?(call_graph, {Enum, :reverse, 1})
      assert %{compiled: %{{:run, 2} => _calls}} = PLT.get!(erlang_info_plt, module)

      edges = CallGraph.edges(call_graph)

      for callee <- [
            CallGraph.callback_call_vertex(),
            {module, :helper, 1},
            {:lists, :reverse, 1},
            {Enum, :reverse, 1}
          ] do
        assert {{module, :run, 2}, callee} in edges
      end
    end

    test "gives a hand-ported function's module an entry and the port no edges", %{
      build_reach: build_reach,
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt
    } do
      assert :lists in build_reach.([{:lists, :reverse, 2}])

      assert {:reverse, 2} in PLT.get!(erlang_info_plt, :lists).skipped

      edges = CallGraph.edges(call_graph)
      refute Enum.any?(edges, fn {source, _target} -> source == {:lists, :reverse, 2} end)
    end

    @tag :tmp_dir
    test "builds what Elixir code that only Erlang code calls reaches", %{
      build_reach: build_reach,
      call_graph: call_graph,
      ir_plt: ir_plt,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_rounds

      write_erlang_module(
        """
        -module(compiler_test_erlang_rounds).
        -export([run/1]).
        run(X) -> 'Elixir.Hologram.Test.Fixtures.Compiler.Module51':my_fun(X).
        """,
        module,
        tmp_dir
      )

      built_modules = build_reach.([{module, :run, 1}])

      assert module in built_modules
      assert Module51 in built_modules
      assert :queue in built_modules
      assert PLT.member?(ir_plt, Module51)
      refute PLT.member?(ir_plt, module)

      assert CallGraph.has_edge?(call_graph, {module, :run, 1}, {Module51, :my_fun, 1})
      assert CallGraph.has_edge?(call_graph, {Module51, :my_fun, 1}, {:queue, :peek, 1})
      assert {:queue, :peek, 1} in reached_vertices(call_graph)
    end

    if NativeRecord.supported?() do
      @tag :tmp_dir
      test "adds an edge to the records of the module that defines them", %{
        build_reach: build_reach,
        call_graph: call_graph,
        erlang_info_plt: erlang_info_plt,
        tmp_dir: tmp_dir
      } do
        module = :compiler_test_erlang_records

        write_erlang_module(
          """
          -module(compiler_test_erlang_records).
          -export([run/0]).
          -record #point{x = 0}.
          run() -> #point{x = 1}.
          """,
          module,
          tmp_dir
        )

        build_reach.([{module, :run, 0}])
        records_vertex = CallGraph.records_vertex(module)

        assert PLT.get!(erlang_info_plt, module).records?
        assert CallGraph.has_edge?(call_graph, {module, :run, 0}, records_vertex)
        assert records_vertex in reached_vertices(call_graph)
      end
    end

    @tag :tmp_dir
    test "adds no edges of a skipped function", %{
      build_reach: build_reach,
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_skipped

      write_erlang_module(
        """
        -module(compiler_test_erlang_skipped).
        -export([native/1]).
        -nifs([native/1]).
        native(X) -> queue:peek(X).
        """,
        module,
        tmp_dir
      )

      built_modules = build_reach.([{module, :native, 1}])

      assert module in built_modules
      assert {:native, 1} in PLT.get!(erlang_info_plt, module).skipped
      assert {module, :native, 1} in reached_vertices(call_graph)

      edges = CallGraph.edges(call_graph)
      refute Enum.any?(edges, fn {source, _target} -> source == {module, :native, 1} end)
    end

    test "gives a module with no BEAM file an entry", %{
      build_reach: build_reach,
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      module = :compiler_test_erlang_missing

      assert module in build_reach.([{module, :run, 0}])
      assert PLT.get!(erlang_info_plt, module).digest == {:missing, []}

      assert build_reach!(call_graph, ir_plt) == []
    end
  end

  describe "build_file_system_js/1" do
    test "hands the class the runtime's classes, and the runtime the class" do
      result =
        @js_dir
        |> build_file_system_js()
        |> normalize_newlines()

      assert String.contains?(result, ~s'import FileSystem from "#{@js_dir}/file_system.mjs";')

      assert String.contains?(
               result,
               normalize_newlines("""
               FileSystem.provideDeps({
                 Bitstring,
                 DroppedFileRegistry: deps.DroppedFileRegistry,
                 ERTS,
                 Type,
               });

               ERTS.fileSystem = FileSystem;
               """)
             )
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_file_system_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    test "its bundle holds the class's file only, with no second copy of the runtime's classes" do
      opts = bundling_opts("build_file_system_js_1_bundle")

      sources =
        @js_dir
        |> build_file_system_js()
        |> script_bundle_sources("/file_system.mjs", opts)

      assert sources == ["file_system.mjs"]
    end
  end

  describe "build_regex_compiler_js/1" do
    test "hands the compiler the runtime's classes, and the runtime the compiler" do
      result =
        @js_dir
        |> build_regex_compiler_js()
        |> normalize_newlines()

      assert String.contains?(
               result,
               ~s'import RegexCompiler from "#{@js_dir}/erts/regex/regex_compiler.mjs";'
             )

      expected_defs =
        normalize_newlines("""
        RegexCompiler.provideDeps({Bitstring, ERTS, Type});
        RegexCompiler.providePropertyNames(#{RegexUnicode.names_literal()});
        ERTS.regexCompiler = RegexCompiler;
        """)

      assert String.contains?(result, expected_defs)

      refute String.contains?(result, "RegexEngine")
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_regex_compiler_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    test "its bundle holds the compiler's files only, and none but the deps' that the engine's holds" do
      opts = bundling_opts("build_regex_compiler_js_1_bundle")

      compiler_sources =
        @js_dir
        |> build_regex_compiler_js()
        |> script_bundle_sources("/erts/regex/", opts)

      engine_sources =
        @js_dir
        |> build_regex_engine_js()
        |> script_bundle_sources("/erts/regex/", opts)

      assert compiler_sources == [
               "regex_ast_encoder.mjs",
               "regex_auto_possessifier.mjs",
               "regex_class_folding.mjs",
               "regex_compiler.mjs",
               "regex_crlf_starts.mjs",
               "regex_deps.mjs",
               "regex_later_character.mjs",
               "regex_lookbehind_captures.mjs",
               "regex_minimum_length.mjs",
               "regex_needed_character.mjs",
               "regex_parse_error.mjs",
               "regex_parser.mjs",
               "regex_property_names.mjs",
               "regex_risky_length.mjs",
               "regex_torn_starts.mjs"
             ]

      assert Enum.filter(compiler_sources, &(&1 in engine_sources)) == ["regex_deps.mjs"]
    end
  end

  describe "build_regex_engine_js/1" do
    test "hands the engine the runtime's classes, and the runtime the engine" do
      result =
        @js_dir
        |> build_regex_engine_js()
        |> normalize_newlines()

      assert String.contains?(
               result,
               ~s'import RegexEngine from "#{@js_dir}/erts/regex/regex_engine.mjs";'
             )

      assert String.contains?(
               result,
               "RegexEngine.provideDeps({Bitstring, ERTS, Inspector: deps.Inspector, Interpreter, Type});\nERTS.regex = RegexEngine;"
             )

      refute String.contains?(result, "RegexCompiler")
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_regex_engine_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    test "its bundle holds the engine's files only, with no second copy of the runtime's classes" do
      opts = bundling_opts("build_regex_engine_js_1_bundle")

      sources =
        @js_dir
        |> build_regex_engine_js()
        |> script_bundle_sources("/erts/regex/", opts)

      assert "regex_engine.mjs" in sources
      refute "regex_parser.mjs" in sources
    end
  end

  describe "build_regex_unicode_js/1" do
    test "gives the runtime the data of every property" do
      result =
        @js_dir
        |> build_regex_unicode_js()
        |> normalize_newlines()

      assert String.contains?(
               result,
               ~s'import RegexUnicode from "#{@js_dir}/erts/unicode/regex_unicode.mjs";'
             )

      assert String.contains?(
               result,
               "ERTS.regexUnicode = new RegexUnicode({unassigned:#{UnicodeLiterals.unassigned()},regex:#{UnicodeLiterals.regex()}});"
             )
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_regex_unicode_js(@js_dir)

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end
  end

  describe "build_regex_used_unicode_js/2" do
    test "gives the runtime the data of the given properties" do
      properties = ["LC", "Lu"]
      {unassigned, regex} = UnicodeDifferences.used_regex_literals(properties)

      result =
        properties
        |> build_regex_used_unicode_js(@js_dir)
        |> normalize_newlines()

      assert String.contains?(
               result,
               "ERTS.usedRegexUnicode = new RegexUnicode({unassigned:#{unassigned},regex:#{regex}});"
             )

      assert byte_size(result) < byte_size(build_regex_unicode_js(@js_dir))
    end
  end

  describe "build_runtime_atoms_js/1" do
    test "registers the given names, each once and in order, and nothing else" do
      result = build_runtime_atoms_js(["zzz", "put_state", "a \"quoted\" one", "zzz"])

      assert registered_atoms(result) == ["a \"quoted\" one", "put_state", "zzz"]

      refute result =~ "import "
      refute result =~ "defineElixirFunction"
      refute result =~ "defineErlangFunction"
    end

    test "leaves its code for the runtime to define, under its own digest" do
      result = build_runtime_atoms_js(["put_state"])

      assert String.contains?(result, "globalThis.Hologram.pendingScripts.push({")
      assert String.contains?(result, "define: ((deps) => {")

      assert String.ends_with?(
               result,
               ~s/globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));/
             )
    end

    @tag :tmp_dir
    test "leaves its code behind in a realm without a document, with no digest", %{
      tmp_dir: tmp_dir
    } do
      js = "globalThis.Hologram = {};\n" <> build_runtime_atoms_js(["put_state"])

      result =
        run_without_document(
          js,
          "globalThis.Hologram.pendingScripts.map(({define, digest}) => [typeof define, typeof digest])",
          tmp_dir
        )

      assert result == [["function", "undefined"]]
    end
  end

  describe "build_runtime_js/5" do
    setup do
      on_exit(fn ->
        Application.delete_env(:hologram, :client_error_overlay)
        Application.delete_env(:hologram, :client_stacktraces)
      end)
    end

    test "asks no module whether it is a protocol or an implementation, or declares JS imports, when given the module info PLT",
         %{
           erlang_info_plt: erlang_info_plt,
           ir_plt: ir_plt,
           module_info_plt: module_info_plt,
           runtime_mfas: runtime_mfas
         } do
      {without_plt, checks_without_plt} =
        count_module_self_checks(fn ->
          build_runtime_js(
            runtime_mfas,
            ir_plt,
            @mfa_sets,
            [],
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir,
            subsystems: [:data_layer]
          )
        end)

      {with_plt, checks_with_plt} =
        count_module_self_checks(fn ->
          build_runtime_js(
            runtime_mfas,
            ir_plt,
            @mfa_sets,
            [],
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir,
            module_info_plt: module_info_plt,
            subsystems: [:data_layer]
          )
        end)

      assert with_plt == without_plt
      assert checks_without_plt > 0
      assert checks_with_plt == 0
    end

    test "gives the same script from library IR as from full IR with client stacktraces on", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      opts = [
        erlang_info_plt: erlang_info_plt,
        js_dir: @js_dir,
        module_info_plt: module_info_plt,
        subsystems: [:data_layer]
      ]

      modules = list_ir_modules(runtime_mfas, module_info_plt)
      library_ir_plt = build_missing_module_defs!(PLT.start(), modules, module_info_plt)
      assert PLT.member?(library_ir_plt, {:library_ir, Enum})

      js = build_runtime_js(runtime_mfas, ir_plt, @mfa_sets, [], opts)

      assert js =~ "defineFunctionClauseHeads"
      assert build_runtime_js(runtime_mfas, library_ir_plt, @mfa_sets, [], opts) == js
    end

    @tag :tmp_dir
    test "registers its atoms only when it looks up atoms", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      tmp_dir: tmp_dir
    } do
      mfas = [{Module24, :action, 3}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: [:data_layer]]

      without_lookup = build_runtime_js(mfas, ir_plt, @mfa_sets, [], opts)

      with_lookup =
        build_runtime_js([{:erlang, :_existing_atom, 1} | mfas], ir_plt, @mfa_sets, [], opts)

      refute without_lookup =~ "registerAtoms"

      names = registered_atoms(with_lookup)

      # One that a function body names, and one that Hologram's own JS makes.
      assert "put_state" in names
      assert "Elixir.Hologram.Template.TrustedHTML" in names

      entry_file_path = Path.join(tmp_dir, "runtime.entry.js")
      File.write!(entry_file_path, with_lookup)

      error_entry_file_path = Path.join(tmp_dir, "runtime-errors.entry.js")
      File.write!(error_entry_file_path, "")

      assert list_runtime_body_atoms(entry_file_path, error_entry_file_path, @js_dir) == names
    end

    test "holds a stub for each function of the error bundle, before its own functions", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]
      error_mfas = [{ArithmeticError, :message, 1}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: []]

      js =
        build_runtime_js(
          mfas,
          ir_plt,
          @mfa_sets,
          [],
          [error_bundle: %{js: "", mfas: error_mfas}] ++ opts
        )

      assert js =~ ~s'import ErrorCode from "#{@js_dir}/error_code.mjs";'
      assert defined_erlang_functions(js, ArithmeticError) == []

      assert rendered_error_stubs(js) ==
               error_mfas
               |> list_error_stubs(@mfa_sets, opts)
               |> Map.new()

      [before_stubs, after_stubs] = String.split(js, "ErrorCode.defineStubs(")
      refute before_stubs =~ "defineErlangFunction"
      assert after_stubs =~ "defineErlangFunction"

      refute build_runtime_js(mfas, ir_plt, @mfa_sets, [], opts) =~ "ErrorCode"
    end

    test "registers the field names of the error bundle's structs", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      mfas = [{Module22, :my_fun, 0}]
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: []]
      error_bundle = %{js: "", mfas: [{URI.Error, :__struct__, 0}]}

      refute build_runtime_js(mfas, ir_plt, @mfa_sets, [], opts) =~ ~s/"URI.Error"/

      assert build_runtime_js(mfas, ir_plt, @mfa_sets, [], [error_bundle: error_bundle] ++ opts) =~
               ~s/"URI.Error"/
    end

    test "registers the error bundle's atoms when its own code or the bundle's looks up atoms",
         %{erlang_info_plt: erlang_info_plt, ir_plt: ir_plt} do
      mfas = [{Module22, :my_fun, 0}]
      lookup_mfa = {:erlang, :_existing_atom, 1}

      render = fn mfas, error_mfas ->
        error_bundle = %{js: ~s/Type.atom("my_error_atom")/, mfas: error_mfas}

        build_runtime_js(mfas, ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          error_bundle: error_bundle,
          js_dir: @js_dir,
          subsystems: []
        )
      end

      refute render.(mfas, []) =~ "registerAtoms"
      assert "my_error_atom" in registered_atoms(render.([lookup_mfa | mfas], []))
      assert "my_error_atom" in registered_atoms(render.(mfas, [lookup_mfa]))
    end

    test "renders the port that styles ANSI codes only when it's reached", %{
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      # As the compile lists them, since the Elixir code of ported functions reaches IO.ANSI.
      runtime_mfas =
        call_graph
        |> CallGraph.clone()
        |> CallGraph.remove_manually_ported_mfas()
        |> CallGraph.list_runtime_mfas()

      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: [:data_layer]]
      ansi_mfas = [{IO.ANSI, :red, 0}, {:io, :_style_ansi_text, 2}]

      without_ansi = build_runtime_js(runtime_mfas, ir_plt, @mfa_sets, [], opts)

      with_ansi =
        build_runtime_js(runtime_mfas ++ ansi_mfas, ir_plt, @mfa_sets, [], opts)

      refute without_ansi =~ "_style_ansi_text"
      assert with_ansi =~ ~s/defineErlangFunction("io", "_style_ansi_text", 2/
    end

    test "renders the port that explains format errors only when it's reached", %{
      call_graph: call_graph,
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      # As the compile lists them.
      runtime_mfas =
        call_graph
        |> CallGraph.clone()
        |> CallGraph.remove_manually_ported_mfas()
        |> CallGraph.list_runtime_mfas()

      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: [:data_layer]]
      format_mfas = [{:erl_stdlib_errors, :_check_io_format, 3}, {:io, :format, 2}]

      without_format = build_runtime_js(runtime_mfas, ir_plt, @mfa_sets, [], opts)

      with_format =
        build_runtime_js(runtime_mfas ++ format_mfas, ir_plt, @mfa_sets, [], opts)

      # The runtime has the port's name either way, since it looks the port up by it.
      definition = ~s/defineErlangFunction("erl_stdlib_errors", "_check_io_format", 3/

      refute without_format =~ definition
      assert with_format =~ definition
    end

    test "renders nothing for the records vertex of a module that defines no records", %{
      ir_plt: ir_plt
    } do
      mfas = [{:lists, :reverse, 2}]
      mfas_with_records = [CallGraph.records_vertex(:lists) | mfas]

      opts = [erlang_info_plt: erlang_info_plt([:lists]), js_dir: @js_dir, subsystems: []]
      expected = build_runtime_js(mfas, ir_plt, @mfa_sets, [], opts)

      assert build_runtime_js(mfas_with_records, ir_plt, @mfa_sets, [], opts) == expected
    end

    test "gives the runtime the manually ported functions before it starts", %{ir_plt: ir_plt} do
      opts = [erlang_info_plt: PLT.start(), js_dir: @js_dir, subsystems: []]

      js =
        []
        |> build_runtime_js(ir_plt, @mfa_sets, [], opts)
        |> normalize_newlines()

      ported_functions =
        []
        |> list_runtime_ported_mfas()
        |> render_ported_functions(@js_dir)

      entries_statement = "\nPortedFunctions.entries = #{ported_functions.entries};\n"

      # The imports come after the runtime's own.
      assert [runtime_imports, _rest] =
               String.split(js, "\n" <> ported_functions.import_statements <> "\n")

      assert runtime_imports =~ ~s'import Utils from "#{@js_dir}/utils.mjs";'

      assert [before_entries, after_entries] = String.split(js, entries_statement)
      assert after_entries =~ "Hologram.run("

      names =
        list_runtime_ported_function_names([], CallGraph.manually_ported_elixir_mfas())

      assert String.ends_with?(
               before_entries,
               ~s'\nPortedFunctions.digest = "#{ported_functions_digest(names)}";\n'
             )
    end

    test "gives the runtime only the given manually ported functions, and the clause heads of their modules",
         %{ir_plt: ir_plt} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      ported_mfas = [{FunctionClauseError, :message, 1}, {String, :trim, 1}]

      opts = [
        erlang_info_plt: PLT.start(),
        js_dir: @js_dir,
        ported_mfas: ported_mfas,
        subsystems: []
      ]

      js =
        []
        |> build_runtime_js(ir_plt, @mfa_sets, [], opts)
        |> normalize_newlines()

      # The error bundle defines the other one.
      ported_functions = render_ported_functions([{String, :trim, 1}], @js_dir)

      assert js =~ "\n#{ported_functions.import_statements}\n\nconst startTime"
      assert js =~ "\nPortedFunctions.entries = #{ported_functions.entries};\n"

      assert js =~
               ~s'\nPortedFunctions.digest = "#{ported_functions_digest(["String.trim/1"])}";\n'

      assert js =~ render_manually_ported_clause_heads(ir_plt, [], ported_mfas)

      refute js =~ ~s/defineFunctionClauseHeads("Code"/
    end

    test "gives the runtime the data layer's manually ported functions only when the build ships the data layer",
         %{ir_plt: ir_plt} do
      opts = [erlang_info_plt: PLT.start(), js_dir: @js_dir]
      entry = ~s'["Hologram.DB", "create/1", "public", PortedElixirHologramDB["create/1"]]'

      import_statement =
        ~s'import * as PortedElixirHologramDB from "#{@js_dir}/elixir/hologram/db.mjs";'

      js_with = build_runtime_js([], ir_plt, @mfa_sets, [], [{:subsystems, [:data_layer]} | opts])
      js_without = build_runtime_js([], ir_plt, @mfa_sets, [], [{:subsystems, []} | opts])

      assert js_with =~ entry
      assert js_with =~ import_statement

      refute js_without =~ "PortedElixirHologramDB"
    end

    test "renders reachable function defs", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      enum_functions = defined_erlang_functions(js, Enum)
      assert "reduce/3" in enum_functions
      assert "reduce_range/5" in enum_functions

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Enum", "reduce", 3, "public"/
             )

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Enum", "reduce_range", 5, "private"/
             )

      string_chars_functions = defined_erlang_functions(js, String.Chars)
      assert "to_string/1" in string_chars_functions
      assert "impl_for!/1" in string_chars_functions

      # The implementation for a struct type is not in the runtime, and the dispatcher names it:
      # it is loaded in a chunk.
      implementation = "Elixir.String.Chars.Hologram.Test.Fixtures.Compiler.CallGraph.Module12"
      refute String.contains?(js, ~s/const m = "#{implementation}"/)
      assert String.contains?(js, ~s/$Type_atom("#{implementation}")/)

      assert String.contains?(js, ~s/Interpreter.defineErlangFunction("erlang", "error", 1/)

      assert String.contains?(
               js,
               ~s/Interpreter.defineNotImplementedErlangFunction("beam_lib", "chunks", 2/
             )
    end

    test "renders a module's functions ordered by name and arity", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      enum_js = compiled_module_js(js, Enum)

      {reduce_pos, _length} = :binary.match(enum_js, ~s/defineErlangFunction(m, "reduce", 3/)

      {reduce_range_pos, _length} =
        :binary.match(enum_js, ~s/defineErlangFunction(m, "reduce_range", 5/)

      assert reduce_pos < reduce_range_pos
    end

    test "starts the runtime without waiting for a page script", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      result =
        runtime_mfas
        |> build_runtime_js(ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )
        |> normalize_newlines()

      assert String.contains?(result, "\n\nHologram.run();\n\n")
      refute String.contains?(result, "pageScriptLoaded")
    end

    test "renders the clause heads of manually ported functions", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Code", "ensure_compiled", 1, "public", [{params: (context) => [Type.variablePattern("module_0")], guards: [(context) => Erlang["is_atom\/1"](context.vars.module_0)], blame: {params: ["module"], guards: [{source: "is_atom(module)", test: (context) => Erlang["is_atom\/1"](context.vars.module_0)}]}}]);/
             )

      # A default argument makes the ported arity differ from the raised one.
      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Task", "await", 2, "public"/
             )

      # A port can also raise for a private function of its module.
      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("String", "list_contains?", 4, "private"/
             )

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("String.Tokenizer", "continue", 6, "private"/
             )

      # The clause heads of String.Unicode's ports are left out.
      refute String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("String.Unicode", "downcase"/
             )
    end

    test "renders the clause heads of a subsystem's manually ported functions when it ships", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      for module_name <-
            ~w(Hologram.Auth Hologram.DB Hologram.Entity Hologram.Job Hologram.Query.Stage) do
        assert String.contains?(js, ~s/Interpreter.defineFunctionClauseHeads("#{module_name}", /)
      end
    end

    test "leaves out the clause heads of a subsystem's manually ported functions when it doesn't ship",
         %{
           erlang_info_plt: erlang_info_plt,
           ir_plt: ir_plt,
           runtime_mfas: runtime_mfas
         } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: []
        )

      for module_name <-
            ~w(Hologram.Auth Hologram.DB Hologram.Entity Hologram.Job Hologram.Query.Stage) do
        refute String.contains?(js, ~s/Interpreter.defineFunctionClauseHeads("#{module_name}", /)
      end

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Task", "await", 2, "public"/
             )
    end

    test "renders no clause heads when client stacktraces are disabled", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, false)

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      refute String.contains?(js, "defineFunctionClauseHeads")
    end

    test "injects the client config when the presentation settings are enabled", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_error_overlay, true)
      Application.put_env(:hologram, :client_stacktraces, true)

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               "globalThis.Hologram.config = {errorOverlay: true, inspectLimit: #{%Inspect.Opts{}.limit}, liveReload: true, maxBatchSize: 8000000, stacktraces: true};"
             )
    end

    test "injects the client config when the presentation settings are disabled", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_error_overlay, false)
      Application.put_env(:hologram, :client_stacktraces, false)

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               "globalThis.Hologram.config = {errorOverlay: false, inspectLimit: #{%Inspect.Opts{}.limit}, liveReload: true, maxBatchSize: 8000000, stacktraces: false};"
             )
    end

    test "registers the metadata of the modules it defines", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               ~s/ERTS.registerModuleMetadata({"Access": {app: "elixir"}/
             )
    end

    test "registers the field names of the struct types it defines", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      opts = [erlang_info_plt: erlang_info_plt, js_dir: @js_dir, subsystems: [:data_layer]]
      render = fn mfas -> build_runtime_js(mfas, ir_plt, @mfa_sets, [], opts) end

      fields_with_struct =
        [{Date.Range, :__struct__, 0}]
        |> render.()
        |> registered_struct_fields()

      fields_without_struct =
        [{Date.Range, :__struct__, 1}]
        |> render.()
        |> registered_struct_fields()

      assert fields_with_struct["Date.Range"] == struct_fields(Date.Range)
      refute Map.has_key?(fields_without_struct, "Date.Range")
    end

    test "registers the field names of the struct types the runtime builds itself", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      render = fn subsystems ->
        build_runtime_js([], ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: subsystems
        )
      end

      without_data_layer = registered_struct_fields(render.([]))
      with_data_layer = registered_struct_fields(render.([:data_layer]))

      assert without_data_layer["Range"] == ["first", "last", "step"]
      assert without_data_layer["ArgumentError"] == ["__exception__", "message"]
      assert without_data_layer["Hologram.Component"] == struct_fields(Hologram.Component)
      assert without_data_layer["Hologram.JSError"] == struct_fields(Hologram.JSError)

      data_layer_types =
        optional_runtime_subsystems()
        |> get_in([:data_layer, :struct_modules])
        |> Map.new(&{Reflection.module_name(&1), struct_fields(&1)})

      assert with_data_layer == Map.merge(without_data_layer, data_layer_types)

      assert without_data_layer
             |> Map.take(Map.keys(data_layer_types))
             |> Enum.empty?()
    end

    test "registers the field names of a struct type it defines and builds itself once", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      js =
        build_runtime_js([{Range, :__struct__, 0}], ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: []
        )

      assert length(String.split(js, ~s/"Range": ["first", "last", "step"]/)) == 2
    end

    # Fails when the JavaScript sources build a struct type that is missing from
    # @runtime_struct_modules or the subsystem's :struct_modules in Hologram.Compiler.
    test "registers the field names of every struct type the JavaScript sources build", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      [always_registered, registered_with_data_layer] =
        for subsystems <- [[], [:data_layer]] do
          []
          |> build_runtime_js(ir_plt, @mfa_sets, [],
            erlang_info_plt: erlang_info_plt,
            js_dir: @js_dir,
            subsystems: subsystems
          )
          |> registered_struct_fields()
        end

      {literal, computed} =
        Enum.split_with(list_built_struct_types(), fn {_file, type} ->
          type =~ ~r/^"[^"]*"$/
        end)

      # So that a scan that finds nothing can't pass.
      assert {"type.mjs", ~s/"Range"/} in literal
      assert {"interpreter.mjs", ~s/"UndefinedFunctionError"/} in literal
      assert {"errors/boxed_error.mjs", ~s/"BadMapError"/} in literal
      assert {"model.mjs", ~s/"Date"/} in literal

      # Elixir 1.20 has no BadStructError.
      missing_in_elixir =
        if Code.ensure_loaded?(BadStructError),
          do: [],
          else: [{"errors/boxed_error.mjs", ~s/"BadStructError"/}]

      missing =
        Enum.reject(literal -- missing_in_elixir, fn {file, type} ->
          registered =
            if file in @data_layer_js_files,
              do: registered_with_data_layer,
              else: always_registered

          Map.has_key?(registered, Jason.decode!(type))
        end)

      assert missing == []

      # The places that take the type from a variable, which the scan can't check. Before adding one
      # here, make sure that every type it can get is registered.
      assert computed == [
               # exception(), for the types the port of ErlangError.normalize/2 builds. The runtime or
               # the error bundle always has their __struct__/0, see @mfas_used_by_error_bundle in
               # Hologram.Compiler.CallGraph.
               {"elixir/erlang_error.mjs", "aliasStr"},
               # The entity type of a gate check, whose field names come from the model.
               {"elixir/hologram/auth.mjs", "entityType"},
               {"elixir/hologram/auth.mjs", "entityType"},
               {"elixir/hologram/auth.mjs", "entityType"},
               # buildStruct(), which builds entities.
               {"elixir/hologram/entity.mjs", "entityType"},
               # #exceptionStruct(), whose calls are scanned.
               {"errors/boxed_error.mjs", "aliasStr"},
               # raiseError(), whose calls are scanned.
               {"interpreter.mjs", "aliasStr"},
               # Model.box(), which builds entities.
               {"model.mjs", "type"},
               # Type.errorStruct(), whose calls are scanned.
               {"type.mjs", "aliasStr"}
             ]
    end

    test "injects the versions of the applications the frames name", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      app_versions = [hologram: "0.1.0", my_app: "9.8.7"]

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          app_versions,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               ~s/ERTS.appVersions = {"hologram": "0.1.0", "my_app": "9.8.7"};/
             )
    end

    test "quotes an application name that isn't a JavaScript identifier", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      app_versions = [{:"my-app", "9.8.7"}]

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          app_versions,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(js, ~s/ERTS.appVersions = {"my-app": "9.8.7"};/)
    end

    test "injects the version of the server's PCRE2" do
      js =
        build_runtime_js([], PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(js, ~s/ERTS.pcre2Version = "#{:re.version()}";/)
    end

    test "injects the server's answers about Unicode characters" do
      js =
        build_runtime_js([], PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(js, "ERTS.unicodeLiterals = #{UnicodeLiterals.js()};")
    end

    # The data model goes into the data model bundle (see build_data_model_js/1), so that a data
    # model edit leaves the runtime bundle as it is.
    test "sets no data layer constants for a build with the data layer" do
      js =
        build_runtime_js([], PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      refute String.contains?(js, "globalThis.Hologram.sync")
    end

    # So the runtime waits for no data model bundle (see PageCode.defineDataModel() in page_code.mjs).
    test "sets the data layer constants to null for a build without the data layer" do
      js =
        build_runtime_js([], PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: []
        )

      assert normalize_newlines(js) =~
               ~r/globalThis\.Hologram\.config = [^\n]*;\n\nglobalThis\.Hologram\.sync = null;\n\nERTS\.appVersions/
    end

    test "injects no application versions when client stacktraces are disabled", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_stacktraces, false)

      app_versions = [hologram: "0.1.0", my_app: "9.8.7"]

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          app_versions,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(js, "ERTS.appVersions = {};")
    end

    test "injects the client config when the error overlay is opted out of", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      Application.put_env(:hologram, :client_error_overlay, false)
      Application.put_env(:hologram, :client_stacktraces, true)

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(
               js,
               "globalThis.Hologram.config = {errorOverlay: false, inspectLimit: #{%Inspect.Opts{}.limit}, liveReload: true, maxBatchSize: 8000000, stacktraces: true};"
             )
    end

    test "turns live reload off in the client config outside the dev and test envs", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      previous_env = System.get_env("HOLOGRAM_ENV")

      on_exit(fn ->
        if previous_env do
          System.put_env("HOLOGRAM_ENV", previous_env)
        else
          System.delete_env("HOLOGRAM_ENV")
        end
      end)

      System.put_env("HOLOGRAM_ENV", "prod")

      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert js =~
               ~r/globalThis\.Hologram\.config = \{errorOverlay: \w+, inspectLimit: \d+, liveReload: false, /
    end

    test "no JS imports", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      mfas = reject_js_import_mfas(runtime_mfas)

      js =
        build_runtime_js(mfas, ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      refute String.contains?(js, "import {")
      refute String.contains?(js, "registerJsBindings")
    end

    test "JS imports of the modules it bundles", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      mfas =
        reject_js_import_mfas(runtime_mfas) ++ [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]

      js =
        build_runtime_js(mfas, ir_plt, @mfa_sets, [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      js_fixture_1_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])
      js_fixture_2_path = Path.join([@fixtures_dir, "compiler", "js_fixture_2.mjs"])

      assert length(Regex.scan(~r/import \{/, js)) == 2
      assert String.contains?(js, ~s'import { export_1a as $1 } from "#{js_fixture_1_path}";')
      assert String.contains?(js, ~s'import { export_2 as $2 } from "#{js_fixture_2_path}";')

      assert length(Regex.scan(~r/registerJsBindings/, js)) == 1

      assert String.contains?(
               js,
               ~s'Interpreter.registerJsBindings({"Hologram.Test.Fixtures.Compiler.Module18": {"alias_1a": $1}, "Hologram.Test.Fixtures.Compiler.Module22": {"alias_2": $2}});'
             )
    end

    test "imports the optional subsystems the build ships and hands each to the runtime" do
      js =
        []
        |> build_runtime_js(PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )
        |> normalize_newlines()

      expected_imports =
        normalize_newlines("""
        "use strict";

        import Bitstring from "#{@js_dir}/bitstring.mjs";
        import DataLayer from "#{@js_dir}/data_layer.mjs";
        import ERTS from "#{@js_dir}/erts.mjs";
        import Hologram from "#{@js_dir}/hologram.mjs";
        import HologramBoxedError from "#{@js_dir}/errors/boxed_error.mjs";
        import HologramInterpreterError from "#{@js_dir}/errors/interpreter_error.mjs";
        import Interpreter from "#{@js_dir}/interpreter.mjs";
        import MemoryStorage from "#{@js_dir}/memory_storage.mjs";
        import PerformanceTimer from "#{@js_dir}/performance_timer.mjs";
        import PortedFunctions from "#{@js_dir}/ported_functions.mjs";
        import Type from "#{@js_dir}/type.mjs";
        import Utils from "#{@js_dir}/utils.mjs";

        import * as PortedElixirCode from "#{@js_dir}/elixir/code.mjs";
        """)

      assert String.starts_with?(js, expected_imports)

      assert String.contains?(
               js,
               "\n\nHologram.dataLayer = DataLayer;\n\nPortedFunctions.digest = "
             )
    end

    test "imports the dev tools and hands them to the runtime when the build ships them" do
      js =
        []
        |> build_runtime_js(PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer, :dev_tools, :scheduler]
        )
        |> normalize_newlines()

      assert String.contains?(js, ~s'\nimport DevTools from "#{@js_dir}/dev_tools.mjs";\n')

      assert String.contains?(
               js,
               "\n\nHologram.dataLayer = DataLayer;\nHologram.devTools = DevTools;\nERTS.scheduler = Scheduler;\n\nPortedFunctions.digest = "
             )
    end

    test "imports the scheduler and hands it to the runtime when the build ships it" do
      js =
        []
        |> build_runtime_js(PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer, :scheduler]
        )
        |> normalize_newlines()

      assert String.contains?(js, ~s'\nimport Scheduler from "#{@js_dir}/erts/scheduler.mjs";\n')

      assert String.contains?(
               js,
               "\n\nHologram.dataLayer = DataLayer;\nERTS.scheduler = Scheduler;\n\nPortedFunctions.digest = "
             )
    end

    test "imports the worker pool, hands it to the runtime and starts the script in a worker too when the build ships it" do
      js =
        []
        |> build_runtime_js(PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:data_layer, :scheduler, :threads, :worker_pool]
        )
        |> normalize_newlines()

      assert String.contains?(js, ~s'\nimport Threads from "#{@js_dir}/erts/threads.mjs";\n')

      assert String.contains?(
               js,
               ~s'\nimport WorkerPool from "#{@js_dir}/erts/worker_pool.mjs";\n'
             )

      assert String.contains?(
               js,
               "\n\nglobalThis.Hologram ??= {};\n\nglobalThis.Hologram.config = "
             )

      assert String.contains?(
               js,
               "\n\nHologram.dataLayer = DataLayer;\nERTS.scheduler = Scheduler;\nERTS.threads = Threads;\nERTS.workerPool = WorkerPool;\n\nPortedFunctions.digest = "
             )

      expected_end =
        normalize_newlines("""

        if (globalThis.document === undefined) {
          WorkerPool.runtime.run(Hologram.dataLayer);
        } else {
          Hologram.run();

          console.debug("Hologram: runtime script executed in", PerformanceTimer.diff(startTime));
        }\
        """)

      assert String.ends_with?(js, expected_end)
    end

    test "imports no optional subsystem the build does not ship" do
      js =
        []
        |> build_runtime_js(PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: []
        )
        |> normalize_newlines()

      expected_imports =
        normalize_newlines("""
        "use strict";

        import Bitstring from "#{@js_dir}/bitstring.mjs";
        import ERTS from "#{@js_dir}/erts.mjs";
        import Hologram from "#{@js_dir}/hologram.mjs";
        import HologramBoxedError from "#{@js_dir}/errors/boxed_error.mjs";
        import HologramInterpreterError from "#{@js_dir}/errors/interpreter_error.mjs";
        import Interpreter from "#{@js_dir}/interpreter.mjs";
        import MemoryStorage from "#{@js_dir}/memory_storage.mjs";
        import PerformanceTimer from "#{@js_dir}/performance_timer.mjs";
        import PortedFunctions from "#{@js_dir}/ported_functions.mjs";
        import Type from "#{@js_dir}/type.mjs";
        import Utils from "#{@js_dir}/utils.mjs";

        import * as PortedElixirCode from "#{@js_dir}/elixir/code.mjs";
        """)

      assert String.starts_with?(js, expected_imports)

      refute String.contains?(js, "Hologram.dataLayer")
      refute String.contains?(js, "Hologram.devTools")
      refute String.contains?(js, "Scheduler")
      refute String.contains?(js, "Threads")
      refute String.contains?(js, "WorkerPool")
      refute String.contains?(js, "globalThis.Hologram ??=")
    end

    test "raises without the Erlang infos", %{ir_plt: ir_plt} do
      assert_raise KeyError, ~r/key :erlang_info_plt not found/, fn ->
        build_runtime_js([], ir_plt, @mfa_sets, [], js_dir: @js_dir, subsystems: [])
      end
    end

    test "raises on an optional subsystem it does not know" do
      assert_error ArgumentError, "unknown optional runtime subsystem: :unknown", fn ->
        build_runtime_js([], PLT.start(), @mfa_sets, [],
          erlang_info_plt: PLT.start(),
          js_dir: @js_dir,
          subsystems: [:unknown]
        )
      end
    end
  end

  describe "bundle/2" do
    test "bundles each entry file" do
      tmp_dir = Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_2"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path_1 = Path.join(tmp_dir, "MyPage.entry.js")
      File.write(entry_file_path_1, "export const myVar = 111;\n")

      entry_file_path_2 = Path.join(tmp_dir, "runtime.entry.js")
      File.write(entry_file_path_2, "export const myVar = 222;\n")

      entry_files_info = [
        {MyPage, entry_file_path_1, "page"},
        {nil, entry_file_path_2, "runtime"}
      ]

      assert [
               %{
                 bundle_name: "page",
                 digest: digest_1,
                 entry_name: MyPage,
                 static_bundle_path: static_bundle_path_1,
                 static_source_map_path: static_source_map_path_1
               },
               %{
                 bundle_name: "runtime",
                 digest: digest_2,
                 entry_name: nil,
                 static_bundle_path: static_bundle_path_2,
                 static_source_map_path: static_source_map_path_2
               }
             ] = bundle(entry_files_info, opts)

      assert digest_1 =~ ~r/^[A-Z2-7]{8}$/
      assert digest_2 =~ ~r/^[A-Z2-7]{8}$/

      assert static_bundle_path_1 == Path.join(opts[:static_dir], "page-MyPage-#{digest_1}.js")
      assert static_source_map_path_1 == "#{static_bundle_path_1}.map"
      assert static_bundle_path_2 == Path.join(opts[:static_dir], "runtime-#{digest_2}.js")
      assert static_source_map_path_2 == "#{static_bundle_path_2}.map"

      expected_bundle_js_1 =
        normalize_newlines("""
        (()=>{var o=111;})();
        //# sourceMappingURL=page-MyPage-#{digest_1}.js.map
        """)

      assert File.read!(static_bundle_path_1) == expected_bundle_js_1

      expected_bundle_js_2 =
        normalize_newlines("""
        (()=>{var o=222;})();
        //# sourceMappingURL=runtime-#{digest_2}.js.map
        """)

      assert File.read!(static_bundle_path_2) == expected_bundle_js_2

      expected_source_map_js_1 =
        normalize_newlines("""
        {
          "version": 3,
          "sources": ["../MyPage.entry.js"],
          "sourcesContent": ["export const myVar = 111;\\n"],
          "mappings": "MAAO,IAAMA,EAAQ",
          "names": ["myVar"]
        }
        """)

      assert File.read!(static_source_map_path_1) == expected_source_map_js_1

      expected_source_map_js_2 =
        normalize_newlines("""
        {
          "version": 3,
          "sources": ["../runtime.entry.js"],
          "sourcesContent": ["export const myVar = 222;\\n"],
          "mappings": "MAAO,IAAMA,EAAQ",
          "names": ["myVar"]
        }
        """)

      assert File.read!(static_source_map_path_2) == expected_source_map_js_2
    end

    # The bundler follows imports, so a runtime entry that imports no data layer leaves every data
    # layer file out, unless a module the entry always imports reaches one. The source map lists
    # every file bundled in.
    test "bundles none of the data layer's files into a runtime entry without it", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      opts = bundling_opts("bundle_2_runtime_without_data_layer")

      entry_file_path =
        create_runtime_entry_file(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [],
          tmp_dir: opts[:tmp_dir]
        )

      assert [%{static_source_map_path: source_map_path}] =
               bundle([{nil, entry_file_path, "runtime"}], opts)

      source_map_dir = Path.dirname(source_map_path)

      js_files =
        source_map_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("sources")
        |> Enum.map(&Path.expand(&1, source_map_dir))
        |> Enum.map(&Path.relative_to(&1, @js_dir))

      # The runtime's own file is there, so neither an empty source map nor paths resolved against
      # the wrong dir can pass.
      assert "hologram.mjs" in js_files

      assert Enum.filter(js_files, &(&1 in @data_layer_js_files)) == []
    end

    # The engine and the compiler are scripts of their own (see build_regex_engine_js/1 and
    # build_regex_compiler_js/1).
    test "bundles none of the regex engine's and the regex compiler's files into a runtime entry",
         %{
           erlang_info_plt: erlang_info_plt,
           ir_plt: ir_plt,
           runtime_mfas: runtime_mfas
         } do
      opts = bundling_opts("bundle_2_runtime_without_regex_engine")

      entry_file_path =
        create_runtime_entry_file(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: Keyword.keys(optional_runtime_subsystems()),
          tmp_dir: opts[:tmp_dir]
        )

      assert [%{static_source_map_path: source_map_path}] =
               bundle([{nil, entry_file_path, "runtime"}], opts)

      sources =
        source_map_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("sources")

      # The runtime's own file is there, so an empty source map can't pass.
      assert Enum.any?(sources, &String.ends_with?(&1, "/assets/js/erts.mjs"))

      assert Enum.filter(sources, &String.contains?(&1, "/erts/regex/")) == []
    end

    test "bundles the chunks among the other entries, and returns the bundles in the given order" do
      opts = bundling_opts("bundle_2_chunks_among_others")
      [{chunk_name_1, chunk_path_1}, {chunk_name_2, chunk_path_2}] = create_chunk_entries(2, opts)

      page_path = Path.join(opts[:tmp_dir], "MyPage.entry.js")
      File.write!(page_path, "export const myVar = 111;\n")

      runtime_path = Path.join(opts[:tmp_dir], "runtime.entry.js")
      File.write!(runtime_path, "export const myVar = 222;\n")

      entry_files_info = [
        {chunk_name_1, chunk_path_1, "chunk"},
        {MyPage, page_path, "page"},
        {chunk_name_2, chunk_path_2, "chunk"},
        {nil, runtime_path, "runtime"}
      ]

      {bundles_info, esbuild_runs} = count_esbuild_runs(fn -> bundle(entry_files_info, opts) end)

      assert Enum.map(bundles_info, &{&1.bundle_name, &1.entry_name}) == [
               {"chunk", "00000001"},
               {"page", MyPage},
               {"chunk", "00000002"},
               {"runtime", nil}
             ]

      # One for the page, one for the runtime and one for both chunks.
      assert esbuild_runs == 3
    end

    # With these paths each entry file takes 76 of the command line's 8191 characters, and what the
    # command line holds besides the entry files 300 and the path esbuild is installed at. So 100
    # entry files fit for a path of up to 291 characters, and 150 never do.
    test "bundles the chunks that fit the bound of the command line in one esbuild process" do
      opts = bundling_opts("bundle_2_one_chunk_group")

      entry_files_info =
        100
        |> create_chunk_entries(opts)
        |> Enum.map(fn {entry_name, entry_file_path} ->
          {entry_name, entry_file_path, "chunk"}
        end)

      {bundles_info, esbuild_runs} = count_esbuild_runs(fn -> bundle(entry_files_info, opts) end)

      assert esbuild_runs == 1
      assert Enum.map(bundles_info, & &1.entry_name) == Enum.map(entry_files_info, &elem(&1, 0))
    end

    test "bundles the chunks over the bound of the command line in another esbuild process" do
      opts = bundling_opts("bundle_2_two_chunk_groups")

      entry_files_info =
        150
        |> create_chunk_entries(opts)
        |> Enum.map(fn {entry_name, entry_file_path} ->
          {entry_name, entry_file_path, "chunk"}
        end)

      {bundles_info, esbuild_runs} = count_esbuild_runs(fn -> bundle(entry_files_info, opts) end)

      assert esbuild_runs == 2
      assert Enum.map(bundles_info, & &1.entry_name) == Enum.map(entry_files_info, &elem(&1, 0))

      assert bundles_info
             |> List.last()
             |> Map.fetch!(:static_bundle_path)
             |> File.read!()
             |> String.contains?("150")
    end
  end

  describe "bundle/4" do
    test "valid entry file" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_valid_entry_file"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "MyPage.entry.js")
      File.write(entry_file_path, "export const myVar = 123;\n")

      assert %{
               bundle_name: "my_bundle_name",
               digest: digest,
               entry_name: MyPage,
               static_bundle_path: static_bundle_path,
               static_source_map_path: static_source_map_path
             } = bundle(MyPage, entry_file_path, "my_bundle_name", opts)

      assert digest =~ ~r/^[A-Z2-7]{8}$/

      assert static_bundle_path ==
               Path.join(opts[:static_dir], "my_bundle_name-MyPage-#{digest}.js")

      assert static_source_map_path == "#{static_bundle_path}.map"

      expected_bundle_js =
        normalize_newlines("""
        (()=>{var o=123;})();
        //# sourceMappingURL=my_bundle_name-MyPage-#{digest}.js.map
        """)

      assert File.read!(static_bundle_path) == expected_bundle_js

      assert static_bundle_path
             |> gzip_path()
             |> File.read!()
             |> :zlib.gunzip() == expected_bundle_js

      expected_source_map_js =
        normalize_newlines("""
        {
          "version": 3,
          "sources": ["../MyPage.entry.js"],
          "sourcesContent": ["export const myVar = 123;\\n"],
          "mappings": "MAAO,IAAMA,EAAQ",
          "names": ["myVar"]
        }
        """)

      assert File.read!(static_source_map_path) == expected_source_map_js
    end

    test "no entry name" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_no_entry_name"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "runtime.entry.js")
      File.write(entry_file_path, "export const myVar = 123;\n")

      assert %{digest: digest, entry_name: nil, static_bundle_path: static_bundle_path} =
               bundle(nil, entry_file_path, "my_bundle_name", opts)

      assert digest =~ ~r/^[A-Z2-7]{8}$/
      assert static_bundle_path == Path.join(opts[:static_dir], "my_bundle_name-#{digest}.js")

      assert File.read!(static_bundle_path) =~
               "//# sourceMappingURL=my_bundle_name-#{digest}.js.map"
    end

    test "string entry name" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_string_entry_name"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "chunk-59b80f19.entry.js")
      File.write(entry_file_path, "export const myVar = 123;\n")

      assert %{
               bundle_name: "chunk",
               digest: digest,
               entry_name: "59b80f19",
               static_bundle_path: static_bundle_path
             } = bundle("59b80f19", entry_file_path, "chunk", opts)

      assert digest =~ ~r/^[A-Z2-7]{8}$/
      # The entry name names the build, not the file.
      assert static_bundle_path == Path.join(opts[:static_dir], "chunk-#{digest}.js")
      assert File.read!(static_bundle_path) =~ "//# sourceMappingURL=chunk-#{digest}.js.map"
    end

    test "string entry names keep the bundles of one bundle name apart" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_string_entry_names"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path_1 = Path.join(tmp_dir, "chunk-59b80f19.entry.js")
      File.write(entry_file_path_1, "export const myVar = 123;\n")

      entry_file_path_2 = Path.join(tmp_dir, "chunk-a6274391.entry.js")
      File.write(entry_file_path_2, "export const myVar = 456;\n")

      assert [
               %{digest: digest_1, entry_name: "59b80f19", static_bundle_path: path_1},
               %{digest: digest_2, entry_name: "a6274391", static_bundle_path: path_2}
             ] =
               bundle(
                 [
                   {"59b80f19", entry_file_path_1, "chunk"},
                   {"a6274391", entry_file_path_2, "chunk"}
                 ],
                 opts
               )

      assert digest_1 != digest_2
      assert path_1 == Path.join(opts[:static_dir], "chunk-#{digest_1}.js")
      assert path_2 == Path.join(opts[:static_dir], "chunk-#{digest_2}.js")
      assert File.read!(path_1) =~ "123"
      assert File.read!(path_2) =~ "456"
    end

    test "the same entry file bundles to the same digest" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_same_digest"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "MyPage.entry.js")
      File.write(entry_file_path, "export const myVar = 123;\n")

      assert %{digest: digest} = bundle(MyPage, entry_file_path, "my_bundle_name", opts)
      assert %{digest: ^digest} = bundle(MyPage, entry_file_path, "my_bundle_name", opts)
    end

    test "a bundle left in the output dir by an earlier run is not picked up" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_stale_output"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "MyPage.entry.js")
      File.write(entry_file_path, "export const myVar = 123;\n")

      output_dir = Path.join(tmp_dir, "my_bundle_name-MyPage.output")
      File.mkdir_p!(output_dir)
      stale_bundle_path = Path.join(output_dir, "my_bundle_name-MyPage-STALE222.js")
      File.write!(stale_bundle_path, "stale")

      assert %{digest: digest} = bundle(MyPage, entry_file_path, "my_bundle_name", opts)

      assert digest != "STALE222"
      assert File.ls!(output_dir) == []
    end

    # Rewritten for browsers without them, private members are bigger and several times slower.
    test "keeps private class members and static blocks" do
      opts = bundling_opts("bundle_4_private_members")

      entry_file_path = Path.join(opts[:tmp_dir], "runtime.entry.js")

      File.write!(entry_file_path, """
      class MyClass {
        static #myField = 1;

        static {
          globalThis.myVar = MyClass.#myMethod();
        }

        static #myMethod() {
          return MyClass.#myField++;
        }
      }
      """)

      assert %{static_bundle_path: static_bundle_path} =
               bundle(nil, entry_file_path, "runtime", opts)

      js = File.read!(static_bundle_path)

      assert js =~ ~r/static#\w+=1;/
      assert js =~ "static{globalThis.myVar="
      assert js =~ ~r/static#\w+\(\)\{return/
      refute js =~ "WeakMap"
    end

    # V8 compiles a parenthesized function while it loads the script, instead of going through its
    # code twice, so an esbuild version that drops the parentheses must not go unnoticed.
    test "keeps the parentheses around the define function of a page script", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt
    } do
      opts = bundling_opts("bundle_4_define_parentheses")

      page_js =
        build_page_js([{Module22, :my_fun, 0}], ir_plt, @mfa_sets,
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir
        )

      entry_file_path = Path.join(opts[:tmp_dir], "MyPage.entry.js")
      File.write!(entry_file_path, page_js)

      assert %{static_bundle_path: static_bundle_path} =
               bundle(MyPage, entry_file_path, "page", opts)

      assert File.read!(static_bundle_path) =~ ~r/define:\(\w+=>\{/
    end

    test "invalid entry file" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_invalid_entry_file"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "MyPage.entry.js")
      File.write(entry_file_path, "export const myVar 123;\n")

      assert_raise RuntimeError,
                   "esbuild bundler failed for entry file: #{entry_file_path} (probably there were JavaScript syntax errors)",
                   fn ->
                     bundle(MyPage, entry_file_path, "my_bundle_name", opts)
                   end

      assert File.ls!(opts[:static_dir]) == []
    end

    test "raises when the generated bundle exceeds the specified :max_bundle_size (and does not copy the bundle to the static dir in such case) " do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_exceeds_max_size"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "MyPage.entry.js")
      File.write!(entry_file_path, "export const myVar = 123;\n")

      Application.put_env(:hologram, :max_bundle_size, 10)

      on_exit(fn ->
        Application.delete_env(:hologram, :max_bundle_size)
      end)

      exception =
        assert_raise RuntimeError, fn ->
          bundle(MyPage, entry_file_path, "my_bundle_name", opts)
        end

      assert exception.message =~ "early warning system"
      assert File.ls!(opts[:static_dir]) == []
    end

    test "does not apply :max_bundle_size to a chunk" do
      tmp_dir =
        Path.join([Reflection.tmp_dir(), "tests", "compiler", "bundle_4_chunk_max_size"])

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        static_dir: Path.join(tmp_dir, "static"),
        tmp_dir: tmp_dir
      ]

      clean_dir(tmp_dir)
      File.mkdir!(opts[:static_dir])

      entry_file_path = Path.join(tmp_dir, "chunk-59b80f19.entry.js")
      File.write!(entry_file_path, "export const myVar = 123;\n")

      Application.put_env(:hologram, :max_bundle_size, 10)

      on_exit(fn ->
        Application.delete_env(:hologram, :max_bundle_size)
      end)

      assert %{static_bundle_path: static_bundle_path} =
               bundle("59b80f19", entry_file_path, "chunk", opts)

      assert File.exists?(static_bundle_path)
    end

    test "records no input for an entry file that imports nothing" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_no_inputs"])
      clean_dir(test_tmp_dir)

      assert bundle_js_inputs("bundle_4_no_inputs", "console.log(1);\n") == %{}
    end

    test "records the file the entry file imports, with a digest of its content" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_direct_input"])
      clean_dir(test_tmp_dir)

      path = write_js_input(test_tmp_dir, "app/helpers.mjs", "export const a = 1;\n")

      js_inputs =
        bundle_js_inputs(
          "bundle_4_direct_input",
          ~s'import { a } from "#{path}";\nconsole.log(a);\n'
        )

      assert js_inputs == %{path => {:digest, :erlang.phash2("export const a = 1;\n")}}
    end

    test "records a file an imported file imports in turn" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_transitive_input"])
      clean_dir(test_tmp_dir)

      helper_path = write_js_input(test_tmp_dir, "app/helpers.mjs", "export const a = 1;\n")

      wrapper_path =
        write_js_input(
          test_tmp_dir,
          "app/wrapper.mjs",
          ~s'import { a } from "./helpers.mjs";\nexport const b = a + 1;\n'
        )

      js_inputs =
        bundle_js_inputs(
          "bundle_4_transitive_input",
          ~s'import { b } from "#{wrapper_path}";\nconsole.log(b);\n'
        )

      recorded_paths =
        js_inputs
        |> Map.keys()
        |> Enum.sort()

      assert recorded_paths == Enum.sort([helper_path, wrapper_path])
      assert {:digest, _digest} = js_inputs[helper_path]
    end

    test "records a package file with its mtime and size" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_package_input"])
      clean_dir(test_tmp_dir)

      path =
        write_js_input(
          test_tmp_dir,
          "app/node_modules/my_package/index.js",
          "export const a = 1;\n"
        )

      %File.Stat{mtime: mtime, size: size} = File.stat!(path, time: :posix)

      js_inputs =
        bundle_js_inputs(
          "bundle_4_package_input",
          ~s'import { a } from "#{path}";\nconsole.log(a);\n'
        )

      assert js_inputs == %{path => {:stat, mtime, size}}
    end

    test "leaves out the files under the js dir" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_js_dir_input"])
      clean_dir(test_tmp_dir)

      path = write_js_input(test_tmp_dir, "hologram_js/hologram.mjs", "export const a = 1;\n")

      js_inputs =
        bundle_js_inputs(
          "bundle_4_js_dir_input",
          ~s'import { a } from "#{path}";\nconsole.log(a);\n'
        )

      assert js_inputs == %{}
    end

    test "records a file written after esbuild started as fresh" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_4_fresh_input"])
      clean_dir(test_tmp_dir)

      path = write_js_input(test_tmp_dir, "app/helpers.mjs", "export const a = 1;\n")
      File.touch!(path, System.os_time(:second) + 10)

      js_inputs =
        bundle_js_inputs(
          "bundle_4_fresh_input",
          ~s'import { a } from "#{path}";\nconsole.log(a);\n'
        )

      assert js_inputs == %{path => :fresh}
    end
  end

  describe "bundle_chunks/2" do
    test "bundles each entry file into a bundle of its own" do
      opts = bundling_opts("bundle_chunks_2_own_bundles")
      entries = create_chunk_entries(2, opts)

      assert [
               %{
                 bundle_name: "chunk",
                 digest: digest_1,
                 entry_name: "00000001",
                 js_inputs: %{},
                 static_bundle_path: static_bundle_path_1,
                 static_source_map_path: static_source_map_path_1
               },
               %{
                 bundle_name: "chunk",
                 digest: digest_2,
                 entry_name: "00000002",
                 js_inputs: %{},
                 static_bundle_path: static_bundle_path_2,
                 static_source_map_path: static_source_map_path_2
               }
             ] = bundle_chunks(entries, opts)

      assert digest_1 =~ ~r/^[A-Z2-7]{8}$/
      assert digest_2 =~ ~r/^[A-Z2-7]{8}$/
      assert digest_1 != digest_2

      assert static_bundle_path_1 == Path.join(opts[:static_dir], "chunk-#{digest_1}.js")
      assert static_source_map_path_1 == "#{static_bundle_path_1}.map"

      assert static_bundle_path_2 == Path.join(opts[:static_dir], "chunk-#{digest_2}.js")
      assert static_source_map_path_2 == "#{static_bundle_path_2}.map"

      expected_bundle_js_1 =
        normalize_newlines("""
        (()=>{var o=1;})();
        //# sourceMappingURL=chunk-#{digest_1}.js.map
        """)

      assert File.read!(static_bundle_path_1) == expected_bundle_js_1

      assert static_bundle_path_1
             |> gzip_path()
             |> File.read!()
             |> :zlib.gunzip() == expected_bundle_js_1

      expected_bundle_js_2 =
        normalize_newlines("""
        (()=>{var o=2;})();
        //# sourceMappingURL=chunk-#{digest_2}.js.map
        """)

      assert File.read!(static_bundle_path_2) == expected_bundle_js_2

      assert static_bundle_path_2
             |> gzip_path()
             |> File.read!()
             |> :zlib.gunzip() == expected_bundle_js_2

      expected_source_map_js_2 =
        normalize_newlines("""
        {
          "version": 3,
          "sources": ["../chunk-00000002.entry.js"],
          "sourcesContent": ["export const myVar = 2;\\n"],
          "mappings": "MAAO,IAAMA,EAAQ",
          "names": ["myVar"]
        }
        """)

      assert File.read!(static_source_map_path_2) == expected_source_map_js_2
    end

    test "gives an entry file the digest it gets when bundled alone" do
      opts = bundling_opts("bundle_chunks_2_same_digest")
      [{entry_name, entry_file_path} | _rest] = entries = create_chunk_entries(3, opts)

      [%{digest: digest} | _bundles_info] = bundle_chunks(entries, opts)

      assert %{digest: ^digest} = bundle(entry_name, entry_file_path, "chunk", opts)
    end

    test "leaves the output dir empty" do
      opts = bundling_opts("bundle_chunks_2_output_dir")
      entries = create_chunk_entries(2, opts)

      bundle_chunks(entries, opts)

      # Named by the first entry.
      assert opts[:tmp_dir]
             |> Path.join("chunk-00000001.output")
             |> File.ls!() == []
    end

    test "no entry files" do
      opts = bundling_opts("bundle_chunks_2_no_entries")

      {bundles_info, esbuild_runs} = count_esbuild_runs(fn -> bundle_chunks([], opts) end)

      assert bundles_info == []
      assert esbuild_runs == 0
    end

    test "records for each bundle the files its own entry file imports" do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "bundle_chunks_2_inputs"])
      clean_dir(test_tmp_dir)

      opts = [
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        js_dir: Path.join(test_tmp_dir, "hologram_js"),
        static_dir: Path.join(test_tmp_dir, "static"),
        tmp_dir: Path.join(test_tmp_dir, "tmp")
      ]

      File.mkdir_p!(opts[:static_dir])
      File.mkdir_p!(opts[:tmp_dir])

      path_1 = write_js_input(test_tmp_dir, "app/helpers_1.mjs", "export const a = 1;\n")
      path_2 = write_js_input(test_tmp_dir, "app/helpers_2.mjs", "export const b = 2;\n")

      entry_file_path_1 = Path.join(opts[:tmp_dir], "chunk-00000001.entry.js")
      File.write!(entry_file_path_1, ~s'import { a } from "#{path_1}";\nconsole.log(a);\n')

      entry_file_path_2 = Path.join(opts[:tmp_dir], "chunk-00000002.entry.js")
      File.write!(entry_file_path_2, ~s'import { b } from "#{path_2}";\nconsole.log(b);\n')

      entry_file_path_3 = Path.join(opts[:tmp_dir], "chunk-00000003.entry.js")
      File.write!(entry_file_path_3, "console.log(3);\n")

      entries = [
        {"00000001", entry_file_path_1},
        {"00000002", entry_file_path_2},
        {"00000003", entry_file_path_3}
      ]

      assert [%{js_inputs: js_inputs_1}, %{js_inputs: js_inputs_2}, %{js_inputs: js_inputs_3}] =
               bundle_chunks(entries, opts)

      assert js_inputs_1 == %{path_1 => {:digest, :erlang.phash2("export const a = 1;\n")}}
      assert js_inputs_2 == %{path_2 => {:digest, :erlang.phash2("export const b = 2;\n")}}
      assert js_inputs_3 == %{}
    end

    test "runs esbuild once" do
      opts = bundling_opts("bundle_chunks_2_one_run")
      entries = create_chunk_entries(3, opts)

      {_bundles_info, esbuild_runs} = count_esbuild_runs(fn -> bundle_chunks(entries, opts) end)

      assert esbuild_runs == 1
    end

    # esbuild names an entry file by its real path, which is not the path it was given.
    @tag :skip_on_windows
    test "tells apart the entry files of a tmp dir reached through a symbolic link" do
      opts = bundling_opts("bundle_chunks_2_symlink")

      real_tmp_dir = Path.join(opts[:tmp_dir], "real")
      linked_tmp_dir = Path.join(opts[:tmp_dir], "linked")
      File.mkdir!(real_tmp_dir)

      real_tmp_dir
      |> Path.expand()
      |> File.ln_s!(linked_tmp_dir)

      linked_opts = Keyword.put(opts, :tmp_dir, linked_tmp_dir)
      entries = create_chunk_entries(2, linked_opts)

      assert [%{static_bundle_path: path_1}, %{static_bundle_path: path_2}] =
               bundle_chunks(entries, linked_opts)

      assert File.read!(path_1) =~ "var o=1;"
      assert File.read!(path_2) =~ "var o=2;"
    end

    test "invalid entry file" do
      opts = bundling_opts("bundle_chunks_2_invalid_entry_file")
      [{_entry_name, entry_file_path} | _rest] = entries = create_chunk_entries(2, opts)
      File.write!(entry_file_path, "export const myVar 123;\n")

      assert_error RuntimeError,
                   "esbuild bundler failed for the chunk entry files (probably there were JavaScript syntax errors)",
                   fn ->
                     bundle_chunks(entries, opts)
                   end

      assert File.ls!(opts[:static_dir]) == []
    end
  end

  describe "check_erlang_modules/1" do
    test "lists the edited, the removed and the returned modules, sorted" do
      erlang_info_plt = PLT.start()

      call_graph =
        CallGraph.start(erlang_info_plt: erlang_info_plt, erlang_js_dir: @erlang_js_dir)

      missing_module = :compiler_test_nonexistent_1
      removed_module = :compiler_test_nonexistent_2

      for {module, digest} <- [
            {:lists, "edited"},
            {:maps, CompiledErlang.digest(:maps, [], @erlang_js_dir)},
            {:sets, {:missing, []}},
            {missing_module, {:missing, []}},
            {removed_module, "my_digest"}
          ] do
        info = CompiledErlang.info(module, @erlang_js_dir)
        PLT.put(erlang_info_plt, module, %{info | digest: digest})
      end

      assert check_erlang_modules(call_graph) == [removed_module, :lists, :sets]
    end

    @tag :skip_on_windows
    test "puts the new stamps of the unchanged modules into their infos" do
      erlang_info_plt = PLT.start()

      call_graph =
        CallGraph.start(erlang_info_plt: erlang_info_plt, erlang_js_dir: @erlang_js_dir)

      [lists_info, maps_info] =
        for module <- [:lists, :maps], do: CompiledErlang.info(module, @erlang_js_dir)

      edited_info = %{maps_info | beam_stamp: nil, digest: "edited"}

      PLT.put(erlang_info_plt, :lists, %{lists_info | beam_stamp: nil})
      PLT.put(erlang_info_plt, :maps, edited_info)

      assert check_erlang_modules(call_graph) == [:maps]

      assert lists_info.beam_stamp != nil
      assert PLT.get_all(erlang_info_plt) == %{lists: lists_info, maps: edited_info}
    end

    # The BEAM file of URI is as old as the Elixir installation, so its stamp can be kept.
    test "lists an unchanged module that isn't in the module info PLT in no compile" do
      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: PLT.start()
        )

      patch_erlang_modules!(call_graph, PLT.start(), [URI])

      info = PLT.get!(call_graph.erlang_info_plt, URI)
      assert CompiledErlang.unlisted?(info)

      # As from a file that was too new for its stamp to be kept when the info was made.
      PLT.put(call_graph.erlang_info_plt, URI, %{info | beam_stamp: nil})

      assert check_erlang_modules(call_graph) == []
      assert check_erlang_modules(call_graph) == []
      assert check_erlang_modules(call_graph) == []

      assert PLT.get!(call_graph.erlang_info_plt, URI) == info
    end

    test "no Erlang modules" do
      call_graph = CallGraph.start(erlang_info_plt: PLT.start(), erlang_js_dir: @erlang_js_dir)

      assert check_erlang_modules(call_graph) == []
    end
  end

  describe "check_template_refs/2" do
    test "returns each page's refs with its layout's, by name and number of parts, sorted" do
      summaries = %{
        MyApp.Card => {:ref, :card, 0},
        MyApp.Layout => {:seq, [{:ref, :menu, 0}, {:ref, :item, 1}]},
        MyApp.Page => {:seq, [{:component, MyApp.Card}, {:loop, {:ref, :item, 1}}]}
      }

      assert check_template_refs(summaries, %{MyApp.Page => MyApp.Layout}) == %{
               MyApp.Page => [{:card, 0}, {:item, 1}, {:menu, 0}]
             }
    end

    test "a page without refs" do
      summaries = %{MyApp.Layout => {:seq, []}, MyApp.Page => {:seq, []}}

      assert check_template_refs(summaries, %{MyApp.Page => MyApp.Layout}) == %{MyApp.Page => []}
    end

    test "raises for an atom ref twice in one template" do
      summaries = %{MyApp.Card => {:seq, [{:ref, :title, 0}, {:ref, :title, 0}]}}

      assert_error Hologram.CompileError,
                   "the ref :title would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for a component with an atom ref rendered twice" do
      summaries = %{
        MyApp.Card => {:ref, :title, 0},
        MyApp.Feed => {:seq, [{:component, MyApp.Card}, {:component, MyApp.Card}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :title would name two elements in a render of MyApp.Feed, " <>
                     "both in the template of MyApp.Card (rendered from MyApp.Feed) - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "names every template a ref is rendered through" do
      summaries = %{
        MyApp.Card => {:ref, :title, 0},
        MyApp.Feed => {:seq, [{:component, MyApp.List}, {:ref, :title, 0}]},
        MyApp.List => {:component, MyApp.Card}
      }

      assert_error Hologram.CompileError,
                   "the ref :title would name two elements in a render of MyApp.Feed, " <>
                     "one in the template of MyApp.Card (rendered from MyApp.Feed > MyApp.List) " <>
                     "and one in the template of MyApp.Feed - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref inside a for block" do
      summaries = %{MyApp.Feed => {:loop, {:ref, :post, 0}}}

      assert_error Hologram.CompileError,
                   "the ref :post, in the template of MyApp.Feed, would name an element " <>
                     "for each item of a {%for} in the template of MyApp.Feed - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:post, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for a component with an atom ref rendered inside a for block" do
      summaries = %{
        MyApp.Card => {:ref, :title, 0},
        MyApp.Feed => {:loop, {:component, MyApp.Card}}
      }

      assert_error Hologram.CompileError,
                   "the ref :title, in the template of MyApp.Card (rendered from MyApp.Feed), " <>
                     "would name an element for each item of a {%for} in the template of MyApp.Feed - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref of a component that renders itself" do
      summaries = %{
        MyApp.Tree => {:seq, [{:ref, :toggle, 0}, {:alt, [{:component, MyApp.Tree}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :toggle, in the template of MyApp.Tree, would name an element " <>
                     "for each level of MyApp.Tree, which renders itself - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:toggle, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref of components that render each other, naming the one that declares it" do
      for {renderer, declarer, expected_place} <- [
            {MyApp.Branch, MyApp.Leaf,
             "in the template of MyApp.Leaf (rendered from MyApp.Branch), would name an element " <>
               "for each level of MyApp.Leaf, which renders itself through MyApp.Branch"},
            {MyApp.Leaf, MyApp.Branch,
             "in the template of MyApp.Branch, would name an element " <>
               "for each level of MyApp.Branch, which renders itself through MyApp.Leaf"}
          ] do
        summaries = %{
          renderer => {:alt, [{:component, declarer}]},
          declarer => {:seq, [{:ref, :node, 0}, {:alt, [{:component, renderer}]}]}
        }

        assert_error Hologram.CompileError,
                     "the ref :node, #{expected_place} - " <>
                       "an atom ref names one element, so give each element a ref of its own, like {:node, item.id} for the items of a loop",
                     fn -> check_template_refs(summaries, %{}) end
      end
    end

    test "names every template of a cycle a ref is rendered through" do
      summaries = %{
        MyApp.A => {:alt, [{:component, MyApp.B}]},
        MyApp.B => {:alt, [{:component, MyApp.C}]},
        MyApp.C => {:seq, [{:ref, :x, 0}, {:alt, [{:component, MyApp.A}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :x, in the template of MyApp.C (rendered from MyApp.A > MyApp.B), " <>
                     "would name an element for each level of MyApp.C, which renders itself through MyApp.A > MyApp.B - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:x, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    # A list's end marker renders only where the list stops, never next to the usage that recurses.
    test "an atom ref in a branch the recursive usage isn't in passes" do
      summaries = %{MyApp.Node => {:alt, [{:ref, :last, 0}, {:component, MyApp.Node}]}}

      assert check_template_refs(summaries, %{}) == %{}
    end

    # Each template of a cycle is evaluated once, so a cycle where every template renders every
    # other one takes one pass rather than one per path through it.
    test "templates that all render one another" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      modules = for index <- 1..30, do: :"Elixir.MyApp.Node#{index}"

      summaries =
        Map.new(modules, fn module ->
          usages = for other <- modules, other != module, do: {:alt, [{:component, other}]}
          {module, {:seq, [{:ref, :node, 1} | usages]}}
        end)

      assert check_template_refs(summaries, %{}) == %{}
    end

    test "tuple refs inside a for block and a recursion pass" do
      summaries = %{
        MyApp.Feed => {:loop, {:ref, :post, 1}},
        MyApp.Tree => {:seq, [{:ref, :node, 1}, {:alt, [{:component, MyApp.Tree}]}]}
      }

      assert check_template_refs(summaries, %{}) == %{}
    end

    test "raises for an atom ref in a page and in its layout" do
      summaries = %{MyApp.Layout => {:ref, :search, 0}, MyApp.Page => {:ref, :search, 0}}

      assert_error Hologram.CompileError,
                   "the ref :search would name two elements in the page MyApp.Page with its layout MyApp.Layout, " <>
                     "one in the template of MyApp.Layout and one in the template of MyApp.Page - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:search, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{MyApp.Page => MyApp.Layout}) end
    end

    test "raises for an atom ref inside a for block in a branch that doesn't count" do
      summaries = %{
        MyApp.Card => {:alt, [{:loop, {:component, MyApp.Zeta}}, {:ref, :title, 0}]},
        MyApp.Zeta => {:ref, :title, 0}
      }

      assert_error Hologram.CompileError,
                   "the ref :title, in the template of MyApp.Zeta (rendered from MyApp.Card), " <>
                     "would name an element for each item of a {%for} in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "the same atom ref in the branches of an if block passes" do
      summaries = %{MyApp.Card => {:alt, [{:ref, :toggle, 0}, {:ref, :toggle, 0}]}}

      assert check_template_refs(summaries, %{}) == %{}
    end

    test "raises for an atom ref in one branch of an if block and next to it" do
      summaries = %{
        MyApp.Card => {:seq, [{:alt, [{:ref, :toggle, 0}, {:seq, []}]}, {:ref, :toggle, 0}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :toggle would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:toggle, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref twice in one branch of an if block, with no hint" do
      summaries = %{
        MyApp.Card => {:alt, [{:seq, [{:ref, :toggle, 0}, {:ref, :toggle, 0}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :toggle would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:toggle, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref in two separate if blocks, with a hint" do
      summaries = %{
        MyApp.Card => {:seq, [{:alt, [{:ref, :toggle, 0}]}, {:alt, [{:ref, :toggle, 0}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :toggle would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:toggle, item.id} for the items of a loop" <>
                     " - two {%if} blocks can both render, so elements that take turns go in the branches of one {%if} and {%else}",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for an atom ref in two separate if blocks inside an if block, with a hint" do
      summaries = %{
        MyApp.Card =>
          {:alt, [{:seq, [{:alt, [{:ref, :toggle, 0}]}, {:alt, [{:ref, :toggle, 0}]}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :toggle would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Card - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:toggle, item.id} for the items of a loop" <>
                     " - two {%if} blocks can both render, so elements that take turns go in the branches of one {%if} and {%else}",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for a component with an atom ref in its own if block, rendered in two separate if blocks, with a hint" do
      summaries = %{
        MyApp.Alpha => {:alt, [{:ref, :title, 0}]},
        MyApp.Card =>
          {:seq, [{:alt, [{:component, MyApp.Alpha}]}, {:alt, [{:component, MyApp.Alpha}]}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :title would name two elements in a render of MyApp.Card, " <>
                     "both in the template of MyApp.Alpha (rendered from MyApp.Card) - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop" <>
                     " - two {%if} blocks can both render, so elements that take turns go in the branches of one {%if} and {%else}",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "a tie between branches names the same templates whichever branch comes first" do
      for branches <- [
            [{:component, MyApp.Alpha}, {:component, MyApp.Beta}],
            [{:component, MyApp.Beta}, {:component, MyApp.Alpha}]
          ] do
        summaries = %{
          MyApp.Alpha => {:ref, :title, 0},
          MyApp.Beta => {:ref, :title, 0},
          MyApp.Card => {:seq, [{:alt, branches}, {:ref, :title, 0}]}
        }

        assert_error Hologram.CompileError,
                     "the ref :title would name two elements in a render of MyApp.Card, " <>
                       "one in the template of MyApp.Alpha (rendered from MyApp.Card) " <>
                       "and one in the template of MyApp.Card - " <>
                       "an atom ref names one element, so give each element a ref of its own, like {:title, item.id} for the items of a loop",
                     fn -> check_template_refs(summaries, %{}) end
      end
    end

    test "raises for a ref name with different numbers of parts" do
      summaries = %{
        MyApp.Card => {:ref, :item, 2},
        MyApp.Feed => {:seq, [{:ref, :item, 1}, {:component, MyApp.Card}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :item takes 1 part after its name in the template of MyApp.Feed, " <>
                     "and 2 parts in the template of MyApp.Card (rendered from MyApp.Feed), " <>
                     "both in a render of MyApp.Feed - " <>
                     "a ref name takes the same number of parts everywhere it can render",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for a ref name with and without parts in the branches of an if block" do
      summaries = %{MyApp.Card => {:alt, [{:ref, :item, 0}, {:ref, :item, 1}]}}

      assert_error Hologram.CompileError,
                   "the ref :item takes no parts after its name in the template of MyApp.Card, " <>
                     "and 1 part in the template of MyApp.Card, " <>
                     "both in a render of MyApp.Card - " <>
                     "a ref name takes the same number of parts everywhere it can render",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "a ref name with different numbers of parts on two pages passes" do
      summaries = %{
        MyApp.Layout => {:seq, []},
        MyApp.PageA => {:ref, :item, 1},
        MyApp.PageB => {:ref, :item, 2}
      }

      layouts = %{MyApp.PageA => MyApp.Layout, MyApp.PageB => MyApp.Layout}

      assert check_template_refs(summaries, layouts) == %{
               MyApp.PageA => [{:item, 1}],
               MyApp.PageB => [{:item, 2}]
             }
    end

    test "raises for the mistake of the first template in module order" do
      summaries = %{
        MyApp.Alpha => {:loop, {:ref, :post, 0}},
        MyApp.Beta => {:seq, [{:ref, :title, 0}, {:ref, :title, 0}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :post, in the template of MyApp.Alpha, would name an element " <>
                     "for each item of a {%for} in the template of MyApp.Alpha - " <>
                     "an atom ref names one element, so give each element a ref of its own, like {:post, item.id} for the items of a loop",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "raises for different numbers of parts before an atom ref rendered twice" do
      summaries = %{
        MyApp.Card => {:seq, [{:ref, :item, 0}, {:ref, :item, 0}, {:ref, :item, 1}]}
      }

      assert_error Hologram.CompileError,
                   "the ref :item takes no parts after its name in the template of MyApp.Card, " <>
                     "and 1 part in the template of MyApp.Card, both in a render of MyApp.Card - " <>
                     "a ref name takes the same number of parts everywhere it can render",
                   fn -> check_template_refs(summaries, %{}) end
    end

    test "a component the summaries don't hold adds nothing" do
      summaries = %{MyApp.Feed => {:seq, [{:component, MyApp.Unknown}, {:ref, :post, 0}]}}

      assert check_template_refs(summaries, %{}) == %{}
    end
  end

  describe "chunk_signature_digest/1" do
    test "is the first 8 hex digits of the MD5 of the sorted type names" do
      assert chunk_signature_digest(MapSet.new([Date])) == "59b80f19"
      assert chunk_signature_digest(MapSet.new([Date, Time])) == "59fbfa6b"
    end

    test "is the same whatever order the types were put in" do
      assert chunk_signature_digest(MapSet.new([Time, Date])) ==
               chunk_signature_digest(MapSet.new([Date, Time]))
    end

    test "tells the callbacks of an exception from each other and from its type" do
      digests =
        for key <- [KeyError, {:blame, KeyError}, {:exception, KeyError}],
            do: chunk_signature_digest(MapSet.new([key]))

      assert digests == ["ff571cfc", "bd9e1f68", "a012a69c"]
    end
  end

  describe "client_config/0" do
    setup do
      hologram_env = System.get_env("HOLOGRAM_ENV")

      on_exit(fn ->
        Application.delete_env(:hologram, :client_error_overlay)
        Application.delete_env(:hologram, :client_stacktraces)

        if hologram_env,
          do: System.put_env("HOLOGRAM_ENV", hologram_env),
          else: System.delete_env("HOLOGRAM_ENV")
      end)
    end

    test "names the error overlay, inspect limit, live reload, write batch limit and client stack traces settings" do
      Application.put_env(:hologram, :client_error_overlay, true)
      Application.put_env(:hologram, :client_stacktraces, false)
      System.put_env("HOLOGRAM_ENV", "test")

      assert client_config() ==
               "{errorOverlay: true, inspectLimit: #{%Inspect.Opts{}.limit}, liveReload: true, maxBatchSize: 8000000, stacktraces: false}"
    end

    test "moves with the error overlay setting" do
      Application.put_env(:hologram, :client_error_overlay, true)
      overlay_on = client_config()

      Application.put_env(:hologram, :client_error_overlay, false)

      assert client_config() != overlay_on
      assert client_config() =~ "errorOverlay: false"
    end

    test "carries the write batch limit the app set" do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert client_config() =~ "maxBatchSize: 1000000"
    end

    test "turns live reload off outside dev and test" do
      System.put_env("HOLOGRAM_ENV", "prod")

      assert client_config() =~ "liveReload: false"
    end

    test "is what the runtime bundle sets as the client config", %{
      erlang_info_plt: erlang_info_plt,
      ir_plt: ir_plt,
      runtime_mfas: runtime_mfas
    } do
      js =
        build_runtime_js(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          subsystems: [:data_layer]
        )

      assert String.contains?(js, "globalThis.Hologram.config = #{client_config()};")
    end
  end

  describe "create_chunk_entry_files/4" do
    setup %{erlang_info_plt: erlang_info_plt, module_info_plt: module_info_plt} do
      # Neither signature holds the other, so neither chunk is folded.
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Time]) => [{Module22, :my_fun, 0}]
      }

      [
        mfas_by_signature: mfas_by_signature,
        opts: [
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]
      ]
    end

    @tag :tmp_dir
    test "gives the runtime, a page and a chunk a copy of a local function they share", %{
      ir_plt: ir_plt,
      tmp_dir: tmp_dir
    } do
      module = :compiler_test_erlang_render_copies

      write_erlang_module(
        """
        -module(compiler_test_erlang_render_copies).
        -export([run/1, other/1]).
        run(X) -> {helper(X), 1}.
        other(X) -> {helper(X), 2}.
        helper(X) -> [X].
        """,
        module,
        tmp_dir
      )

      # Each script gets a PLT of its own for the compiled code, to see that it's used.
      [runtime_plt, page_plt, chunk_plt] = for _script <- 1..3, do: PLT.start()

      build_opts = fn compiled_erlang_plt ->
        [
          compiled_erlang_plt: compiled_erlang_plt,
          erlang_info_plt: erlang_info_plt([module]),
          js_dir: @js_dir,
          subsystems: [],
          tmp_dir: tmp_dir
        ]
      end

      runtime_mfas = [{module, :run, 1}, {module, :helper, 1}]
      other_mfas = [{module, :other, 1}]

      runtime_path =
        create_runtime_entry_file(
          runtime_mfas,
          ir_plt,
          @mfa_sets,
          [],
          build_opts.(runtime_plt)
        )

      [{Module24, page_path}] =
        create_page_entry_files(
          [{Module24, other_mfas}],
          ir_plt,
          @mfa_sets,
          MapSet.new(),
          build_opts.(page_plt)
        )

      [{_signature, _digest, chunk_path}] =
        create_chunk_entry_files(
          %{MapSet.new([Module24]) => other_mfas},
          ir_plt,
          @mfa_sets,
          build_opts.(chunk_plt)
        )

      for {path, plt, functions, defined_functions} <- [
            {runtime_path, runtime_plt, [helper: 1, run: 1], ["helper/1", "run/1"]},
            {page_path, page_plt, [other: 1], ["helper/1", "other/1"]},
            {chunk_path, chunk_plt, [other: 1], ["helper/1", "other/1"]}
          ] do
        js = File.read!(path)

        assert [module_js] = erlang_iifes(js)
        assert defined_erlang_functions(module_js, module) == defined_functions
        assert {^module_js, _names} = PLT.get!(plt, {:js, module, functions, [], []})
      end
    end

    test "creates an entry file for each signature, named by its digest", %{
      ir_plt: ir_plt,
      mfas_by_signature: mfas_by_signature,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4"])
      clean_dir(tmp_dir)

      result =
        create_chunk_entry_files(
          mfas_by_signature,
          ir_plt,
          @mfa_sets,
          Keyword.put(opts, :tmp_dir, tmp_dir)
        )

      entry_file_path_1 = Path.join(tmp_dir, "chunk-59b80f19.entry.js")
      entry_file_path_2 = Path.join(tmp_dir, "chunk-a6274391.entry.js")

      assert result == [
               {MapSet.new([Date]), "59b80f19", entry_file_path_1},
               {MapSet.new([Time]), "a6274391", entry_file_path_2}
             ]

      entry_file_1 = File.read!(entry_file_path_1)
      entry_file_2 = File.read!(entry_file_path_2)

      assert defined_erlang_functions(entry_file_1, Module18) == ["my_fun/0"]
      refute entry_file_1 =~ inspect(Module22)

      assert defined_erlang_functions(entry_file_2, Module22) == ["my_fun/0"]
      refute entry_file_2 =~ inspect(Module18)
    end

    test "renders a chunk from the compiled code the folding kept", %{
      ir_plt: ir_plt,
      mfas_by_signature: mfas_by_signature,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_compiled"])
      clean_dir(tmp_dir)

      compiled_erlang_plt = PLT.start()
      erlang_info_plt = erlang_info_plt([Module18, Module22])

      chunk_opts =
        Keyword.merge(opts,
          compiled_erlang_plt: compiled_erlang_plt,
          erlang_info_plt: erlang_info_plt,
          tmp_dir: tmp_dir
        )

      %{chunks: chunks} = fold_chunks(mfas_by_signature, ir_plt, @mfa_sets, chunk_opts)

      # With no BEAM to read any more, from the disk or the PLT, the compiled code can only come from
      # the PLT.
      for module <- [Module18, Module22] do
        PLT.delete(compiled_erlang_plt, {:beam_file, module, []})
        info = PLT.get!(erlang_info_plt, module)
        PLT.put(erlang_info_plt, module, %{info | beam_path: ~c"/nonexistent.beam"})
      end

      [{_signature, _signature_digest, entry_file_path} | _rest] =
        create_chunk_entry_files(chunks, ir_plt, @mfa_sets, chunk_opts)

      js = File.read!(entry_file_path)
      assert defined_erlang_functions(js, Module18) == ["my_fun/0"]
    end

    test "renders the file system's chunk", %{ir_plt: ir_plt, opts: opts} do
      tmp_dir =
        Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_file_system"])

      clean_dir(tmp_dir)

      signature = MapSet.new([:file_system])
      chunk_opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      assert [{^signature, _signature_digest, entry_file_path}] =
               create_chunk_entry_files(%{signature => []}, ir_plt, @mfa_sets, chunk_opts)

      assert File.read!(entry_file_path) == build_file_system_js(@js_dir)
    end

    test "renders the regex chunks", %{ir_plt: ir_plt, opts: opts} do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_regex"])
      clean_dir(tmp_dir)

      compiler_signature = MapSet.new([:regex_compiler])
      engine_signature = MapSet.new([:regex_engine])
      unicode_signature = MapSet.new([:regex_unicode])
      used_unicode_signature = MapSet.new([:regex_used_unicode])

      chunk_opts = Keyword.merge(opts, tmp_dir: tmp_dir, used_regex_properties: ["Lu"])

      js_by_signature =
        %{
          compiler_signature => [],
          engine_signature => [],
          unicode_signature => [],
          used_unicode_signature => []
        }
        |> create_chunk_entry_files(ir_plt, @mfa_sets, chunk_opts)
        |> Map.new(fn {signature, _signature_digest, entry_file_path} ->
          {signature, File.read!(entry_file_path)}
        end)

      assert js_by_signature == %{
               compiler_signature => build_regex_compiler_js(@js_dir),
               engine_signature => build_regex_engine_js(@js_dir),
               unicode_signature => build_regex_unicode_js(@js_dir),
               used_unicode_signature => build_regex_used_unicode_js(["Lu"], @js_dir)
             }
    end

    test "renders the code loader's chunk", %{ir_plt: ir_plt, opts: opts} do
      tmp_dir =
        Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_code_loader"])

      clean_dir(tmp_dir)

      signature = MapSet.new([:code_loader])
      chunk_opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      assert [{^signature, _signature_digest, entry_file_path}] =
               create_chunk_entry_files(%{signature => []}, ir_plt, @mfa_sets, chunk_opts)

      assert File.read!(entry_file_path) == build_code_loader_js(@js_dir)
    end

    test "renders the code table's chunk", %{ir_plt: ir_plt, opts: opts} do
      tmp_dir =
        Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_code_table"])

      clean_dir(tmp_dir)

      signature = MapSet.new([:code_table])
      chunk_opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      assert [{^signature, _signature_digest, entry_file_path}] =
               create_chunk_entry_files(%{signature => []}, ir_plt, @mfa_sets, chunk_opts)

      assert File.read!(entry_file_path) == build_code_table_js(@js_dir)
    end

    test "renders the chunk with the runtime's atoms", %{ir_plt: ir_plt, opts: opts} do
      tmp_dir =
        Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_runtime_atoms"])

      clean_dir(tmp_dir)

      signature = MapSet.new([:runtime_atoms])
      names = ["put_state", "zzz"]
      chunk_opts = Keyword.merge(opts, runtime_body_atoms: names, tmp_dir: tmp_dir)

      assert [{^signature, _signature_digest, entry_file_path}] =
               create_chunk_entry_files(%{signature => []}, ir_plt, @mfa_sets, chunk_opts)

      assert File.read!(entry_file_path) == build_runtime_atoms_js(names)
    end

    test "skips the JS imports of the modules the runtime script registers", %{
      ir_plt: ir_plt,
      mfas_by_signature: mfas_by_signature,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_chunk_entry_files_4_imports"])
      clean_dir(tmp_dir)

      chunk_opts =
        opts
        |> Keyword.put(:runtime_js_binding_modules, MapSet.new([Module18]))
        |> Keyword.put(:tmp_dir, tmp_dir)

      [{_signature, _signature_digest, entry_file_path} | _rest] =
        create_chunk_entry_files(mfas_by_signature, ir_plt, @mfa_sets, chunk_opts)

      js_fixture_1_path = Path.join([@fixtures_dir, "compiler", "js_fixture_1.mjs"])

      refute entry_file_path
             |> File.read!()
             |> String.contains?(js_fixture_1_path)
    end
  end

  describe "create_page_entry_files/5" do
    setup %{
      erlang_info_plt: erlang_info_plt,
      mfas_by_page_without_ported: mfas_by_page,
      module_info_plt: module_info_plt
    } do
      [
        mfas_by_page: mfas_by_page,
        opts: [
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]
      ]
    end

    test "creates an entry file for each page", %{
      ir_plt: ir_plt,
      mfas_by_page: mfas_by_page,
      opts: opts,
      page_modules: page_modules
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_page_entry_files_5"])
      clean_dir(tmp_dir)

      result =
        create_page_entry_files(
          mfas_by_page,
          ir_plt,
          @mfa_sets,
          MapSet.new(),
          Keyword.put(opts, :tmp_dir, tmp_dir)
        )

      assert Enum.count(result) == Enum.count(page_modules)

      Enum.each(result, fn {page_module, entry_file_path} ->
        assert page_module in page_modules

        module_name = Reflection.module_name(page_module)
        assert entry_file_path == Path.join(tmp_dir, "#{module_name}.entry.js")

        js = File.read!(entry_file_path)
        assert "template/0" in defined_erlang_functions(js, page_module)
      end)
    end

    test "renders each page by its own whole reach", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_page_entry_files_5_reach"])
      clean_dir(tmp_dir)

      mfas_by_page = [{Module24, [{Module24, :action, 3}]}, {Module25, [{Module24, :action, 3}]}]

      opts =
        Keyword.merge(opts,
          reach_mfas_by_page: %{
            Module24 => [{:erlang, :_existing_atom, 1}, {Module24, :action, 3}]
          },
          tmp_dir: tmp_dir
        )

      js_by_page =
        mfas_by_page
        |> create_page_entry_files(ir_plt, @mfa_sets, MapSet.new(), opts)
        |> Map.new(fn {page_module, entry_file_path} ->
          {page_module, File.read!(entry_file_path)}
        end)

      assert "put_state" in registered_atoms(js_by_page[Module24])
      refute js_by_page[Module25] =~ "registerAtoms"
    end

    test "gives each page the waiting copies its own waiting code reaches", %{
      ir_plt: ir_plt,
      mfas_by_page: mfas_by_page,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_page_entry_files_5_copies"])
      clean_dir(tmp_dir)

      page_mfas =
        Enum.filter(mfas_by_page, fn {page_module, _mfas} -> page_module == Module24 end)

      action = {Module24, :action, 3}
      template = {Module24, :template, 0}
      opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      # One PLT for the compiled code of all three, so what it keeps serves both kinds of page.
      compiled_erlang_plt = PLT.start()

      page_js = fn mfa_sets, page_opts ->
        [{Module24, entry_file_path}] =
          create_page_entry_files(
            page_mfas,
            ir_plt,
            mfa_sets,
            MapSet.new(),
            opts
            |> Keyword.put(:compiled_erlang_plt, compiled_erlang_plt)
            |> Keyword.merge(page_opts)
          )

        File.read!(entry_file_path)
      end

      copy_js = ~s/$Interpreter_defineErlangFunctionCopy(m, "template", 0/

      waiting_sets = %{
        @mfa_sets
        | async_mfas: MapSet.new([action]),
          copy_mfas: MapSet.new([template])
      }

      waiting_graph = Digraph.add_edge(Digraph.new(), action, template)

      waiting_js = page_js.(waiting_sets, waiting_graph: waiting_graph)
      assert compiled_module_js(waiting_js, Module24) =~ copy_js

      not_waiting_sets = %{waiting_sets | async_mfas: MapSet.new()}
      not_waiting_js = page_js.(not_waiting_sets, waiting_graph: Digraph.new())

      refute not_waiting_js =~ "defineErlangFunctionCopy"
      assert "template/0" in defined_erlang_functions(not_waiting_js, Module24)

      # Without a waiting graph a page holds every copy of its functions.
      every_copy_js = page_js.(not_waiting_sets, [])
      assert compiled_module_js(every_copy_js, Module24) =~ copy_js
    end

    test "renders the module metadata from the given map", %{
      ir_plt: ir_plt,
      mfas_by_page: mfas_by_page,
      module_info_plt: module_info_plt,
      opts: opts
    } do
      tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "create_page_entry_files_5_metadata"])
      clean_dir(tmp_dir)

      opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      build = fn opts ->
        mfas_by_page
        |> create_page_entry_files(
          ir_plt,
          @mfa_sets,
          MapSet.new(),
          opts
        )
        |> Enum.map(fn {page_module, entry_file_path} ->
          {page_module, File.read!(entry_file_path)}
        end)
      end

      module_metadata = build_module_metadata(module_info_plt)

      without_map = build.(opts)

      # Call counts are kept per function for every process, so the page tasks are counted too.
      # The baseline is a build that renders no metadata at all: whatever else in the phase loads a
      # module is counted there too, and the map must add nothing to it.
      count_module_loads = fn build_fun ->
        :erlang.trace_pattern({Code, :ensure_loaded?, 1}, true, [:call_count])

        try do
          result = build_fun.()
          {:call_count, count} = :erlang.trace_info({Code, :ensure_loaded?, 1}, :call_count)
          {result, count}
        after
          :erlang.trace_pattern({Code, :ensure_loaded?, 1}, false, [:call_count])
        end
      end

      Application.put_env(:hologram, :client_stacktraces, false)

      {_without_metadata, baseline_loads} =
        try do
          count_module_loads.(fn -> build.(opts) end)
        after
          Application.delete_env(:hologram, :client_stacktraces)
        end

      {with_map, loads} =
        count_module_loads.(fn ->
          build.(Keyword.put(opts, :module_metadata, module_metadata))
        end)

      assert with_map == without_map
      {_page_module, first_page_js} = hd(with_map)
      assert String.contains?(first_page_js, "ERTS.registerModuleMetadata(")
      assert loads == baseline_loads
    end
  end

  test "create_error_bundle_entry_file/4", %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
    mfas = [{ArithmeticError, :message, 1}]

    opts = [
      erlang_info_plt: erlang_info_plt([ArithmeticError]),
      js_dir: @js_dir,
      module_info_plt: module_info_plt,
      tmp_dir: Path.join([@tmp_dir, "tests", "compiler", "create_error_bundle_entry_file_4"])
    ]

    clean_dir(opts[:tmp_dir])

    entry_file_path = create_error_bundle_entry_file(mfas, ir_plt, @mfa_sets, opts)

    assert entry_file_path == Path.join(opts[:tmp_dir], "runtime-errors.entry.js")
    assert File.read!(entry_file_path) == build_error_bundle_js(mfas, ir_plt, @mfa_sets, opts)
  end

  test "create_runtime_entry_file/5", %{
    erlang_info_plt: erlang_info_plt,
    ir_plt: ir_plt,
    runtime_mfas: runtime_mfas
  } do
    error_mfas = [{ArithmeticError, :message, 1}]

    opts = [
      erlang_info_plt: erlang_info_plt,
      error_bundle: %{js: "", mfas: error_mfas},
      js_dir: @js_dir,
      subsystems: [:data_layer],
      tmp_dir: Path.join([@tmp_dir, "tests", "compiler", "create_runtime_entry_file_5"])
    ]

    clean_dir(opts[:tmp_dir])

    entry_file_path =
      create_runtime_entry_file(
        runtime_mfas -- error_mfas,
        ir_plt,
        @mfa_sets,
        [],
        opts
      )

    assert entry_file_path == Path.join(opts[:tmp_dir], "runtime.entry.js")

    js = File.read!(entry_file_path)
    assert "to_list/1" in defined_erlang_functions(js, Enum)

    assert rendered_error_stubs(js) ==
             error_mfas
             |> list_error_stubs(@mfa_sets, opts)
             |> Map.new()
  end

  describe "create_shared_page_entry_files/4" do
    setup %{erlang_info_plt: erlang_info_plt, module_info_plt: module_info_plt} do
      [
        opts: [
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]
      ]
    end

    @tag :tmp_dir
    test "creates an entry file for each shared file, named by its key and flagged as shared", %{
      ir_plt: ir_plt,
      opts: opts,
      tmp_dir: tmp_dir
    } do
      shared_files_by_key = %{
        "key_2" => %{list_atoms?: true, mfas: [{Module22, :my_fun, 0}]},
        "key_1" => %{list_atoms?: true, mfas: [{Module24, :action, 3}]}
      }

      opts = Keyword.put(opts, :tmp_dir, tmp_dir)
      script_opts = [{:shared_page_code?, true} | opts]

      entry_file_path_1 = Path.join(tmp_dir, "shared-key_1.entry.js")
      entry_file_path_2 = Path.join(tmp_dir, "shared-key_2.entry.js")

      assert create_shared_page_entry_files(shared_files_by_key, ir_plt, @mfa_sets, opts) == [
               {"key_1", entry_file_path_1},
               {"key_2", entry_file_path_2}
             ]

      assert File.read!(entry_file_path_1) ==
               build_chunk_js([{Module24, :action, 3}], ir_plt, @mfa_sets, script_opts)

      assert File.read!(entry_file_path_2) ==
               build_chunk_js([{Module22, :my_fun, 0}], ir_plt, @mfa_sets, script_opts)
    end

    @tag :tmp_dir
    test "registers atoms only in the files that ask for it", %{
      ir_plt: ir_plt,
      opts: opts,
      tmp_dir: tmp_dir
    } do
      mfas = [{Module24, :action, 3}]

      shared_files_by_key = %{
        "key_1" => %{list_atoms?: true, mfas: mfas},
        "key_2" => %{list_atoms?: false, mfas: mfas}
      }

      opts = Keyword.put(opts, :tmp_dir, tmp_dir)

      [{"key_1", entry_file_path_1}, {"key_2", entry_file_path_2}] =
        create_shared_page_entry_files(shared_files_by_key, ir_plt, @mfa_sets, opts)

      js_1 = File.read!(entry_file_path_1)
      js_2 = File.read!(entry_file_path_2)

      assert "put_state" in registered_atoms(js_1)
      refute js_2 =~ "registerAtoms"
    end
  end

  describe "data_model_bundle/3" do
    @static_dir "/my_static_dir"
    @statement "globalThis.Hologram.sync = {model: {}};"

    test "none for a build without the data layer" do
      assert data_model_bundle(@statement, [], @static_dir) == nil
    end

    test "the bundle built from the statement, at a path in the static dir named by its hash" do
      assert %{js: js, static_bundle_path: bundle_path} =
               data_model_bundle(@statement, [:data_layer], @static_dir)

      assert js == build_data_model_js(@statement)
      assert bundle_path =~ ~r"^/my_static_dir/data-model-[A-Z2-7]{8}\.js$"
    end

    test "the same path for the same statement, and another one for another statement" do
      bundle = data_model_bundle(@statement, [:data_layer], @static_dir)

      other_bundle =
        data_model_bundle("globalThis.Hologram.sync = {};", [:data_layer], @static_dir)

      assert data_model_bundle(@statement, [:data_layer], @static_dir) == bundle
      assert other_bundle.static_bundle_path != bundle.static_bundle_path
    end

    test "raises when the bundle exceeds the specified :max_bundle_size" do
      Application.put_env(:hologram, :max_bundle_size, 10)
      on_exit(fn -> Application.delete_env(:hologram, :max_bundle_size) end)

      exception =
        assert_raise RuntimeError, fn ->
          data_model_bundle(@statement, [:data_layer], @static_dir)
        end

      assert exception.message =~ "Generated JavaScript bundle 'data-model'"
    end

    test "does not raise for a bundle within the specified :max_bundle_size" do
      Application.put_env(:hologram, :max_bundle_size, 1_000_000)
      on_exit(fn -> Application.delete_env(:hologram, :max_bundle_size) end)

      assert %{} = data_model_bundle(@statement, [:data_layer], @static_dir)
    end
  end

  describe "delete_module_ir/2" do
    setup do
      ir_plt =
        PLT.start()
        |> PLT.put(Module1, :ir_1)
        |> PLT.put(Module2, :ir_2)
        |> PLT.put(Module3, :ir_3)

      [ir_plt: ir_plt]
    end

    test "deletes the IR of the given modules and keeps the rest", %{ir_plt: ir_plt} do
      delete_module_ir(ir_plt, [Module1, Module3])

      assert PLT.get(ir_plt, Module1) == :error
      assert PLT.get(ir_plt, Module2) == {:ok, :ir_2}
      assert PLT.get(ir_plt, Module3) == :error
    end

    test "deletes the library IR of the given modules and keeps the rest", %{ir_plt: ir_plt} do
      ir_plt
      |> PLT.put({:library_ir, Module1}, {true, :library_ir_1})
      |> PLT.put({:library_ir, Module2}, {true, :library_ir_2})
      |> PLT.put({:library_ir, Module4}, {false, :library_ir_4})

      delete_module_ir(ir_plt, [Module1, Module4])

      assert PLT.get_all(ir_plt) == %{
               Module2 => :ir_2,
               Module3 => :ir_3,
               {:library_ir, Module2} => {true, :library_ir_2}
             }
    end

    test "a module with no entry is fine", %{ir_plt: ir_plt} do
      delete_module_ir(ir_plt, [Module4])

      kept_modules =
        ir_plt
        |> PLT.keys()
        |> Enum.sort()

      assert kept_modules == Enum.sort([Module1, Module2, Module3])
    end

    test "returns the PLT", %{ir_plt: ir_plt} do
      assert delete_module_ir(ir_plt, [Module1]) == ir_plt
    end
  end

  test "diff_module_info_plts/2" do
    info = fn digest, mtime ->
      %{digest: digest, mtime: mtime, size: 1, page?: false, component?: false}
    end

    old_plt =
      PLT.start()
      |> PLT.put(:module_1, info.(1, 100))
      |> PLT.put(:module_3, info.(3, 100))
      |> PLT.put(:module_5, info.(5, 100))
      |> PLT.put(:module_6, info.(6, 100))
      |> PLT.put(:module_7, info.(7, 100))
      |> PLT.put(:module_8, info.(8, 100))

    new_plt =
      PLT.start()
      |> PLT.put(:module_1, info.(1, 100))
      |> PLT.put(:module_2, info.(2, 100))
      |> PLT.put(:module_3, info.(33, 100))
      |> PLT.put(:module_4, info.(4, 100))
      |> PLT.put(:module_6, info.(66, 100))
      |> PLT.put(:module_8, info.(8, 200))

    result = diff_module_info_plts(old_plt, new_plt)

    keys =
      result
      |> Map.keys()
      |> Enum.sort()

    assert keys == [:added_modules, :edited_modules, :removed_modules]
    assert Enum.sort(result.added_modules) == [:module_2, :module_4]
    assert Enum.sort(result.removed_modules) == [:module_5, :module_7]
    assert Enum.sort(result.edited_modules) == [:module_3, :module_6]
  end

  describe "dropped_protocol_impls/3" do
    test "gives the implementations for built-in types that aren't reachable", %{
      module_info_plt: module_info_plt
    } do
      expected =
        CallGraph.built_in_protocol_types()
        |> List.delete(Atom)
        |> MapSet.new(&"Elixir.String.Chars.#{Reflection.module_name(&1)}")

      result =
        dropped_protocol_impls(String.Chars, [String.Chars, String.Chars.Atom], module_info_plt)

      assert result == expected
      assert "Elixir.String.Chars.Integer" in result
    end

    test "leaves out a reachable implementation for Any", %{module_info_plt: module_info_plt} do
      without_any =
        dropped_protocol_impls(FallbackProtocol, [FallbackProtocol], module_info_plt)

      with_any =
        dropped_protocol_impls(
          FallbackProtocol,
          [FallbackProtocol, FallbackProtocol.Any],
          module_info_plt
        )

      assert MapSet.difference(without_any, with_any) == MapSet.new(["#{FallbackProtocol}.Any"])
    end

    test "ignores a reachable implementation of another protocol", %{
      module_info_plt: module_info_plt
    } do
      expected =
        MapSet.new(
          CallGraph.built_in_protocol_types(),
          &"Elixir.String.Chars.#{Reflection.module_name(&1)}"
        )

      assert dropped_protocol_impls(String.Chars, [Inspect.Atom], module_info_plt) == expected
    end

    test "makes the compiler keep the reachable implementations and the ones for struct types", %{
      module_info_plt: module_info_plt
    } do
      reachable_modules = MapSet.new([String.Chars, String.Chars.Atom])
      dropped = dropped_protocol_impls(String.Chars, reachable_modules, module_info_plt)

      bytecode_pruned =
        String.Chars
        |> :code.which()
        |> File.read!()
        |> CompiledErlang.beam_file(dropped)

      dispatchers = [impl_for: 1, struct_impl_for: 1]
      functions = Enum.filter(bytecode_pruned.functions, &({&1.name, &1.arity} in dispatchers))

      impls = impl_atoms(functions, String.Chars)

      assert String.Chars.Atom in impls
      assert String.Chars.URI in impls
      refute String.Chars.Integer in impls
      refute String.Chars.List in impls
    end

    test "keeps the implementations a page reaches only without their ported functions", %{
      module_info_plt: module_info_plt
    } do
      page = Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1

      call_graph =
        page
        |> grow_page_graph({Inspect, :inspect, 2}, module_info_plt)
        |> CallGraph.remove_manually_ported_mfas()

      page_mfas =
        call_graph
        |> CallGraph.get_graph()
        |> CallGraph.list_page_mfas(page, PLT.start(), CallGraph.module_info_plt(call_graph))

      reachable_modules = MapSet.new(page_mfas, fn {module, _function, _arity} -> module end)
      dropped = dropped_protocol_impls(Inspect, reachable_modules, module_info_plt)

      ported_impls =
        for type <- CallGraph.built_in_protocol_types(), do: Module.safe_concat(Inspect, type)

      for impl <- ported_impls do
        refute {impl, :inspect, 2} in page_mfas
        refute Atom.to_string(impl) in dropped
      end
    end
  end

  describe "dump_module_info_plt/2" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "dump_module_info_plt_2"])
      clean_dir(test_tmp_dir)

      [dump_path: Path.join([test_tmp_dir, "build", Reflection.module_info_plt_dump_file_name()])]
    end

    test "writes the PLT and a token", %{dump_path: dump_path} do
      plt = PLT.put(PLT.start(), :module_1, %{digest: 1})

      assert dump_module_info_plt(plt, dump_path) == :ok

      loaded_plt = PLT.start()
      PLT.maybe_load(loaded_plt, dump_path)

      assert PLT.get_all(loaded_plt) == %{module_1: %{digest: 1}}
      assert {_mtime, token} = module_info_dump_stamp(dump_path)
      assert is_binary(token)
    end

    test "gives a dump written again within the same second another stamp", %{
      dump_path: dump_path
    } do
      plt = PLT.start()
      dump_module_info_plt(plt, dump_path)
      {mtime, _token} = old_stamp = module_info_dump_stamp(dump_path)

      dump_module_info_plt(plt, dump_path)
      File.touch!(dump_path, mtime)

      assert module_info_dump_stamp(dump_path) != old_stamp
    end
  end

  describe "fingerprint_js_inputs/2" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "fingerprint_js_inputs_2"])
      clean_dir(test_tmp_dir)

      app_path = Path.join(test_tmp_dir, "helpers.mjs")
      File.write!(app_path, "export const a = 1;")

      package_path = Path.join([test_tmp_dir, "node_modules", "lodash", "get.js"])

      package_path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(package_path, "module.exports = 2;")

      [app_path: app_path, package_path: package_path, test_tmp_dir: test_tmp_dir]
    end

    test "digests the content of a file outside node_modules", %{app_path: app_path} do
      assert fingerprint_js_inputs([app_path], nil) == %{
               app_path => {:digest, :erlang.phash2("export const a = 1;")}
             }
    end

    test "the digest moves with the content", %{app_path: app_path} do
      %{^app_path => fingerprint} = fingerprint_js_inputs([app_path], nil)
      File.write!(app_path, "export const a = 2;")

      assert fingerprint_js_inputs([app_path], nil)[app_path] != fingerprint
    end

    test "takes the mtime and size of a file under node_modules", %{package_path: package_path} do
      %File.Stat{mtime: mtime, size: size} = File.stat!(package_path, time: :posix)

      assert fingerprint_js_inputs([package_path], nil) == %{package_path => {:stat, mtime, size}}
    end

    test "a file written since the given time is fresh", %{
      app_path: app_path,
      package_path: package_path
    } do
      %File.Stat{mtime: mtime} = File.stat!(app_path, time: :posix)

      assert fingerprint_js_inputs([app_path, package_path], mtime) == %{
               app_path => :fresh,
               package_path => :fresh
             }
    end

    test "a file written before the given time is not fresh", %{app_path: app_path} do
      %File.Stat{mtime: mtime} = File.stat!(app_path, time: :posix)

      assert %{^app_path => {:digest, _digest}} = fingerprint_js_inputs([app_path], mtime + 1)
    end

    test "a file that is not there is missing", %{test_tmp_dir: test_tmp_dir} do
      path = Path.join(test_tmp_dir, "gone.mjs")

      assert fingerprint_js_inputs([path], nil) == %{path => :missing}
    end

    test "a file that cannot be read is missing", %{test_tmp_dir: test_tmp_dir} do
      path = Path.join(test_tmp_dir, "dir.mjs")
      File.mkdir_p!(path)

      assert fingerprint_js_inputs([path], nil) == %{path => :missing}
    end

    test "no paths", _context do
      assert fingerprint_js_inputs([], nil) == %{}
    end
  end

  describe "fold_chunks/4" do
    setup %{erlang_info_plt: erlang_info_plt, module_info_plt: module_info_plt} do
      [
        opts: [
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]
      ]
    end

    test "keeps the chunks' compiled functions in the PLT given for them", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Time]) => [{Module22, :my_fun, 0}]
      }

      compiled_erlang_plt = PLT.start()
      opts = Keyword.put(opts, :compiled_erlang_plt, compiled_erlang_plt)

      fold_chunks(mfas_by_signature, ir_plt, @mfa_sets, opts)

      assert PLT.member?(compiled_erlang_plt, {:js, Module18, [my_fun: 0], [], []})
      assert PLT.member?(compiled_erlang_plt, {:js, Module22, [my_fun: 0], [], []})
    end

    test "folds a chunk under the bound into its superset", %{ir_plt: ir_plt, opts: opts} do
      # Module22.my_fun/0 returns an atom, so the chunk holding it alone is a few hundred bytes of
      # definitions, under what a file of its own costs.
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}]
      }

      result = fold_chunks(mfas_by_signature, ir_plt, @mfa_sets, opts)

      assert result.chunks == %{
               MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]
             }
    end

    test "leaves chunks neither of which holds the other apart", %{ir_plt: ir_plt, opts: opts} do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Time]) => [{Module22, :my_fun, 0}]
      }

      result = fold_chunks(mfas_by_signature, ir_plt, @mfa_sets, opts)

      assert result.chunks == mfas_by_signature
    end

    test "returns the size of each chunk, keyed by its functions", %{ir_plt: ir_plt, opts: opts} do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Time]) => [{Module22, :my_fun, 0}]
      }

      result = fold_chunks(mfas_by_signature, ir_plt, @mfa_sets, opts)

      assert %{[{Module18, :my_fun, 0}] => size_1, [{Module22, :my_fun, 0}] => size_2} =
               result.sizes

      assert map_size(result.sizes) == 2
      assert size_1 > size_2
      assert size_2 > 0
    end

    test "takes a given size for a chunk with the same functions, and renders no such chunk", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      # Sized alone, the chunk holding Module22.my_fun/0 is under the bound and is folded. The given
      # size keeps it apart, and its function is compiled by nothing.
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}]
      }

      sizes = %{[{Module22, :my_fun, 0}] => 10_000}
      compiled_erlang_plt = PLT.start()

      result =
        fold_chunks(
          mfas_by_signature,
          ir_plt,
          @mfa_sets,
          Keyword.merge(opts, compiled_erlang_plt: compiled_erlang_plt, sizes: sizes)
        )

      assert result.chunks == mfas_by_signature
      assert result.sizes[[{Module22, :my_fun, 0}]] == 10_000
      assert PLT.member?(compiled_erlang_plt, {:js, Module18, [my_fun: 0], [], []})
      refute PLT.member?(compiled_erlang_plt, {:js, Module22, [my_fun: 0], [], []})
    end

    test "leaves a chunk with a given pattern maker out of one without", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}]
      }

      result =
        fold_chunks(
          mfas_by_signature,
          ir_plt,
          @mfa_sets,
          Keyword.put(opts, :pattern_makers, %{regex_engine: MapSet.new([{Module22, :my_fun, 0}])})
        )

      assert result.chunks == mfas_by_signature
    end

    test "leaves out a given size of a chunk that is not among the given ones", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}
      sizes = %{[{Module22, :my_fun, 0}] => 10_000}

      result =
        fold_chunks(
          mfas_by_signature,
          ir_plt,
          @mfa_sets,
          Keyword.put(opts, :sizes, sizes)
        )

      assert Map.keys(result.sizes) == [[{Module18, :my_fun, 0}]]
    end
  end

  describe "fold_small_chunks/4" do
    test "folds a chain of small chunks into the first chunk that is not small" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
        MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{
        MapSet.new([Date]) => 100,
        MapSet.new([Date, DateTime]) => 200,
        MapSet.new([Date, DateTime, Time]) => 4_000
      }

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, DateTime, Time]) => [
                 {Calendar.ISO, :date_to_string, 3},
                 {Calendar.ISO, :zero_pad, 2},
                 {String.Chars.Date, :to_string, 1}
               ]
             }
    end

    test "folds a small chunk into its superset, keeping the MFAs sorted" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, DateTime]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, DateTime]) => [
                 {Calendar.ISO, :date_to_string, 3},
                 {String.Chars.Date, :to_string, 1}
               ]
             }
    end

    test "folds a small chunk into the superset with the fewest types" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
        MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{
        MapSet.new([Date]) => 300,
        MapSet.new([Date, DateTime]) => 4_000,
        MapSet.new([Date, DateTime, Time]) => 4_000
      }

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, DateTime]) => [
                 {Calendar.ISO, :date_to_string, 3},
                 {String.Chars.Date, :to_string, 1}
               ],
               MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}]
             }
    end

    test "keeps a chunk that grew to the bound by what was folded into it" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
        MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      # 500 + 500 bytes is over the bound of 850.
      size_by_signature = %{
        MapSet.new([Date]) => 500,
        MapSet.new([Date, DateTime]) => 500,
        MapSet.new([Date, DateTime, Time]) => 4_000
      }

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, DateTime]) => [
                 {Calendar.ISO, :date_to_string, 3},
                 {String.Chars.Date, :to_string, 1}
               ],
               MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}]
             }
    end

    test "keeps a chunk whose size is the bound" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}]
      }

      size_by_signature = %{MapSet.new([Date]) => 850, MapSet.new([Date, DateTime]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "keeps a small chunk no other chunk's signature holds" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Time]) => [{String.Chars.Time, :to_string, 1}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "returns an empty map for no chunks" do
      assert fold_small_chunks(%{}, %{}) == %{}
    end

    test "folds nothing into a chunk holding a held type" do
      mfas_by_signature = %{
        MapSet.new([Time]) => [{String.Chars.Time, :to_string, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{MapSet.new([Time]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature, MapSet.new([Date])) ==
               mfas_by_signature
    end

    test "folds a small chunk into its next superset when the smallest holds a held type" do
      mfas_by_signature = %{
        MapSet.new([Time]) => [{String.Chars.Time, :to_string, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}],
        MapSet.new([DateTime, Time, Version]) => [{Calendar.ISO, :time_to_string, 4}]
      }

      size_by_signature = %{
        MapSet.new([Time]) => 300,
        MapSet.new([Date, Time]) => 4_000,
        MapSet.new([DateTime, Time, Version]) => 4_000
      }

      assert fold_small_chunks(mfas_by_signature, size_by_signature, MapSet.new([Date])) == %{
               MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}],
               MapSet.new([DateTime, Time, Version]) => [
                 {Calendar.ISO, :time_to_string, 4},
                 {String.Chars.Time, :to_string, 1}
               ]
             }
    end

    test "folds no chunk with a pattern maker into one without" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}
      pattern_makers = %{regex_engine: MapSet.new([{Module22, :my_fun, 0}])}

      assert fold_small_chunks(
               mfas_by_signature,
               size_by_signature,
               MapSet.new(),
               pattern_makers
             ) == mfas_by_signature
    end

    test "folds a chunk without a pattern maker into one with" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, Time]) => [{Module22, :my_fun, 0}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}
      pattern_makers = %{regex_engine: MapSet.new([{Module22, :my_fun, 0}])}

      assert fold_small_chunks(
               mfas_by_signature,
               size_by_signature,
               MapSet.new(),
               pattern_makers
             ) == %{
               MapSet.new([Date, Time]) => [
                 {Module22, :my_fun, 0},
                 {String.Chars.Date, :to_string, 1}
               ]
             }
    end

    test "folds a chunk with a pattern maker into its smallest superset with one" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
        MapSet.new([Date, DateTime, Time]) => [{Module18, :my_fun, 0}]
      }

      size_by_signature = %{
        MapSet.new([Date]) => 300,
        MapSet.new([Date, DateTime]) => 4_000,
        MapSet.new([Date, DateTime, Time]) => 4_000
      }

      pattern_makers = %{
        regex_engine: MapSet.new([{Module18, :my_fun, 0}, {Module22, :my_fun, 0}])
      }

      assert fold_small_chunks(
               mfas_by_signature,
               size_by_signature,
               MapSet.new(),
               pattern_makers
             ) == %{
               MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
               MapSet.new([Date, DateTime, Time]) => [
                 {Module18, :my_fun, 0},
                 {Module22, :my_fun, 0}
               ]
             }
    end

    test "folds no chunk that compiles a string into one that only needs the engine" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module22, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      pattern_makers = %{
        regex_compiler: MapSet.new([{Module22, :my_fun, 0}]),
        regex_engine: MapSet.new([{Module18, :my_fun, 0}, {Module22, :my_fun, 0}])
      }

      assert fold_small_chunks(
               mfas_by_signature,
               size_by_signature,
               MapSet.new(),
               pattern_makers
             ) == mfas_by_signature
    end

    test "folds a chunk that only needs the engine into one that compiles a string" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Date, Time]) => [{Module22, :my_fun, 0}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      pattern_makers = %{
        regex_compiler: MapSet.new([{Module22, :my_fun, 0}]),
        regex_engine: MapSet.new([{Module18, :my_fun, 0}, {Module22, :my_fun, 0}])
      }

      assert fold_small_chunks(
               mfas_by_signature,
               size_by_signature,
               MapSet.new(),
               pattern_makers
             ) == %{
               MapSet.new([Date, Time]) => [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]
             }
    end

    test "folds no chunk that needs the code table into one that does not" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:erlang, :delete_module, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "folds no chunk that needs the code loader into one that needs only the table" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:erlang, :finish_loading, 1}],
        MapSet.new([Date, Time]) => [{:erlang, :delete_module, 1}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "folds a chunk that needs the code table into one that does too" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:erlang, :delete_module, 1}],
        MapSet.new([Date, Time]) => [{:erlang, :loaded, 0}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, Time]) => [{:erlang, :delete_module, 1}, {:erlang, :loaded, 0}]
             }
    end

    test "folds no chunk that looks up atoms into one that does not" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:erlang, :_existing_atom, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "folds no chunk that uses the file system into one that does not" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:file, :read_file, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == mfas_by_signature
    end

    test "folds a chunk that uses the file system into one that does too" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{:file, :read_file, 1}],
        MapSet.new([Date, Time]) => [{:file, :list_dir, 1}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, Time]) => [{:file, :list_dir, 1}, {:file, :read_file, 1}]
             }
    end

    test "folds a chunk that looks up no atoms into one that does" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, Time]) => [{:erlang, :_existing_atom, 1}]
      }

      size_by_signature = %{MapSet.new([Date]) => 300, MapSet.new([Date, Time]) => 4_000}

      assert fold_small_chunks(mfas_by_signature, size_by_signature) == %{
               MapSet.new([Date, Time]) => [
                 {String.Chars.Date, :to_string, 1},
                 {:erlang, :_existing_atom, 1}
               ]
             }
    end
  end

  describe "list_impl_types/1" do
    test "lists a type with an entry other than its own functions" do
      entries_by_type = %{
        Date => [
          {Date, :__struct__, 0},
          {Date, :__struct__, 1},
          {String.Chars.Date, :to_string, 1}
        ]
      }

      assert list_impl_types(entries_by_type) == MapSet.new([Date])
    end

    test "leaves out a type with only its struct functions" do
      entries_by_type = %{Date => [{Date, :__struct__, 0}, {Date, :__struct__, 1}]}

      assert list_impl_types(entries_by_type) == MapSet.new()
    end

    test "leaves out an exception with only its own functions" do
      entries_by_type = %{
        KeyError => [
          {KeyError, :__struct__, 0},
          {KeyError, :__struct__, 1},
          {KeyError, :message, 1}
        ]
      }

      assert list_impl_types(entries_by_type) == MapSet.new()
    end
  end

  describe "list_row_types/1" do
    test "holds the given entity types, their system attributes' struct and what every row holds" do
      assert list_row_types([ImplEntity15]) ==
               MapSet.new([
                 DateTime,
                 Hologram.Entity.Metadata,
                 Hologram.Entity.NotIncluded,
                 Hologram.Entity.ServerOnly,
                 ImplEntity15
               ])
    end

    test "holds the struct of an attribute's type" do
      assert Date in list_row_types([ImplEntity13])
    end

    test "leaves out the struct of a server-only attribute's type" do
      refute Time in list_row_types([ImplEntity13])
    end

    test "holds the struct of a derived field's type" do
      assert Time in list_row_types([ImplEntity14])
    end

    test "holds nothing for no entity types" do
      assert list_row_types([]) == MapSet.new()
    end
  end

  describe "list_types_with_impl/2" do
    setup do
      module_info_plt =
        PLT.start(
          items: [
            {Module1, %{protocol_implementation?: false, implementation_for: nil}},
            {Module2, %{protocol_implementation?: true, implementation_for: Date}},
            {Module3, %{protocol_implementation?: true, implementation_for: nil}},
            {Module4, %{protocol_implementation?: true, implementation_for: Time}}
          ]
        )

      [module_info_plt: module_info_plt]
    end

    test "keeps the given types an implementation is for", %{module_info_plt: module_info_plt} do
      types = MapSet.new([Date, DateTime])

      assert list_types_with_impl(types, module_info_plt) == MapSet.new([Date])
    end

    test "no types", %{module_info_plt: module_info_plt} do
      assert list_types_with_impl(MapSet.new(), module_info_plt) == MapSet.new()
    end
  end

  describe "measure_mfas/4" do
    setup %{erlang_info_plt: erlang_info_plt, module_info_plt: module_info_plt} do
      [
        opts: [
          erlang_info_plt: erlang_info_plt,
          js_dir: @js_dir,
          module_info_plt: module_info_plt
        ]
      ]
    end

    test "returns the size of the definitions of each list, keyed by the list", %{
      ir_plt: ir_plt,
      opts: opts
    } do
      mfas_1 = [{Module24, :action, 3}]
      mfas_2 = [{Module24, :action, 3}, {:lists, :reverse, 2}]

      assert %{^mfas_1 => size_1, ^mfas_2 => size_2} =
               sizes = measure_mfas([mfas_1, mfas_2], ir_plt, @mfa_sets, opts)

      assert map_size(sizes) == 2

      # What a script holds besides the definitions is the same in every one without JS imports.
      script_size = fn mfas ->
        mfas
        |> build_chunk_js(ir_plt, @mfa_sets, [{:list_atoms?, false} | opts])
        |> byte_size()
      end

      wrapper_size = script_size.([])

      assert size_1 == script_size.(mfas_1) - wrapper_size
      assert size_2 == script_size.(mfas_2) - wrapper_size
    end

    test "returns an empty map for no lists", %{ir_plt: ir_plt, opts: opts} do
      assert measure_mfas([], ir_plt, @mfa_sets, opts) == %{}
    end
  end

  describe "merge_held_chunks/2" do
    test "merges every chunk holding a held type, under the union of their signatures" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}],
        MapSet.new([DateTime]) => [{String.Chars.DateTime, :to_string, 1}]
      }

      assert merge_held_chunks(mfas_by_signature, MapSet.new([Date, DateTime])) == %{
               MapSet.new([Date, DateTime, Time]) => [
                 {Calendar.ISO, :zero_pad, 2},
                 {String.Chars.Date, :to_string, 1},
                 {String.Chars.DateTime, :to_string, 1}
               ]
             }
    end

    test "leaves a chunk holding no held type alone" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Version]) => [{Version, :__struct__, 0}]
      }

      assert merge_held_chunks(mfas_by_signature, MapSet.new([Date])) == mfas_by_signature
    end

    test "returns the chunks as they are with no held types" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}]
      }

      assert merge_held_chunks(mfas_by_signature, MapSet.new()) == mfas_by_signature
    end

    test "returns the chunks as they are when none holds a held type" do
      mfas_by_signature = %{MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}]}

      assert merge_held_chunks(mfas_by_signature, MapSet.new([Time])) == mfas_by_signature
    end
  end

  describe "get_async_erlang_function_js/4" do
    test "function with an async version" do
      result =
        get_async_erlang_function_js(:erlang_fixture, :with_async, 1, @fixtures_compiler_dir)

      expected =
        normalize_newlines("""
        async (fun) => {
            return await fun(1);
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test "function without an async version" do
      result =
        get_async_erlang_function_js(:erlang_fixture, :no_comments, 1, @fixtures_compiler_dir)

      assert result == nil
    end

    test "module file doesn't exist" do
      result = get_async_erlang_function_js(:non_existing_module, :some_fun, 1, @erlang_js_dir)
      assert result == nil
    end

    test "every async ported Erlang function has its async version" do
      missing =
        Enum.reject(CallGraph.async_ported_erlang_mfas(), fn {module, function, arity} ->
          get_async_erlang_function_js(module, function, arity, @erlang_js_dir)
        end)

      assert missing == []
    end
  end

  describe "ported Erlang function bodies" do
    # A page bundle gets a ported function's body alone, which sees only the runtime's script deps
    # and the other Erlang modules. A class a port file imports past those is missing there.
    test "every port file imports only what a page bundle defines" do
      script_deps = ~w(
        Bitstring
        ERTS
        ElementRefRegistry
        HologramBoxedError
        HologramInterpreterError
        Interpreter
        MemoryStorage
        Type
        Utils
      )

      undefined =
        @erlang_js_dir
        |> Path.join("*.mjs")
        |> Path.wildcard()
        |> Enum.flat_map(fn path ->
          ~r/^import (\w+) from/m
          |> Regex.scan(File.read!(path), capture: :all_but_first)
          |> List.flatten()
          |> Enum.reject(
            &(&1 in script_deps or &1 == "Erlang" or String.starts_with?(&1, "Erlang_"))
          )
          |> Enum.map(&{Path.basename(path), &1})
        end)

      assert undefined == []
    end
  end

  describe "get_erlang_function_js/4" do
    test ":erlang module function that is implemented" do
      result = get_erlang_function_js(:erlang, :+, 2, @erlang_js_dir)

      expected =
        normalize_newlines("""
        (left, right) => {
            if (Type.isInteger(left) && Type.isInteger(right)) {
              const result = Type.integerAdd(left, right);

              // The result is past the BEAM's integer size limit
              if (result === null) {
                Interpreter.raiseBifError("system_limit", "erlang", "+", [left, right]);
              }

              return result;
            }

            if (!Type.isNumber(left) || !Type.isNumber(right)) {
              Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
            }

            // At least one of the numbers is a float, so the result is a float
            const [, leftValue, rightValue] = Type.maybeNormalizeNumberTerms(
              left,
              right,
            );

            const result =
              Type.floatToNumber(leftValue) + Type.floatToNumber(rightValue);

            // A non-finite operand always gives a non-finite result here.
            if (!Number.isFinite(result)) {
              Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
            }

            return Type.float(result);
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test ":erlang module function that is not implemented" do
      result = Compiler.get_erlang_function_js(:erlang, :not_implemented, 2, @erlang_js_dir)
      assert result == nil
    end

    test "ported functions use no helper declared next to them, which the extracted code would miss" do
      helpers =
        for path <- Path.wildcard("#{@erlang_js_dir}/*.mjs"),
            [_match, name] <-
              Regex.scan(
                ~r/^(?:async )?(?:class|const|function\*?|let|var) (\w+)/m,
                File.read!(path)
              ),
            name != "Erlang" and not String.starts_with?(name, "Erlang_"),
            do: {Path.basename(path), name}

      assert helpers == []
    end

    test ":maps module function that is implemented" do
      result = Compiler.get_erlang_function_js(:maps, :get, 2, @erlang_js_dir)

      expected =
        normalize_newlines("""
        (key, map) => {
            if (!Type.isMap(map)) {
              Interpreter.raiseBifError(["badmap", map], "maps", "get", [key, map]);
            }

            const value = Type.mapGet(map, key);

            if (value !== undefined) {
              return value;
            }

            Interpreter.raiseBifError(["badkey", key], "maps", "get", [key, map]);
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test ":maps module function that is not implemented" do
      result = Compiler.get_erlang_function_js(:maps, :not_implemented, 2, @erlang_js_dir)
      assert result == nil
    end

    test "no comment lines between start marker and key" do
      result =
        Compiler.get_erlang_function_js(:erlang_fixture, :no_comments, 1, @fixtures_compiler_dir)

      expected =
        normalize_newlines("""
        (x) => {
            return x;
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test "single comment line between start marker and key" do
      result =
        Compiler.get_erlang_function_js(
          :erlang_fixture,
          :single_comment,
          0,
          @fixtures_compiler_dir
        )

      expected =
        normalize_newlines("""
        () => {
            return 1;
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test "multiple comment lines between start marker and key" do
      result =
        Compiler.get_erlang_function_js(
          :erlang_fixture,
          :multiple_comments,
          2,
          @fixtures_compiler_dir
        )

      expected =
        normalize_newlines("""
        (a, b) => {
            return a + b;
          }\
        """)

      assert normalize_newlines(result) == expected
    end

    test "module file doesn't exist" do
      result = Compiler.get_erlang_function_js(:non_existing_module, :some_fun, 1, @erlang_js_dir)
      assert result == nil
    end
  end

  test "group_mfas_by_module/1" do
    mfas = [
      {:module_1, :fun_a, 1},
      {:module_2, :fun_b, 2},
      {:module_3, :fun_c, 3},
      {:module_1, :fun_d, 3},
      {:module_2, :fun_e, 1},
      {:module_3, :fun_f, 2}
    ]

    assert group_mfas_by_module(mfas) == %{
             module_1: [{:module_1, :fun_a, 1}, {:module_1, :fun_d, 3}],
             module_2: [{:module_2, :fun_b, 2}, {:module_2, :fun_e, 1}],
             module_3: [{:module_3, :fun_c, 3}, {:module_3, :fun_f, 2}]
           }
  end

  describe "group_mfas_by_signature/1" do
    test "gives a single type one group holding its MFAs, sorted" do
      mfas_by_type = %{
        Date => [{String.Chars.Date, :to_string, 1}, {Calendar.ISO, :date_to_string, 3}]
      }

      assert group_mfas_by_signature(mfas_by_type) == %{
               MapSet.new([Date]) => [
                 {Calendar.ISO, :date_to_string, 3},
                 {String.Chars.Date, :to_string, 1}
               ]
             }
    end

    test "puts an MFA several types hold in a group of those types alone" do
      mfas_by_type = %{
        Date => [
          {Calendar.ISO, :date_to_string, 3},
          {Calendar.ISO, :zero_pad, 2},
          {String.Chars.Date, :to_string, 1}
        ],
        DateTime => [
          {Calendar.ISO, :date_to_string, 3},
          {Calendar.ISO, :time_to_string, 4},
          {Calendar.ISO, :zero_pad, 2}
        ],
        Time => [
          {Calendar.ISO, :time_to_string, 4},
          {Calendar.ISO, :zero_pad, 2},
          {String.Chars.Time, :to_string, 1}
        ]
      }

      assert group_mfas_by_signature(mfas_by_type) == %{
               MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
               MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
               MapSet.new([Date, DateTime, Time]) => [{Calendar.ISO, :zero_pad, 2}],
               MapSet.new([DateTime, Time]) => [{Calendar.ISO, :time_to_string, 4}],
               MapSet.new([Time]) => [{String.Chars.Time, :to_string, 1}]
             }
    end

    test "groups the MFAs of exception callbacks" do
      mfas_by_callback = %{
        {:blame, KeyError} => [{KeyError, :blame, 2}, {Module18, :my_fun, 0}],
        {:exception, KeyError} => [{KeyError, :exception, 1}, {Module18, :my_fun, 0}]
      }

      assert group_mfas_by_signature(mfas_by_callback) == %{
               MapSet.new([{:blame, KeyError}]) => [{KeyError, :blame, 2}],
               MapSet.new([{:blame, KeyError}, {:exception, KeyError}]) => [
                 {Module18, :my_fun, 0}
               ],
               MapSet.new([{:exception, KeyError}]) => [{KeyError, :exception, 1}]
             }
    end

    test "returns an empty map for no types" do
      assert group_mfas_by_signature(%{}) == %{}
    end
  end

  test "gzip_path/1" do
    assert gzip_path("/my_static_dir/runtime-AAAAAAAA.js") ==
             "/my_static_dir/runtime-AAAAAAAA.js.gz"
  end

  describe "hide_server_only_defaults/1" do
    # The fields of the struct literal in the given struct function, as IR by field name. __struct__/1
    # reduces the given pairs over the literal.
    defp struct_fields_ir(module_def, arity) do
      fun_def =
        Enum.find(
          module_def.body.expressions,
          &match?(%IR.FunctionDefinition{name: :__struct__, arity: ^arity}, &1)
        )

      %IR.MapType{data: data} = find_struct_literal(fun_def.clause.body, module_def.module)

      Map.new(data, fn {%IR.AtomType{value: name}, value} -> {name, value} end)
    end

    defp find_struct_literal(%IR.MapType{data: data} = map_type, module) do
      if {%IR.AtomType{value: :__struct__}, module} in data, do: map_type
    end

    defp find_struct_literal(%IR.Block{expressions: expressions}, module) do
      Enum.find_value(expressions, &find_struct_literal(&1, module))
    end

    defp find_struct_literal(%IR.RemoteFunctionCall{args: args}, module) do
      Enum.find_value(args, &find_struct_literal(&1, module))
    end

    defp find_struct_literal(_ir, _module), do: nil

    test "puts the placeholder in each server-only attribute of an entity type's struct" do
      module_def = IR.for_module(ReadersReport)
      result = hide_server_only_defaults(module_def)

      for arity <- [0, 1] do
        fields = struct_fields_ir(module_def, arity)
        assert fields.reviewed == %IR.AtomType{value: false}

        expected =
          Enum.reduce([:reviewed, :steward_id], fields, fn name, acc ->
            %{acc | name => IR.for_term!(%ServerOnly{__meta__: %{field: name}})}
          end)

        assert struct_fields_ir(result, arity) == expected
      end
    end

    test "keeps the default of an attribute that isn't server-only" do
      module_def = IR.for_module(Entity2)

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "puts the placeholder as the default of each server-only attribute in __attributes__/0" do
      # The IR of the attribute list __attributes__/0 sorts, by attribute name.
      attributes_ir = fn module_def ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: Enum},
          function: :sort,
          args: [%IR.ListType{data: data}]
        } = body_ir(module_def, :__attributes__)

        Map.new(data, fn %IR.TupleType{data: [%IR.AtomType{value: name} | _rest]} = tuple ->
          {name, tuple}
        end)
      end

      result = hide_server_only_defaults(IR.for_module(ReadersReport))
      sentinel = %ServerOnly{__meta__: %{field: :reviewed}}

      # steward_id declares no default, so it gets none.
      assert attributes_ir.(result) == %{
               reviewed:
                 IR.for_term!({:reviewed, :boolean, default: sentinel, server_only: true}),
               steward_id: IR.for_term!({:steward_id, :id, server_only: true})
             }
    end

    test "leaves no server-only default or constraint in the IR of __attributes__/0" do
      module = __MODULE__.AttributeList

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :code, :string, default: "code-default", format: ~r/-(default|format)$/, server_only: true
        attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true
        attribute :label, :string, default: "label-default", max_length: 7001
        attribute :token, :string, max_length: 7002, server_only: true
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])

      ir_text = fn module_def ->
        module_def
        |> function_clause_ir(:__attributes__)
        |> inspect(limit: :infinity, printable_limit: :infinity)
      end

      text_before = ir_text.(module_def)

      text_after =
        module_def
        |> hide_server_only_defaults()
        |> ir_text.()

      for text <- ["code-default", "-(default|format)", "2031", "7002"] do
        assert String.contains?(text_before, text)
        refute String.contains?(text_after, text)
      end

      for text <- ["label-default", "max_length", "7001"] do
        assert String.contains?(text_after, text)
      end
    end

    # Compiles an entity type and a module that holds copies of the type's attribute list in module
    # attributes. Returns the second module's IR.
    defp attribute_list_copies_ir(caller, functions) do
      module = "#{inspect(caller)}.Declared"

      code = """
      defmodule #{module} do
        use Hologram.Entity

        attribute :code, :string, default: "code-default", max_length: 20, server_only: true
        attribute :kind, :enum, default: :a, server_only: true, values: [:a, :b]
        attribute :label, :string, default: "label-default", max_length: 30, server_only: false
        attribute :note, :string, default: "note-default", max_length: 40
      end

      defmodule #{inspect(caller)} do
        @attributes #{module}.__attributes__()
        @opts_by_name Map.new(@attributes, fn {name, _type, opts} -> {name, opts} end)
        @opts_maps_by_name Map.new(@opts_by_name, fn {name, opts} -> {name, Map.new(opts)} end)

        #{functions}
      end
      """

      IR.for_module(caller, compile_modules(code)[caller])
    end

    # The attribute list attribute_list_copies_ir/2 copies, as the client may have it. The given function
    # returns the placeholder for an attribute name.
    defp hidden_attribute_list(placeholder) do
      [
        {:code, :string, default: placeholder.(:code), server_only: true},
        {:kind, :enum, default: placeholder.(:kind), server_only: true, values: [:a, :b]},
        {:label, :string, default: "label-default", max_length: 30, server_only: false},
        {:note, :string, default: "note-default", max_length: 40}
      ]
    end

    defp hidden_opts_by_name do
      fn _name -> %ServerOnly{} end
      |> hidden_attribute_list()
      |> Map.new(fn {name, _type, opts} -> {name, opts} end)
    end

    defp hidden_opts_maps_by_name do
      Map.new(hidden_opts_by_name(), fn {name, opts} -> {name, Map.new(opts)} end)
    end

    # The given literal's IR with the pairs of each map in it sorted, since their order differs between
    # the beam and the IR of the same term.
    defp sort_map_pairs(%IR.MapType{data: data}) do
      sorted_data =
        data
        |> Enum.map(fn {key, value} -> {sort_map_pairs(key), sort_map_pairs(value)} end)
        |> Enum.sort()

      %IR.MapType{data: sorted_data}
    end

    defp sort_map_pairs(%{data: data} = ir) when is_list(data) do
      %{ir | data: Enum.map(data, &sort_map_pairs/1)}
    end

    defp sort_map_pairs(ir), do: ir

    test "puts the placeholder in the copies of an attribute list" do
      functions = """
      def list, do: @attributes

      def opts_by_name, do: @opts_by_name

      def opts_maps_by_name, do: @opts_maps_by_name

      def variable_map(limit), do: %{default: 1, max: limit, server_only: true}

      def variable_opts(limit), do: [default: limit + 1, max: limit, server_only: true]

      def variable_tuple(limit), do: {:code, :integer, [default: 1, max: limit, server_only: true]}
      """

      module_def = attribute_list_copies_ir(__MODULE__.AttributeListCopies, functions)
      result = hide_server_only_defaults(module_def)

      expected_list = hidden_attribute_list(&%ServerOnly{__meta__: %{field: &1}})

      assert sort_map_pairs(body_ir(result, :list)) ==
               sort_map_pairs(IR.for_term!(expected_list))

      assert sort_map_pairs(body_ir(result, :opts_by_name)) ==
               sort_map_pairs(IR.for_term!(hidden_opts_by_name()))

      assert sort_map_pairs(body_ir(result, :opts_maps_by_name)) ==
               sort_map_pairs(IR.for_term!(hidden_opts_maps_by_name()))

      # A copy never holds a variable, so the developer wrote these.
      for name <- [:variable_map, :variable_opts, :variable_tuple] do
        assert function_clause_ir(result, name) == function_clause_ir(module_def, name)
      end
    end

    test "keeps options that hold code a copied value can't" do
      functions = """
      def anonymous_function, do: [default: 1, max: fn -> 1 end, server_only: true]

      def comprehension, do: [default: 1, max: for(1 <- [1], do: 1), server_only: true]

      def copy, do: @opts_by_name

      def stacktrace do
        :erlang.error(:my_error)
      rescue
        ErlangError -> [default: 1, max: __STACKTRACE__, server_only: true]
      end

      def try_after do
        [
          default: 1,
          max:
            try do
              1
            after
              2
            end,
          server_only: true
        ]
      end

      def with_else do
        [
          default: 1,
          max:
            with 1 <- :erlang.phash2(1) do
              1
            else
              2 -> 2
            end,
          server_only: true
        ]
      end
      """

      module_def = attribute_list_copies_ir(__MODULE__.AttributeOptsCode, functions)
      result = hide_server_only_defaults(module_def)

      assert sort_map_pairs(body_ir(result, :copy)) ==
               sort_map_pairs(IR.for_term!(hidden_opts_by_name()))

      changed_functions =
        Enum.reject(
          [:anonymous_function, :comprehension, :stacktrace, :try_after, :with_else],
          &(function_clause_ir(result, &1) == function_clause_ir(module_def, &1))
        )

      assert changed_functions == []
    end

    test "goes by the first server_only option when an attribute repeats it" do
      module = __MODULE__.RepeatedServerOnly

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :hidden, :string, server_only: true, default: "a", max_length: 20, server_only: false
        attribute :public, :string, server_only: false, default: "b", max_length: 30, server_only: true
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])

      assert Entity.server_only_attribute_names(module) == [:hidden]

      assert %IR.RemoteFunctionCall{args: [list_before]} = body_ir(module_def, :__attributes__)

      assert %IR.RemoteFunctionCall{args: [list]} =
               module_def
               |> hide_server_only_defaults()
               |> body_ir(:__attributes__)

      attribute = fn %IR.ListType{data: data}, name ->
        Enum.find(data, &match?(%IR.TupleType{data: [%IR.AtomType{value: ^name} | _rest]}, &1))
      end

      sentinel = %ServerOnly{__meta__: %{field: :hidden}}

      assert attribute.(list, :hidden) ==
               IR.for_term!(
                 {:hidden, :string, server_only: true, default: sentinel, server_only: false}
               )

      assert attribute.(list, :public) == attribute.(list_before, :public)
    end

    test "puts the placeholder in a copy of an attribute's options that holds a function capture" do
      functions = """
      @code Keyword.put(@opts_by_name.code, :check, &String.valid?/1)

      def code, do: @code
      """

      module_def = attribute_list_copies_ir(__MODULE__.AttributeOptsCapture, functions)
      result = hide_server_only_defaults(module_def)

      %IR.ListType{data: [check | _opts]} = body_ir(module_def, :code)

      assert %IR.TupleType{
               data: [
                 %IR.AtomType{value: :check},
                 %IR.AnonymousFunctionType{captured_function: :valid?}
               ]
             } = check

      %IR.ListType{data: hidden_opts} = IR.for_term!(default: %ServerOnly{}, server_only: true)

      assert sort_map_pairs(body_ir(result, :code)) ==
               sort_map_pairs(%IR.ListType{data: [check | hidden_opts]})
    end

    test "puts the placeholder in the copies of an attribute list in a clause head" do
      functions = """
      defstruct [:default, :max, :server_only]

      def list(@attributes), do: 1

      def opts_by_name(@opts_by_name), do: 1

      def opts_maps_by_name(@opts_maps_by_name), do: 1

      def partial_bind({:code, :string, [default: default, server_only: true]}), do: default

      def partial_map(%{default: default, server_only: true}), do: default

      def partial_pin(x, y) do
        case x do
          [default: ^y, server_only: true] -> 1
        end
      end

      def partial_skip(default: "code-default", max_length: _, server_only: true), do: 1

      def struct_fields(%__MODULE__{default: 1, max: 2, server_only: true}), do: 1
      """

      module_def = attribute_list_copies_ir(__MODULE__.AttributeListPatterns, functions)
      result = hide_server_only_defaults(module_def)

      expected_list = hidden_attribute_list(&%ServerOnly{__meta__: %{field: &1}})

      expected_by_function = [
        list: expected_list,
        opts_by_name: hidden_opts_by_name(),
        opts_maps_by_name: hidden_opts_maps_by_name()
      ]

      for {name, expected} <- expected_by_function do
        assert function_clause_ir(module_def, name).blame

        clause = function_clause_ir(result, name)

        assert [param] = clause.params
        assert sort_map_pairs(param) == sort_map_pairs(IR.for_term!(expected))
        assert clause.blame == nil
      end

      # A pattern of a struct, or one that binds or skips a part of the options, is what the developer wrote.
      for name <- [:partial_bind, :partial_map, :partial_pin, :partial_skip, :struct_fields] do
        assert function_clause_ir(result, name) == function_clause_ir(module_def, name)
      end
    end

    test "puts the placeholder in place of the values the rules in __policies__/0 compare with" do
      {beams, module} = compile_policy_values(PolicyValues.rules_code(__MODULE__.PolicyRules))
      module_def = IR.for_module(module, beams[module])
      result = hide_server_only_defaults(module_def)

      # The function reverses the list the rules were accumulated in.
      assert %IR.RemoteFunctionCall{function: :reverse, args: [policies]} =
               body_ir(result, :__policies__)

      expected_policies = Enum.reverse(PolicyValues.hidden_policies())

      assert sort_map_pairs(policies) == sort_map_pairs(IR.for_term!(expected_policies))

      # The server runs the module itself.
      assert hd(module.__policies__()) == {:read, nil, nil, [code: {:==, "secret-1"}], nil, nil}
    end

    test "puts the placeholder in the copies of an entity type's rules" do
      functions = """
      def body, do: @policies

      def head(@policies), do: 1
      """

      caller = __MODULE__.PolicyRuleCopies
      {beams, _module} = compile_policy_values(PolicyValues.rules_code(caller, functions))
      module_def = IR.for_module(caller, beams[caller])
      result = hide_server_only_defaults(module_def)

      expected = sort_map_pairs(IR.for_term!(PolicyValues.hidden_policies()))

      assert sort_map_pairs(body_ir(result, :body)) == expected

      assert function_clause_ir(module_def, :head).blame

      clause = function_clause_ir(result, :head)

      assert [param] = clause.params
      assert sort_map_pairs(param) == expected
      assert clause.blame == nil
    end

    test "keeps the tuples of six items that aren't a copied rule" do
      module = __MODULE__.PolicyRuleLookalikes

      code = """
      defmodule #{inspect(module)} do
        def fields, do: {:read, nil, nil, [code: {:==, "a"}], nil, [:code]}

        def name, do: {:read, nil, nil, [code: {:==, "a"}], "name", nil}

        def operation, do: {:archive, nil, nil, [code: {:==, "a"}], nil, nil}

        def pattern({:read, nil, nil, [code: {:==, code}], nil, nil}), do: code

        def predicates, do: {:read, nil, nil, "a", nil, nil}

        def skip({:read, _, nil, [code: {:==, "a"}], nil, nil}), do: 1

        def variable(code), do: {:read, nil, nil, [code: {:==, code}, label: {:==, "a"}], nil, nil}
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "puts the placeholder in place of the values the rules in __declarations__/0 compare with" do
      {beams, module} =
        compile_policy_values(PolicyValues.declarations_code(__MODULE__.PolicyDeclarations))

      module_def = IR.for_module(module, beams[module])
      result = hide_server_only_defaults(module_def)

      expected =
        module
        |> PolicyValues.hidden_declarations()
        |> IR.for_term!()
        |> sort_map_pairs()

      assert sort_map_pairs(body_ir(result, :__declarations__)) == expected

      # The server runs the module itself.
      assert {:allow, :cancel, [when: [{[:parent, :code], {:!=, "secret-4"}}]]} in module.__declarations__()
    end

    test "puts the placeholder in the copies of a policy module's declarations" do
      caller = __MODULE__.PolicyDeclarationCopies
      {beams, module} = compile_policy_values(PolicyValues.declarations_code(caller))
      module_def = IR.for_module(caller, beams[caller])
      result = hide_server_only_defaults(module_def)

      expected =
        module
        |> PolicyValues.hidden_declarations()
        |> IR.for_term!()
        |> sort_map_pairs()

      assert sort_map_pairs(body_ir(result, :body)) == expected

      assert function_clause_ir(module_def, :head).blame

      clause = function_clause_ir(result, :head)

      assert [param] = clause.params
      assert sort_map_pairs(param) == expected
      assert clause.blame == nil
    end

    test "keeps the tuples of three items that aren't a copied allow declaration" do
      module = __MODULE__.PolicyDeclarationLookalikes

      code = """
      defmodule #{inspect(module)} do
        def condition, do: {:allow, :read, [when: "a"]}

        def name, do: {:deny, :read, [when: [code: {:==, "a"}]]}

        def operation, do: {:allow, :archive, [when: [code: {:==, "a"}]]}

        def pattern({:allow, :read, [when: [code: {:==, code}]]}), do: code

        def skip({:allow, :read, [to: _, when: [code: {:==, "a"}]]}), do: 1

        def variable(code), do: {:allow, :read, [when: [code: {:==, code}, label: {:==, "a"}]]}

        def variable_operation(role), do: {:allow, {:grant_role, role}, [when: [code: {:==, "a"}]]}
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "keeps the other functions of an entity type" do
      other_functions = fn module_def ->
        Enum.reject(
          module_def.body.expressions,
          &match?(
            %IR.FunctionDefinition{name: name}
            when name in [:__attributes__, :__policies__, :__struct__],
            &1
          )
        )
      end

      module_def = IR.for_module(ReadersReport)
      result = hide_server_only_defaults(module_def)

      assert other_functions.(result) == other_functions.(module_def)
    end

    test "keeps the IR of a struct module that isn't an entity type" do
      module_def = IR.for_module(ServerOnly)

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "keeps the IR of the grant type, without reading the data model" do
      module_def = IR.for_module(RoleGrant)

      on_exit(&Model.release/0)

      # A read of the data model under a hold refuses.
      Model.hold()

      assert hide_server_only_defaults(module_def) == module_def
    end

    # Compiles an entity type that derives Inspect with the given options, see compile_with_inspect/2.
    defp derive_inspect(module, derive_opts) do
      code = """
      defmodule #{inspect(module)} do
        @derive {Inspect, #{inspect(derive_opts)}}
        use Hologram.Entity

        attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true
        attribute :label, :string, default: "label-default"
        attribute :note, :string, optional: true, server_only: true
        attribute :token, :string, default: "token-default", server_only: true
      end
      """

      compile_with_inspect(module, code)
    end

    # Returns the given module the code defines, its Inspect implementation and the implementation's
    # beam. The compiler warns that an implementation of the already consolidated Inspect has no effect.
    defp compile_with_inspect(module, code) do
      beams = compile_modules(code)
      impl = Module.safe_concat(Inspect, module)

      {module, impl, beams[impl]}
    end

    # Returns the beams of the modules the given code defines, by module. Code compiled inside the test
    # run carries no debug info unless asked for.
    defp compile_modules(code) do
      debug_info? = Code.get_compiler_option(:debug_info)
      Code.put_compiler_option(:debug_info, true)

      {beams, _diagnostics} =
        try do
          Code.with_diagnostics(fn -> Code.compile_string(code) end)
        after
          Code.put_compiler_option(:debug_info, debug_info?)
        end

      on_exit(fn ->
        for {beam_module, _beam} <- beams do
          :code.purge(beam_module)
          :code.delete(beam_module)
        end
      end)

      Map.new(beams)
    end

    # The beams by module of the code PolicyValues gives, and the entity type or the policy module.
    defp compile_policy_values({code, module}) do
      {compile_modules(code), Module.safe_concat([module])}
    end

    # The defaults the given derived Inspect implementation compares the fields with, as IR by field
    # name. They are the literal map the one case of that kind matches on.
    defp inspect_defaults_ir(module_def) do
      [%IR.MapType{data: data}] = literal_map_conditions(module_def.body.expressions)

      Map.new(data, fn {%IR.AtomType{value: name}, value} -> {name, value} end)
    end

    defp literal_map_conditions(%IR.Case{condition: %IR.MapType{} = condition, clauses: clauses}) do
      [condition | literal_map_conditions(clauses)]
    end

    defp literal_map_conditions(list) when is_list(list) do
      Enum.flat_map(list, &literal_map_conditions/1)
    end

    defp literal_map_conditions(map) when is_map(map) do
      map
      |> Map.values()
      |> literal_map_conditions()
    end

    defp literal_map_conditions(tuple) when is_tuple(tuple) do
      tuple
      |> Tuple.to_list()
      |> literal_map_conditions()
    end

    defp literal_map_conditions(_ir), do: []

    # The given module's IR with the defaults taken out of its derived Inspect implementation.
    defp without_inspect_defaults(%IR.Case{condition: %IR.MapType{}} = ir_case) do
      %{ir_case | condition: nil}
    end

    defp without_inspect_defaults(list) when is_list(list) do
      Enum.map(list, &without_inspect_defaults/1)
    end

    defp without_inspect_defaults(map) when is_map(map) do
      :maps.map(fn _key, value -> without_inspect_defaults(value) end, map)
    end

    defp without_inspect_defaults(tuple) when is_tuple(tuple) do
      tuple
      |> Tuple.to_list()
      |> without_inspect_defaults()
      |> List.to_tuple()
    end

    defp without_inspect_defaults(ir), do: ir

    test "puts the placeholder in the listed optional fields of a derived Inspect" do
      optional = [:expires_on, :label, :note, :token]
      {_module, impl, beam} = derive_inspect(__MODULE__.InspectOptionalList, optional: optional)

      module_def = IR.for_module(impl, beam)
      result = hide_server_only_defaults(module_def)

      assert inspect_defaults_ir(module_def).token == IR.for_term!("token-default")

      assert inspect_defaults_ir(result) == %{
               expires_on: IR.for_term!(%ServerOnly{__meta__: %{field: :expires_on}}),
               label: IR.for_term!("label-default"),
               note: IR.for_term!(%ServerOnly{__meta__: %{field: :note}}),
               token: IR.for_term!(%ServerOnly{__meta__: %{field: :token}})
             }

      # Besides the defaults nothing changes, the patterns of the case included.
      assert without_inspect_defaults(result) == without_inspect_defaults(module_def)

      refute inspect(result, limit: :infinity, printable_limit: :infinity) =~ "token-default"
    end

    test "puts the placeholder in a derived Inspect with all fields optional" do
      {_module, impl, beam} = derive_inspect(__MODULE__.InspectOptionalAll, optional: :all)

      module_def = IR.for_module(impl, beam)
      result = hide_server_only_defaults(module_def)

      expected =
        Enum.reduce([:expires_on, :note, :token], inspect_defaults_ir(module_def), fn name, acc ->
          %{acc | name => IR.for_term!(%ServerOnly{__meta__: %{field: name}})}
        end)

      assert expected.label == IR.for_term!("label-default")
      assert inspect_defaults_ir(result) == expected

      refute inspect(result, limit: :infinity, printable_limit: :infinity) =~ "token-default"
    end

    test "puts the placeholder in a derived Inspect whatever the type of the default" do
      module = __MODULE__.InspectTypes

      code = """
      defmodule #{inspect(module)} do
        @derive {Inspect, optional: [:a, :b, :c, :d, :e, :f, :g]}
        use Hologram.Entity

        attribute :a, :boolean, default: true, server_only: true
        attribute :b, :date, default: ~D[2031-02-03], server_only: true
        attribute :c, :datetime, default: ~U[2031-02-03 04:05:06.000000Z], server_only: true
        attribute :d, :enum, default: :x, server_only: true, values: [:x, :y]
        attribute :e, :float, default: -1.5, server_only: true
        attribute :f, :integer, default: -7, server_only: true
        attribute :g, :time, default: ~T[04:05:06.000000], server_only: true
      end
      """

      {_module, impl, beam} = compile_with_inspect(module, code)

      result =
        impl
        |> IR.for_module(beam)
        |> hide_server_only_defaults()

      expected =
        Map.new([:a, :b, :c, :d, :e, :f, :g], fn name ->
          {name, IR.for_term!(%ServerOnly{__meta__: %{field: name}})}
        end)

      assert inspect_defaults_ir(result) == expected
    end

    test "keeps a derived Inspect without optional fields" do
      {_module_1, impl_1, beam_1} = derive_inspect(__MODULE__.InspectOnly, only: [:label, :token])
      {_module_2, impl_2, beam_2} = derive_inspect(__MODULE__.InspectExcept, except: [:token])

      for {impl, beam} <- [{impl_1, beam_1}, {impl_2, beam_2}] do
        module_def = IR.for_module(impl, beam)

        assert hide_server_only_defaults(module_def) == module_def
      end
    end

    test "keeps the derived Inspect of a struct that isn't an entity type" do
      module = __MODULE__.InspectPlainStruct

      code = """
      defmodule #{inspect(module)} do
        @derive {Inspect, optional: [:token]}
        defstruct token: "token-default"
      end
      """

      {_module, impl, beam} = compile_with_inspect(module, code)
      module_def = IR.for_module(impl, beam)

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "keeps a hand-written Inspect implementation of an entity type" do
      module = __MODULE__.InspectHandWritten

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :token, :string, default: "token-default", server_only: true

        defimpl Inspect do
          def inspect(entity, opts) do
            labels = %{token: "token-default"}
            field = opts.custom_options[:field]

            # The shape of a derived lookup, with a value that isn't the default.
            case %{token: "other"} do
              %{^field => label} -> label
              %{} -> ""
            end

            case %{token: "token-default"} do
              %{token: "token-default"} -> labels.token
              %{token: label} -> label <> entity.id
            end
          end
        end
      end
      """

      {_module, impl, beam} = compile_with_inspect(module, code)
      module_def = IR.for_module(impl, beam)

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "puts the placeholder in a hand-written Inspect lookup of a default that a sigil writes" do
      module = __MODULE__.InspectHandWrittenSigil

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true

        defimpl Inspect do
          def inspect(_entity, opts) do
            field = opts.custom_options[:field]

            case %{expires_on: ~D[2031-02-03]} do
              %{^field => default} -> default
              %{} -> ""
            end
          end
        end
      end
      """

      {_module, impl, beam} = compile_with_inspect(module, code)

      result =
        impl
        |> IR.for_module(beam)
        |> hide_server_only_defaults()

      assert inspect_defaults_ir(result) == %{expires_on: sentinel_ir(:expires_on)}
    end

    test "leaves the derived Inspect the server runs with the defaults" do
      {module, impl, _beam} = derive_inspect(__MODULE__.InspectServer, optional: [:token])

      inspect_entity = fn entity ->
        {doc, _opts} = impl.inspect(entity, %Inspect.Opts{})

        doc
        |> Inspect.Algebra.format(:infinity)
        |> IO.iodata_to_binary()
      end

      entity = struct!(module)

      refute inspect_entity.(entity) =~ "token:"
      assert inspect_entity.(%{entity | token: "other"}) =~ ~s/token: "other"/
    end

    # The one expression in the body of the given module's function.
    defp body_ir(module_def, name) do
      %IR.FunctionClause{body: %IR.Block{expressions: [expression]}} =
        function_clause_ir(module_def, name)

      expression
    end

    # The fields of the given struct literal's IR, in their order.
    defp literal_fields_ir(%IR.RemoteFunctionCall{
           function: :__struct__,
           args: [%IR.ListType{data: pairs}]
         }) do
      Enum.map(pairs, fn %IR.TupleType{data: [%IR.AtomType{value: name}, value]} ->
        {name, value}
      end)
    end

    defp literal_fields_ir(%IR.MapType{data: data}) do
      Enum.map(data, fn {%IR.AtomType{value: name}, value} -> {name, value} end)
    end

    # The IR of the struct fixture's functions, before and after hiding.
    defp struct_literals_ir(name) do
      module_def = IR.for_module(StructLiterals)

      result =
        module_def
        |> hide_server_only_defaults()
        |> body_ir(name)

      {body_ir(module_def, name), result}
    end

    test "drops the server-only defaults from a struct literal" do
      for name <- [:defaults_struct, :set_field_struct] do
        {before, result} = struct_literals_ir(name)
        fields = literal_fields_ir(before)

        assert {:reviewed, IR.for_term!(false)} in fields
        assert {:steward_id, IR.for_term!(nil)} in fields

        assert literal_fields_ir(result) == Keyword.drop(fields, [:reviewed, :steward_id])
      end
    end

    test "keeps a server-only attribute that a struct literal sets to another value" do
      {before, result} = struct_literals_ir(:set_server_only_struct)
      fields = literal_fields_ir(before)

      assert fields[:reviewed] == IR.for_term!(true)
      assert literal_fields_ir(result) == Keyword.delete(fields, :steward_id)
    end

    test "builds a struct that a module attribute holds without the server-only defaults" do
      {before, result} = struct_literals_ir(:attribute_struct)
      fields = literal_fields_ir(before)

      assert %IR.MapType{} = before
      assert fields[:__struct__] == IR.for_term!(ReadersReport)
      assert fields[:reviewed] == IR.for_term!(false)
      assert fields[:steward_id] == IR.for_term!(nil)

      assert %IR.RemoteFunctionCall{} = result

      assert literal_fields_ir(result) ==
               Keyword.drop(fields, [:__struct__, :reviewed, :steward_id])
    end

    test "drops the server-only defaults from a struct nested in a module attribute" do
      {before, attribute_struct} = struct_literals_ir(:attribute_struct)
      refute attribute_struct == before

      expected = %IR.ListType{
        data: [
          %IR.TupleType{
            data: [
              IR.for_term!(:item),
              %IR.TupleType{data: [IR.for_term!(1), attribute_struct]}
            ]
          }
        ]
      }

      assert {_before, ^expected} = struct_literals_ir(:nested_attribute_struct)
    end

    test "walks nested code, but not its struct updates and patterns of some fields" do
      {%IR.MatchOperator{} = match_before, match_result, case_before, case_result} =
        nested_structs_ir()

      # The fun's param stays, the struct its body builds loses the defaults.
      assert %IR.AnonymousFunctionType{clauses: [fun_before]} = match_before.right
      assert %IR.AnonymousFunctionType{clauses: [fun_result]} = match_result.right
      assert fun_result.params == fun_before.params

      assert %IR.Block{expressions: [fun_struct]} = fun_result.body
      assert sorted_field_names(fun_struct) == visible_fields()

      # The default a pattern spells stays.
      assert [pattern_before, _id_clause_before] = case_before.clauses
      assert [pattern_result, id_clause] = case_result.clauses
      assert pattern_result.match == pattern_before.match
      assert inspect(pattern_result.match, limit: :infinity) =~ "value: false"

      assert %IR.Block{
               expressions: [
                 %IR.TupleType{data: [_report, %IR.AnonymousFunctionCall{args: [arg]}]}
               ]
             } = pattern_result.body

      assert sorted_field_names(arg) == visible_fields()

      # So does the one an update sets.
      assert %IR.Block{
               expressions: [%IR.MapUpdateOperator{data: update_data, map: updated_struct}]
             } = id_clause.body

      assert update_data == [{IR.for_term!(:reviewed), IR.for_term!(false)}]
      assert sorted_field_names(updated_struct) == visible_fields()
    end

    defp nested_structs_ir do
      module_def = IR.for_module(StructLiterals)

      [[match_before, case_before], [match_result, case_result]] =
        for ir <- [module_def, hide_server_only_defaults(module_def)] do
          function_clause_ir(ir, :nested_structs).body.expressions
        end

      {match_before, match_result, case_before, case_result}
    end

    defp sorted_field_names(literal) do
      literal
      |> literal_fields_ir()
      |> Keyword.keys()
      |> Enum.sort()
    end

    # The fields a struct literal keeps. It lists the ones the code sets last.
    defp visible_fields do
      hidden_names = [:__struct__, :reviewed, :steward_id]

      %ReadersReport{}
      |> Map.keys()
      |> Enum.reject(&(&1 in hidden_names))
      |> Enum.sort()
    end

    test "drops a server-only default whatever its type" do
      module = __MODULE__.StructLiteralTypes
      caller = __MODULE__.StructLiteralTypesCaller

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :a, :boolean, default: true, server_only: true
        attribute :b, :date, default: ~D[2031-02-03], server_only: true
        attribute :c, :datetime, default: ~U[2031-02-03 04:05:06.000000Z], server_only: true
        attribute :d, :enum, default: :x, server_only: true, values: [:x, :y]
        attribute :e, :float, default: -1.5, server_only: true
        attribute :f, :integer, default: -7, server_only: true
        attribute :g, :time, default: ~T[04:05:06.000000], server_only: true
        attribute :h, :string, default: "kept"
      end

      defmodule #{inspect(caller)} do
        @blank %#{inspect(module)}{}

        def attribute_struct, do: @blank

        def defaults_struct, do: %#{inspect(module)}{}
      end
      """

      beam = compile_modules(code)[caller]

      result =
        caller
        |> IR.for_module(beam)
        |> hide_server_only_defaults()

      for name <- [:attribute_struct, :defaults_struct] do
        fields =
          result
          |> body_ir(name)
          |> literal_fields_ir()

        assert fields[:h] == IR.for_term!("kept")
        assert Keyword.take(fields, [:a, :b, :c, :d, :e, :f, :g]) == []
      end
    end

    # The IR of the given function before and after hiding, in a module that defines it with the given
    # body. The body can use the entity type, whose name starts with the module's, as Entity.
    defp date_and_time_literal_irs(module, body) do
      entity_type = "#{inspect(module)}.Entity"

      code = """
      defmodule #{entity_type} do
        use Hologram.Entity

        attribute :a, :date, default: ~D[2031-02-03], server_only: true
        attribute :b, :datetime, default: ~U[2031-02-03 04:05:06.000000Z], server_only: true
        attribute :c, :time, default: ~T[04:05:06.000000], server_only: true
        attribute :d, :date, default: ~D[2031-02-03], server_only: true
      end

      defmodule #{inspect(module)} do
        alias #{entity_type}

        def literal, do: #{body}
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])

      {body_ir(module_def, :literal), body_ir(hide_server_only_defaults(module_def), :literal)}
    end

    test "drops a server-only date or time default that a struct literal writes itself" do
      {before, result} =
        date_and_time_literal_irs(__MODULE__.WrittenDefaults, """
        %Entity{
          a: ~D[2031-02-03],
          b: ~U[2031-02-03 04:05:06.000000Z],
          c: ~T[04:05:06.000000],
          d: %Date{year: 2031, month: 2, day: 3}
        }
        """)

      fields = literal_fields_ir(before)

      for name <- [:a, :b, :c, :d] do
        assert %IR.RemoteFunctionCall{function: :__struct__} = fields[name]
      end

      assert literal_fields_ir(result) == Keyword.drop(fields, [:a, :b, :c, :d])
    end

    test "keeps a server-only date that a struct literal sets to another value than the default" do
      {before, result} =
        date_and_time_literal_irs(
          __MODULE__.WrittenOtherDate,
          "%Entity{a: ~D[2031-02-03], d: ~D[2031-02-04]}"
        )

      fields = literal_fields_ir(before)

      assert %IR.RemoteFunctionCall{function: :__struct__} = fields[:d]
      assert literal_fields_ir(result) == Keyword.drop(fields, [:a, :b, :c])
    end

    test "puts the placeholder in a map literal of some fields that writes a date default itself" do
      {before, result} =
        date_and_time_literal_irs(
          __MODULE__.WrittenPartialMap,
          "%{__struct__: Entity, a: ~D[2031-02-03], id: 1}"
        )

      assert %IR.MapType{} = before
      assert %IR.MapType{} = result

      fields = literal_fields_ir(before)

      assert literal_fields_ir(result) == Keyword.replace!(fields, :a, sentinel_ir(:a))
    end

    test "keeps a negative zero where the default is zero" do
      module = __MODULE__.StructLiteralZero
      caller = __MODULE__.StructLiteralZeroCaller

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        attribute :a, :float, default: 0.0, server_only: true
      end

      defmodule #{inspect(caller)} do
        def entity, do: %#{inspect(module)}{a: -0.0}
      end
      """

      fields =
        caller
        |> IR.for_module(compile_modules(code)[caller])
        |> hide_server_only_defaults()
        |> body_ir(:entity)
        |> literal_fields_ir()

      assert fields[:a] === %IR.FloatType{value: -0.0}
    end

    test "keeps the patterns that spell some of the fields" do
      module = __MODULE__.StructLiteralWalk
      type = inspect(ReadersReport)

      code = """
      defmodule #{inspect(module)} do
        def bitstring_generator do
          for <<x <- inspect(%#{type}{})>>, do: x
        end

        def case_clause(x) do
          case x do
            %#{type}{reviewed: false} when x != %#{type}{} -> %#{type}{}
          end
        end

        def catch_clause(fun) do
          fun.()
        catch
          :exit, %#{type}{reviewed: false} = x when x != %#{type}{} -> %#{type}{}
        end

        def with_clause(x) do
          with %#{type}{reviewed: false} when x != %#{type}{} <- %#{type}{}, do: x
        end
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])
      result = hide_server_only_defaults(module_def)

      assert literal_pattern_flags(module_def, :bitstring_generator) == [:default]
      assert literal_pattern_flags(result, :bitstring_generator) == [:hidden]

      assert literal_pattern_flags(module_def, :case_clause) == [:default, :default, :pattern]
      assert literal_pattern_flags(result, :case_clause) == [:hidden, :hidden, :pattern]

      assert literal_pattern_flags(module_def, :catch_clause) == [:default, :default, :pattern]
      assert literal_pattern_flags(result, :catch_clause) == [:hidden, :hidden, :pattern]

      assert literal_pattern_flags(module_def, :with_clause) == [:default, :default, :pattern]
      assert literal_pattern_flags(result, :with_clause) == [:hidden, :hidden, :pattern]
    end

    # Of each ReadersReport literal in the given function, sorted: whether it holds the default of the
    # server-only attribute, or is a pattern that spells it.
    defp literal_pattern_flags(module_def, name) do
      module_def
      |> function_clause_ir(name)
      |> literal_flags()
      |> Enum.sort()
    end

    defp literal_flags(%IR.RemoteFunctionCall{function: :__struct__} = call) do
      fields = literal_fields_ir(call)

      if Keyword.has_key?(fields, :reviewed), do: [:default], else: [:hidden]
    end

    defp literal_flags(%IR.MapType{data: data}) do
      pair = {IR.for_term!(:reviewed), IR.for_term!(false)}

      if pair in data, do: [:pattern], else: literal_flags(data)
    end

    defp literal_flags(list) when is_list(list), do: Enum.flat_map(list, &literal_flags/1)

    defp literal_flags(map) when is_map(map) do
      map
      |> Map.values()
      |> literal_flags()
    end

    defp literal_flags(tuple) when is_tuple(tuple) do
      tuple
      |> Tuple.to_list()
      |> literal_flags()
    end

    defp literal_flags(_ir), do: []

    test "drops the server-only defaults from a guard and from its source" do
      module = __MODULE__.StructLiteralGuard
      type = __MODULE__.StructLiteralGuardType

      code = """
      defmodule #{inspect(type)} do
        use Hologram.Entity

        attribute :token, :string, default: "token-default", server_only: true
      end

      defmodule #{inspect(module)} do
        @blank %#{inspect(type)}{}

        def attribute_guard(x) when x == @blank, do: x

        def literal_guard(x) when x == %#{inspect(type)}{}, do: x

        def other_guard(x) when is_map(x), do: x
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])
      result = hide_server_only_defaults(module_def)

      for name <- [:attribute_guard, :literal_guard] do
        before = function_clause_ir(module_def, name)
        clause = function_clause_ir(result, name)

        assert inspect(before.guards, limit: :infinity) =~ "token-default"

        assert inspect(before.blame, limit: :infinity, printable_limit: :infinity) =~
                 "token-default"

        refute inspect(clause.guards, limit: :infinity) =~ "token-default"
        assert clause.blame == nil
      end

      assert function_clause_ir(result, :other_guard) ==
               function_clause_ir(module_def, :other_guard)
    end

    test "puts the placeholder in a map literal that isn't the whole struct" do
      module = __MODULE__.StructLiteralPartial

      code = """
      defmodule #{inspect(module)} do
        @dropped Map.delete(%#{inspect(ReadersReport)}{}, :__meta__)
        @extra Map.put(%#{inspect(ReadersReport)}{}, :extra, 1)
        @set Map.put(%#{inspect(ReadersReport)}{reviewed: true}, :extra, 1)

        def dropped, do: @dropped

        def extra, do: @extra

        def partial, do: %{__struct__: #{inspect(ReadersReport)}, reviewed: false}

        def set, do: @set
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])
      result = hide_server_only_defaults(module_def)

      for name <- [:dropped, :extra, :partial] do
        fields =
          module_def
          |> body_ir(name)
          |> literal_fields_ir()

        assert %IR.MapType{} = literal = body_ir(result, name)
        assert literal_fields_ir(literal) == put_sentinels(fields)
      end

      fields =
        result
        |> body_ir(:set)
        |> literal_fields_ir()

      assert fields[:reviewed] == IR.for_term!(true)
      assert fields[:steward_id] == sentinel_ir(:steward_id)
    end

    test "keeps a server-only attribute that a struct literal has to give" do
      module = __MODULE__.StructLiteralEnforced
      caller = __MODULE__.StructLiteralEnforcedCaller

      code = """
      defmodule #{inspect(module)} do
        use Hologram.Entity

        @enforce_keys [:a, :b]

        attribute :a, :string, default: "token-default", server_only: true
        attribute :b, :string
        attribute :c, :string, default: "token-default", server_only: true
      end

      defmodule #{inspect(caller)} do
        @blank %#{inspect(module)}{a: "token-default", b: "x"}

        def attribute_struct, do: @blank

        def literal, do: %#{inspect(module)}{a: "token-default", b: "x"}

        def set, do: %#{inspect(module)}{a: "y", b: "x"}
      end
      """

      result =
        caller
        |> IR.for_module(compile_modules(code)[caller])
        |> hide_server_only_defaults()

      for {name, value} <- [
            attribute_struct: sentinel_ir(:a),
            literal: sentinel_ir(:a),
            set: IR.for_term!("y")
          ] do
        assert %IR.RemoteFunctionCall{} = literal = body_ir(result, name)

        fields = literal_fields_ir(literal)

        assert fields[:a] == value
        assert fields[:b] == IR.for_term!("x")
        refute Keyword.has_key?(fields, :c)
      end
    end

    test "puts the placeholder in the patterns of a whole struct" do
      module = __MODULE__.StructPatterns

      code = """
      defmodule #{inspect(module)} do
        @blank %#{inspect(ReadersReport)}{}

        def case_clause(x) do
          case x do
            @blank -> 1
          end
        end

        def catch_clause(fun) do
          fun.()
        catch
          :exit, @blank -> 1
        end

        def comprehension(xs), do: for(@blank <- xs, do: 1)

        def fun, do: fn @blank -> 1 end

        def match(x), do: {1, @blank} = x

        def param(@blank), do: 1

        def param_match(%{id: _id} = @blank), do: 1

        def with_clause(x) do
          with @blank <- x, do: 1
        end
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])
      result = hide_server_only_defaults(module_def)

      for name <- [
            :case_clause,
            :catch_clause,
            :comprehension,
            :fun,
            :match,
            :param,
            :param_match,
            :with_clause
          ] do
        before =
          module_def
          |> function_clause_ir(name)
          |> struct_maps_ir()

        maps =
          result
          |> function_clause_ir(name)
          |> struct_maps_ir()

        assert [%IR.MapType{} = map_before] = before
        assert [%IR.MapType{} = map] = maps

        fields = literal_fields_ir(map_before)

        assert fields[:reviewed] == IR.for_term!(false)
        assert literal_fields_ir(map) == put_sentinels(fields)
      end
    end

    test "drops the source of a clause whose pattern held a server-only default" do
      module = __MODULE__.StructPatternBlame

      code = """
      defmodule #{inspect(module)} do
        @blank %#{inspect(ReadersReport)}{}

        def partial_param(%#{inspect(ReadersReport)}{reviewed: false}), do: 1

        def whole_param(@blank), do: 1
      end
      """

      module_def = IR.for_module(module, compile_modules(code)[module])
      result = hide_server_only_defaults(module_def)

      assert function_clause_ir(module_def, :whole_param).blame
      assert function_clause_ir(result, :whole_param).blame == nil

      assert function_clause_ir(result, :partial_param) ==
               function_clause_ir(module_def, :partial_param)
    end

    defp put_sentinels(fields) do
      Enum.map(fields, fn
        {name, _value} when name in [:reviewed, :steward_id] -> {name, sentinel_ir(name)}
        field -> field
      end)
    end

    defp sentinel_ir(name), do: IR.for_term!(%ServerOnly{__meta__: %{field: name}})

    # The map literals and patterns of ReadersReport structs in the given IR.
    defp struct_maps_ir(%IR.MapType{data: data} = map_type) do
      if {IR.for_term!(:__struct__), IR.for_term!(ReadersReport)} in data,
        do: [map_type],
        else: struct_maps_ir(data)
    end

    defp struct_maps_ir(list) when is_list(list), do: Enum.flat_map(list, &struct_maps_ir/1)

    defp struct_maps_ir(map) when is_map(map) do
      map
      |> Map.values()
      |> struct_maps_ir()
    end

    defp struct_maps_ir(tuple) when is_tuple(tuple) do
      tuple
      |> Tuple.to_list()
      |> struct_maps_ir()
    end

    defp struct_maps_ir(_ir), do: []

    test "keeps the struct literals of other types" do
      module = __MODULE__.OtherStructLiterals

      code = """
      defmodule #{inspect(module)} do
        @entity %#{inspect(Entity2)}{}
        @version %Version{major: 1, minor: 0, patch: 0}

        def attribute_structs, do: [@entity, @version]

        def entity, do: %#{inspect(Entity2)}{c: "x"}

        def version, do: %Version{major: 1, minor: 0, patch: 0}
      end
      """

      beam = compile_modules(code)[module]
      module_def = IR.for_module(module, beam)

      assert hide_server_only_defaults(module_def) == module_def
    end

    test "keeps the hidden values of an entity type in the given PLT" do
      plt = PLT.start()

      module_def = IR.for_module(StructLiterals)

      assert hide_server_only_defaults(module_def, plt) == hide_server_only_defaults(module_def)

      assert PLT.get!(plt, ReadersReport) == %{
               reviewed:
                 {IR.for_term!(false), IR.for_term!(%ServerOnly{__meta__: %{field: :reviewed}})},
               steward_id:
                 {IR.for_term!(nil), IR.for_term!(%ServerOnly{__meta__: %{field: :steward_id}})}
             }
    end

    test "reads the hidden values of an entity type from the given PLT" do
      plt = PLT.start(items: [{ReadersReport, %{}}])

      module_def = IR.for_module(StructLiterals)

      assert hide_server_only_defaults(module_def, plt) == module_def
    end

    test "leaves the struct the server builds with its default" do
      assert %ReadersReport{reviewed: false, steward_id: nil} = %ReadersReport{}
    end
  end

  describe "js_inputs_changed?/2" do
    test "recorded inputs that match the files now" do
      refute js_inputs_changed?(
               %{"/app/a.mjs" => {:digest, 1}},
               %{"/app/a.mjs" => {:digest, 1}, "/app/b.mjs" => {:digest, 2}}
             )
    end

    test "a recorded input whose fingerprint moved" do
      assert js_inputs_changed?(%{"/app/a.mjs" => {:digest, 1}}, %{"/app/a.mjs" => {:digest, 2}})
    end

    test "a recorded input the fingerprints now do not hold" do
      assert js_inputs_changed?(%{"/app/a.mjs" => {:digest, 1}}, %{})
    end

    test "an input recorded as fresh never matches" do
      assert js_inputs_changed?(%{"/app/a.mjs" => :fresh}, %{"/app/a.mjs" => {:digest, 1}})
    end

    test "no recorded input" do
      refute js_inputs_changed?(%{}, %{})
    end
  end

  describe "list_atom_lookup_types/1" do
    test "lists every type of each signature whose chunk looks up atoms" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Date, Version]) => [{Module18, :my_fun, 0}, {:erlang, :_existing_atom, 1}],
        MapSet.new([Time, Version]) => [{:erlang, :_existing_atom, 1}],
        MapSet.new([DateTime]) => [{Module18, :my_fun, 0}],
        MapSet.new([:runtime_atoms]) => []
      }

      assert list_atom_lookup_types(mfas_by_signature) == [Date, Time, Version]
    end

    test "lists the exception callbacks whose chunk looks up atoms" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([{:blame, KeyError}]) => [{Module18, :my_fun, 0}],
        MapSet.new([{:exception, KeyError}]) => [{:erlang, :_existing_atom, 1}]
      }

      assert list_atom_lookup_types(mfas_by_signature) == [{:exception, KeyError}]
    end

    test "lists none when no chunk looks up atoms" do
      assert list_atom_lookup_types(%{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}) == []
    end
  end

  describe "list_code_script_types/1" do
    test "lists the scripts that the chunks of each type and exception callback need" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Time, Version]) => [{Module18, :my_fun, 0}, {:erlang, :delete_module, 1}],
        MapSet.new([Time]) => [{:erlang, :finish_loading, 1}],
        MapSet.new([{:exception, KeyError}]) => [{:erlang, :loaded, 0}],
        MapSet.new([:code_table]) => []
      }

      assert list_code_script_types(mfas_by_signature) == %{
               Time => [:code_loader, :code_table],
               Version => [:code_table],
               {:exception, KeyError} => [:code_table]
             }
    end

    test "lists none when no chunk needs a script" do
      assert list_code_script_types(%{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}) == %{}
    end
  end

  describe "list_code_scripts/1" do
    test "gives the loader and the table when one of the MFAs loads modules" do
      for mfa <- [
            {:code, :finish_loading, 1},
            {:erlang, :call_on_load_function, 1},
            {:erlang, :finish_after_on_load, 2},
            {:erlang, :finish_loading, 1},
            {:erlang, :has_prepared_code_on_load, 1},
            {:erts_code_purger, :finish_after_on_load, 2},
            {:erts_internal, :prepare_loading, 2}
          ] do
        assert list_code_scripts([{:erlang, :loaded, 0}, mfa]) == [:code_loader, :code_table]
      end
    end

    test "gives the table alone when one of the MFAs reads it and none loads modules" do
      for mfa <- [
            {:code_server, :call, 1},
            {:code_server, :is_sticky, 1},
            {:erlang, :check_old_code, 1},
            {:erlang, :delete_module, 1},
            {:erlang, :loaded, 0},
            {:erlang, :pre_loaded, 0},
            {:erts_code_purger, :purge, 1},
            {:erts_code_purger, :soft_purge, 1},
            {:erts_internal, :check_process_code, 1},
            {:erts_internal, :check_process_code, 3}
          ] do
        assert list_code_scripts([{Module22, :my_fun, 0}, mfa]) == [:code_table]
      end
    end

    test "gives none when no MFA needs one" do
      assert list_code_scripts([
               {Module22, :my_fun, 0},
               {:code, :all_available, 0},
               {:code, :is_loaded, 1},
               {:code, :which, 1},
               {:code_server, :is_loaded, 1},
               {:erlang, :_system_info_report, 1},
               {:erlang, :module_loaded, 1}
             ]) == []
    end

    test "gives the scripts that each hand-ported function reads" do
      # The functions that also work without the script they read.
      guarded_reads = [
        {{:code, :all_available, 0}, :code_table},
        {{:code, :which, 1}, :code_table},
        {{:code_server, :call, 1}, :code_loader},
        {{:code_server, :is_loaded, 1}, :code_table},
        {{:erlang, :_system_info_report, 1}, :code_table},
        {{:erts_internal, :request_system_task, 3}, :code_table}
      ]

      reads =
        for path <- Path.wildcard("#{@erlang_js_dir}/*.mjs"),
            [_match, function, arity, body] <-
              Regex.scan(~r"// Start (\S+)/(\d+)\R(.*?)// End \1/\2\R"s, File.read!(path)),
            {name, script} <- [{"codeLoader", :code_loader}, {"codeTable", :code_table}],
            body =~ ~r/\b#{name}\b/ do
          module_name = Path.basename(path, ".mjs")

          mfa =
            {String.to_existing_atom(module_name), String.to_existing_atom(function),
             String.to_integer(arity)}

          {mfa, script}
        end

      assert {{:erlang, :loaded, 0}, :code_table} in reads
      assert {{:erts_internal, :prepare_loading, 2}, :code_loader} in reads
      assert guarded_reads -- reads == []

      missing =
        Enum.reject(reads -- guarded_reads, fn {mfa, script} ->
          script in list_code_scripts([mfa])
        end)

      assert missing == []

      # The hand-ported functions of Elixir modules have no entries in the lists.
      elixir_port_paths = Path.wildcard("#{@js_dir}/elixir/**/*.mjs")
      assert elixir_port_paths != []

      for path <- elixir_port_paths do
        refute File.read!(path) =~ ~r/\bcode(Loader|Table)\b/
      end
    end

    test "code:which/1 names the server's preloaded modules when there's no script to tell them" do
      code_js = File.read!("#{@erlang_js_dir}/code.mjs")
      assert [_match, source] = Regex.run(~r"/(\^\(atomics\|.*\)\$)/\.test\(", code_js)

      regex = Regex.compile!(source)

      available =
        Enum.map(:code.all_available(), fn {name, _file, _loaded?} -> to_string(name) end)

      preloaded = Enum.map(:erlang.pre_loaded(), &to_string/1)

      matching =
        (available ++ preloaded)
        |> Enum.uniq()
        |> Enum.filter(&Regex.match?(regex, &1))

      assert Enum.sort(matching) == Enum.sort(preloaded)
    end
  end

  describe "list_bundle_reach_by_page/3" do
    test "lists what each page reaches", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules
    } do
      graph = CallGraph.get_graph(call_graph_without_runtime_mfas)
      module_info_plt = CallGraph.module_info_plt(call_graph_without_runtime_mfas)

      # A PLT per page, so that each expected list is computed on its own.
      expected =
        Enum.map(page_modules, fn page_module ->
          reach = CallGraph.list_page_reach(graph, page_module, PLT.start(), module_info_plt)
          {page_module, reach}
        end)

      result = list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)

      assert length(page_modules) > 1
      assert Enum.any?(result, fn {_page_module, reach} -> reach.types != [] end)
      assert Enum.all?(result, fn {_page_module, reach} -> reach.mfas != [] end)
      assert result == expected
    end

    test "passes the opts on to the listing of each page", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules
    } do
      graph = CallGraph.get_graph(call_graph_without_runtime_mfas)
      module_info_plt = CallGraph.module_info_plt(call_graph_without_runtime_mfas)

      opts = [
        gate: %{
          ir_plt: PLT.start(),
          pausable_execution?: false,
          runtime: %{
            exposed: %{},
            indirect_calls: [],
            open: MapSet.new(),
            page_callers: %{}
          }
        }
      ]

      expected =
        Enum.map(page_modules, fn page_module ->
          reach =
            CallGraph.list_page_reach(graph, page_module, PLT.start(), module_info_plt, opts)

          {page_module, reach}
        end)

      result = list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas, opts)

      assert result == expected

      # A closed gate leaves out the reflection functions a page lists without one.
      ungated_result = list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)
      list_mfas = fn reach_by_page -> Enum.map(reach_by_page, &elem(&1, 1).mfas) end

      assert list_mfas.(result) != list_mfas.(ungated_result)
    end

    test "asks the call graph for its graph once and releases it", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules
    } do
      %CallGraph{pid: pid} = call_graph_without_runtime_mfas

      count_shared_graphs = fn ->
        Enum.count(:persistent_term.get(), &match?({{CallGraph, _ref}, _graph}, &1))
      end

      shared_graphs_before = count_shared_graphs.()

      # Only the call graph's own process is traced, for the messages it receives.
      :erlang.trace(pid, true, [:receive])

      try do
        list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)
      after
        :erlang.trace(pid, false, [:receive])
      end

      ref = :erlang.trace_delivered(pid)
      assert_receive {:trace_delivered, ^pid, ^ref}

      {:messages, messages} = Process.info(self(), :messages)

      graph_requests =
        Enum.count(
          messages,
          &match?({:trace, ^pid, :receive, {:"$gen_call", _from, {:get, _fun}}}, &1)
        )

      assert length(page_modules) > 1
      assert graph_requests == 1
      assert count_shared_graphs.() == shared_graphs_before
    end

    # The analyses PLT is linked to the caller while it runs, so a PLT left running would stay
    # among the caller's links.
    test "stops the analyses PLT it starts", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules
    } do
      {:links, links_before} = Process.info(self(), :links)

      list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)

      {:links, links_after} = Process.info(self(), :links)

      assert MapSet.new(links_after) == MapSet.new(links_before)
    end

    test "lists nothing and reads no graph for no pages", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas
    } do
      count =
        count_calls({CallGraph, :with_shared_graph, 2}, fn ->
          assert list_bundle_reach_by_page([], call_graph_without_runtime_mfas) == []
        end)

      assert count == 0
    end
  end

  describe "list_bundle_reach_by_page/5" do
    test "lists what each page reaches through the graph reader", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      module_info_plt: module_info_plt,
      page_modules: page_modules
    } do
      result =
        CallGraph.with_shared_graph(call_graph_without_runtime_mfas, fn read_graph ->
          list_bundle_reach_by_page(page_modules, read_graph, PLT.start(), module_info_plt)
        end)

      assert Enum.all?(result, fn {_page_module, reach} -> reach.mfas != [] end)
      assert result == list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas)
    end

    test "keeps the analyses it computes in the given PLT", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      module_info_plt: module_info_plt,
      page_modules: page_modules
    } do
      analyses = PLT.start()

      CallGraph.with_shared_graph(call_graph_without_runtime_mfas, fn read_graph ->
        list_bundle_reach_by_page(page_modules, read_graph, analyses, module_info_plt)
      end)

      assert Enum.all?(page_modules, &match?({:ok, _analysis}, PLT.get(analyses, &1)))
    end

    test "passes the opts on to the listing of each page", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      module_info_plt: module_info_plt,
      page_modules: page_modules
    } do
      opts = [
        gate: %{
          ir_plt: PLT.start(),
          pausable_execution?: false,
          runtime: %{
            exposed: %{},
            indirect_calls: [],
            open: MapSet.new(),
            page_callers: %{}
          }
        }
      ]

      result =
        CallGraph.with_shared_graph(call_graph_without_runtime_mfas, fn read_graph ->
          list_bundle_reach_by_page(page_modules, read_graph, PLT.start(), module_info_plt, opts)
        end)

      assert result ==
               list_bundle_reach_by_page(page_modules, call_graph_without_runtime_mfas, opts)
    end

    test "reads the analyses from the PLT", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      module_info_plt: module_info_plt,
      page_modules: page_modules
    } do
      analyses_items =
        call_graph_without_runtime_mfas
        |> CallGraph.get_graph()
        |> CallGraph.server_callback_analysis_by_templatable(
          page_modules ++ Reflection.list_components(),
          module_info_plt
        )
        |> Map.to_list()

      analyses = PLT.start(items: analyses_items)
      mfa = {CallGraph, :server_callback_analysis_by_templatable, 3}

      count =
        count_calls(mfa, fn ->
          CallGraph.with_shared_graph(call_graph_without_runtime_mfas, fn read_graph ->
            list_bundle_reach_by_page(page_modules, read_graph, analyses, module_info_plt)
          end)
        end)

      assert count == 0
    end
  end

  describe "list_component_usages/1" do
    test "collects plain and nested usages, in template order" do
      usages =
        Module28
        |> IR.for_module()
        |> list_component_usages()

      assert usages == [
               {Module27, [{"a", {:ok, "1"}}, {"b", :unknown}], false},
               {Module27, [{"a", {:ok, "2"}}], false},
               {Module27, [{"b", {:ok, "3"}}], false}
             ]
    end

    test "reports the value of a prop written as a literal expression" do
      usages =
        Module38
        |> IR.for_module()
        |> list_component_usages()

      assert usages == [
               {Module37, [{"size", {:ok, :small}}, {"label", {:ok, "abc"}}, {"free", :unknown}],
                false}
             ]
    end

    test "flags a usage carrying a spread" do
      usages =
        Module29
        |> IR.for_module()
        |> list_component_usages()

      assert usages == [
               {Module27, [{"a", {:ok, "1"}}], true}
             ]
    end

    test "skips dynamic tags" do
      usages =
        Module30
        |> IR.for_module()
        |> list_component_usages()

      assert usages == []
    end

    test "returns an empty list for a module without component usages" do
      usages =
        Module27
        |> IR.for_module()
        |> list_component_usages()

      assert usages == []
    end
  end

  describe "list_regex_scripts/2" do
    setup do
      [
        pattern_makers: %{
          regex_compiler: MapSet.new([{Module22, :my_fun, 0}]),
          regex_engine: MapSet.new([{Module1, :my_fun, 0}, {Module22, :my_fun, 0}])
        }
      ]
    end

    test "lists the engine when one of the MFAs makes a pattern", %{
      pattern_makers: pattern_makers
    } do
      mfas = [{Module1, :my_fun, 0}, {Module18, :my_fun, 0}]

      assert list_regex_scripts(mfas, pattern_makers) == [:regex_engine]
    end

    test "lists the compiler and the engine when one of the MFAs compiles a string", %{
      pattern_makers: pattern_makers
    } do
      mfas = [{Module18, :my_fun, 0}, {Module22, :my_fun, 0}]

      assert list_regex_scripts(mfas, pattern_makers) == [:regex_compiler, :regex_engine]
    end

    test "lists none when none of the MFAs makes a pattern", %{pattern_makers: pattern_makers} do
      assert list_regex_scripts([{Module18, :my_fun, 0}], pattern_makers) == []
      assert list_regex_scripts([], pattern_makers) == []
    end
  end

  describe "list_runtime_body_atoms/3" do
    setup do
      dir = Path.join([@tmp_dir, "tests", "compiler", "list_runtime_body_atoms_3"])
      clean_dir(dir)

      write_file = fn path, js ->
        file_path = Path.join(dir, path)

        file_path
        |> Path.dirname()
        |> File.mkdir_p!()

        File.write!(file_path, js)

        file_path
      end

      entry_file_path =
        write_file.("runtime.entry.js", ~s/Type.atom("in_entry"); Type.atom("shared");/)

      error_entry_file_path =
        write_file.("runtime-errors.entry.js", ~s/Type.atom("in_error_entry");/)

      write_file.("js/a.mjs", ~s/Type.atom("shared"); Type.atom("in_file");/)

      [
        entry_file_path: entry_file_path,
        error_entry_file_path: error_entry_file_path,
        js_dir: Path.join(dir, "js"),
        write_file: write_file
      ]
    end

    test "lists the atoms of the entry files and of the JS files, each once and in order", %{
      entry_file_path: entry_file_path,
      error_entry_file_path: error_entry_file_path,
      js_dir: js_dir,
      write_file: write_file
    } do
      write_file.("js/nested/b.mjs", ~s/Type.atom("in_nested");/)

      assert list_runtime_body_atoms(entry_file_path, error_entry_file_path, js_dir) ==
               ["in_entry", "in_error_entry", "in_file", "in_nested", "shared"]
    end

    # A constant is made when its script runs, which the runtime's does on every page, while the error
    # bundle's waits for the first error.
    test "lists the atoms of the constants in the error bundle's entry file alone", %{
      js_dir: js_dir,
      write_file: write_file
    } do
      js = fn atom -> ~s/const c0 = Type.atom("#{atom}");\n/ end

      entry_file_path = write_file.("runtime.entry.js", js.("in_constant"))
      error_entry_file_path = write_file.("runtime-errors.entry.js", js.("in_error_constant"))

      assert list_runtime_body_atoms(entry_file_path, error_entry_file_path, js_dir) ==
               ["in_error_constant", "in_file", "shared"]
    end

    test "lists the modules that Hologram's own JS names in its helpers' calls", %{
      entry_file_path: entry_file_path,
      error_entry_file_path: error_entry_file_path
    } do
      names = list_runtime_body_atoms(entry_file_path, error_entry_file_path, @js_dir)

      for name <- [
            "Elixir.ArgumentError",
            "Elixir.Enum",
            "Elixir.Hologram.File",
            "Elixir.Hologram.Query",
            "Elixir.Hologram.Template.TrustedHTML"
          ] do
        assert name in names
      end
    end

    test "leaves out the ports and the files that aren't JS", %{
      entry_file_path: entry_file_path,
      error_entry_file_path: error_entry_file_path,
      js_dir: js_dir,
      write_file: write_file
    } do
      write_file.("js/erlang/lists.mjs", ~s/Type.atom("in_port");/)
      write_file.("js/notes.md", ~s/Type.atom("in_notes");/)

      assert list_runtime_body_atoms(entry_file_path, error_entry_file_path, js_dir) == [
               "in_entry",
               "in_error_entry",
               "in_file",
               "shared"
             ]
    end

    test "finds the JS files in a dir with glob characters in its path", %{
      entry_file_path: entry_file_path,
      error_entry_file_path: error_entry_file_path,
      write_file: write_file
    } do
      js_file_path = write_file.("[work]/js/a.mjs", ~s/Type.atom("in_work");/)

      assert list_runtime_body_atoms(
               entry_file_path,
               error_entry_file_path,
               Path.dirname(js_file_path)
             ) ==
               ["in_entry", "in_error_entry", "in_work", "shared"]
    end

    # Windows needs a privilege to make symlinks.
    @tag :skip_on_windows
    test "skips the dangling link an editor leaves next to an open file", %{
      entry_file_path: entry_file_path,
      error_entry_file_path: error_entry_file_path,
      js_dir: js_dir
    } do
      File.ln_s!("user@host.123", Path.join(js_dir, ".#a.mjs"))

      assert list_runtime_body_atoms(entry_file_path, error_entry_file_path, js_dir) == [
               "in_entry",
               "in_error_entry",
               "in_file",
               "shared"
             ]
    end
  end

  describe "list_runtime_ported_function_names/2" do
    test "names the functions the runtime defines, sorted" do
      ported_mfas = [
        {String, :trim, 1},
        {FunctionClauseError, :message, 1},
        {Hologram.DB, :create, 1},
        {Kernel, :inspect, 2}
      ]

      assert list_runtime_ported_function_names([], ported_mfas) == [
               "Kernel.inspect/2",
               "String.trim/1"
             ]
    end

    test "names the functions of a given subsystem" do
      ported_mfas = [{String, :trim, 1}, {Hologram.DB, :create, 1}]

      assert list_runtime_ported_function_names([:data_layer], ported_mfas) == [
               "Hologram.DB.create/1",
               "String.trim/1"
             ]
    end

    # The tab looks for the names among its entries.
    test "names each function as the entry the runtime gets for it does" do
      ported_mfas = CallGraph.manually_ported_elixir_mfas()
      subsystem = Keyword.fetch!(optional_runtime_subsystems(), :data_layer)

      %{entries: entries} =
        [subsystem]
        |> list_runtime_ported_mfas(ported_mfas)
        |> render_ported_functions(@js_dir)

      entry_names =
        for [_entry, module, key] <- Regex.scan(~r/\["([^"]+)",\s*"([^"]+)",/, entries) do
          "#{module}.#{key}"
        end

      assert Enum.sort(entry_names) ==
               list_runtime_ported_function_names([:data_layer], ported_mfas)
    end
  end

  describe "list_runtime_ported_mfas/2" do
    test "leaves out the error bundle's functions and the ones of a subsystem that isn't given" do
      result = list_runtime_ported_mfas([])

      assert {String, :replace, 3} in result
      assert result -- CallGraph.manually_ported_elixir_mfas() == []

      refute {FunctionClauseError, :message, 1} in result
      refute {Hologram.DB, :create, 1} in result
    end

    test "has the functions of a given subsystem" do
      subsystem = Keyword.fetch!(optional_runtime_subsystems(), :data_layer)

      result = list_runtime_ported_mfas([subsystem])
      added_mfas = result -- list_runtime_ported_mfas([])

      expected_mfas =
        Enum.filter(CallGraph.manually_ported_elixir_mfas(), fn {module, _function, _arity} ->
          module in subsystem.ported_modules
        end)

      assert Enum.sort(added_mfas) == Enum.sort(expected_mfas)
      assert {Hologram.DB, :create, 1} in added_mfas

      refute {FunctionClauseError, :message, 1} in result
    end

    test "has only the given functions, without the ones that don't go in the runtime" do
      ported_mfas = [
        {FunctionClauseError, :message, 1},
        {Hologram.DB, :create, 1},
        {String, :trim, 1}
      ]

      assert list_runtime_ported_mfas([], ported_mfas) == [{String, :trim, 1}]
    end
  end

  describe "list_shared_regex_scripts/3" do
    defmodule ServerOnlyFormatEntity do
      use Hologram.Entity

      attribute :token, :string, format: ~r/^[a-z]+$/, server_only: true

      allow :read
    end

    setup do
      [
        pattern_makers: %{
          regex_compiler: MapSet.new([{Module22, :my_fun, 0}]),
          regex_engine: MapSet.new([{Module1, :my_fun, 0}, {Module22, :my_fun, 0}])
        }
      ]
    end

    test "lists what the runtime's code needs", %{pattern_makers: pattern_makers} do
      assert list_shared_regex_scripts([{Module1, :my_fun, 0}], pattern_makers, []) == [
               :regex_engine
             ]

      assert list_shared_regex_scripts([{Module22, :my_fun, 0}], pattern_makers, []) == [
               :regex_compiler,
               :regex_engine
             ]
    end

    test "lists the engine once when the runtime's code and a format need it", %{
      pattern_makers: pattern_makers
    } do
      assert list_shared_regex_scripts([{Module22, :my_fun, 0}], pattern_makers, [Entity47]) == [
               :regex_compiler,
               :regex_engine
             ]
    end

    test "lists only the engine when the client's data model holds a format", %{
      pattern_makers: pattern_makers
    } do
      assert list_shared_regex_scripts([{Module18, :my_fun, 0}], pattern_makers, [
               Entity1,
               Entity47
             ]) == [:regex_engine]
    end

    test "lists none when only a server-only attribute has a format", %{
      pattern_makers: pattern_makers
    } do
      assert list_shared_regex_scripts([], pattern_makers, [ServerOnlyFormatEntity]) == []
    end

    test "lists none with neither", %{pattern_makers: pattern_makers} do
      assert list_shared_regex_scripts([{Module18, :my_fun, 0}], pattern_makers, [Entity1]) == []
    end

    # The client never asks for the engine when new rules bring it a format (see render_rules/1), and
    # its format check raises without one, so every page must load the engine whenever the rendered
    # entries hold a format.
    test "lists the engine when the rendered rules hold a format, and none when they leave it out",
         %{
           pattern_makers: pattern_makers
         } do
      client_entry = decoded_rules([Entity47])[inspect(Entity47)]
      server_only_entry = decoded_rules([ServerOnlyFormatEntity])[inspect(ServerOnlyFormatEntity)]

      assert %{"format" => %{"source" => _source}} = client_entry["constraints"]["email"]
      assert list_shared_regex_scripts([], pattern_makers, [Entity47]) == [:regex_engine]

      assert server_only_entry["policy"]
      refute inspect(server_only_entry) =~ "format"
      assert list_shared_regex_scripts([], pattern_makers, [ServerOnlyFormatEntity]) == []
    end
  end

  describe "list_template_refs/1" do
    test "a ref in text form, in braces, as a tuple in its own braces and on a dynamic tag, and none for a ref an expression names" do
      refs =
        Module41
        |> IR.for_module()
        |> list_template_refs()

      assert refs ==
               {:seq,
                [
                  {:ref, :search, 0},
                  {:ref, :message, 1},
                  {:ref, :comment, 1},
                  {:ref, :label, 0}
                ]}
    end

    test "none for a ref whose literal part can't be in an identifier" do
      refs =
        Module47
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:seq, []}
    end

    test "the branches of an if block are alternatives" do
      refs =
        Module42
        |> IR.for_module()
        |> list_template_refs()

      assert refs ==
               {:seq,
                [
                  {:alt, [{:ref, :toggle, 0}, {:ref, :toggle, 0}]},
                  {:alt, [{:ref, :hint, 0}]}
                ]}
    end

    test "the clauses of a cond are alternatives" do
      refs =
        Module46
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:alt, [{:ref, :wide, 0}, {:ref, :tall, 0}, {:ref, :narrow, 0}]}
    end

    test "the body of a for block repeats" do
      refs =
        Module43
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:loop, {:ref, :item, 1}}
    end

    test "a component is followed by the slot content the template gives it" do
      refs =
        Module44
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:seq, [{:component, Module45}, {:ref, :inside, 0}]}
    end

    test "a component's template declares the refs of its own elements" do
      refs =
        Module45
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:ref, :box, 0}
    end

    test "a template without refs or components" do
      refs =
        Module27
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:seq, []}
    end

    test "a module without a template" do
      refs =
        Module1
        |> IR.for_module()
        |> list_template_refs()

      assert refs == {:seq, []}
    end
  end

  test "list_template_refs_by_module/2" do
    ir_plt =
      PLT.start(
        items: [
          {Module43, IR.for_module(Module43)},
          {Module45, IR.for_module(Module45)}
        ]
      )

    assert list_template_refs_by_module([Module43, Module45, Module27], ir_plt) == %{
             Module27 => {:seq, []},
             Module43 => {:loop, {:ref, :item, 1}},
             Module45 => {:ref, :box, 0}
           }

    PLT.stop(ir_plt)
  end

  test "list_components/1" do
    info = fn page?, component? ->
      %{digest: 1, mtime: 1, size: 1, page?: page?, component?: component?}
    end

    plt =
      PLT.start()
      |> PLT.put(Module3, info.(false, true))
      |> PLT.put(Module1, info.(false, false))
      |> PLT.put(Module2, info.(true, false))
      |> PLT.put(Module11, info.(false, true))

    assert list_components(plt) == [Module11, Module3]
    assert count_calls({PLT, :get_all, 1}, fn -> list_components(plt) end) == 0
  end

  describe "list_erlang_digests/1" do
    test "gives what the digest is worked out again from in each entry" do
      entry_1 = %{
        beam_md5: "my_beam_md5",
        beam_stamp: {1, 2, 3, 4},
        digest: "my_digest",
        named_types: [Module1]
      }

      entry_2 = %{beam_md5: nil, beam_stamp: nil, digest: {:missing, []}, named_types: []}

      plt =
        PLT.start(items: [module_1: Map.put(entry_1, :records?, false), module_2: entry_2])

      assert list_erlang_digests(plt) == %{module_1: entry_1, module_2: entry_2}
    end
  end

  describe "list_file_system_types/1" do
    test "lists every type and exception callback of each signature whose chunk uses the file system" do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Date, Version]) => [{Module18, :my_fun, 0}, {:file, :read_file, 1}],
        MapSet.new([Time, Version]) => [{:file, :set_cwd, 1}],
        MapSet.new([DateTime]) => [{:file, :altname, 1}],
        MapSet.new([:file_system]) => [],
        MapSet.new([{:blame, KeyError}]) => [{:file, :list_dir, 1}],
        MapSet.new([{:exception, KeyError}]) => [{Module18, :my_fun, 0}]
      }

      assert list_file_system_types(mfas_by_signature) ==
               [Date, Time, Version, {:blame, KeyError}]
    end

    test "lists none when no chunk uses the file system" do
      assert list_file_system_types(%{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}) == []
    end
  end

  describe "list_error_stubs/3" do
    setup do
      # The stubs of the given functions by module, without the ones every build has.
      stubs = fn mfas, mfa_sets ->
        modules =
          mfas
          |> Enum.map(&elem(&1, 0))
          |> Enum.uniq()

        mfas
        |> list_error_stubs(mfa_sets,
          erlang_info_plt: erlang_info_plt(modules),
          js_dir: @js_dir
        )
        |> Kernel.--(
          list_error_stubs([], @mfa_sets, erlang_info_plt: PLT.start(), js_dir: @js_dir)
        )
      end

      [stubs: stubs]
    end

    test "lists the hand ports that the bundle always has" do
      stubs = list_error_stubs([], @mfa_sets, erlang_info_plt: PLT.start(), js_dir: @js_dir)

      defined =
        Enum.group_by(
          CallGraph.error_manually_ported_elixir_mfas(),
          fn {module, _function, _arity} -> Atom.to_string(module) end,
          fn {_module, function, arity} -> "#{function}/#{arity}" end
        )

      assert Map.new(stubs) == defined
    end

    test "adds a module's functions to its hand ports" do
      opts = [erlang_info_plt: erlang_info_plt([FunctionClauseError]), js_dir: @js_dir]
      stubs = list_error_stubs([{FunctionClauseError, :exception, 1}], @mfa_sets, opts)

      assert {"Elixir.FunctionClauseError", ["blame/2", "exception/1", "message/1"]} in stubs
    end

    test "lists the exported functions of compiled modules only", %{stubs: stubs} do
      mfas = [{Enum, :map, 2}, {:lists, :foldl, 3}, {:lists, :foldl_1, 3}]

      assert stubs.(mfas, @mfa_sets) == [{"Elixir.Enum", ["map/2"]}, {"lists", ["foldl/3"]}]
    end

    test "lists the hand ports of Erlang functions, but no function with no JS", %{stubs: stubs} do
      mfas = [{:erlang, :+, 2}, {:erlang, :my_missing_fun, 0}]

      assert stubs.(mfas, @mfa_sets) == [{"erlang", ["+/2"]}]
    end

    test "lists the waiting copies of Erlang functions only", %{stubs: stubs} do
      mfas = [{Enum, :map, 2}, {:erlang, :apply, 2}, {:lists, :map, 2}]
      mfa_sets = %{@mfa_sets | copy_mfas: MapSet.new([{Enum, :map, 2}, {:lists, :map, 2}])}

      assert stubs.(mfas, mfa_sets) == [
               {"Elixir.Enum", ["map/2"]},
               {"erlang", ["apply/2", "apply@async/2"]},
               {"lists", ["map/2", "map@async/2"]}
             ]
    end
  end

  describe "list_ir_modules/2" do
    setup do
      [module_info_plt: small_module_info_plt()]
    end

    test "lists the modules of the MFAs once", %{module_info_plt: module_info_plt} do
      mfas = [
        {Module1, :fun_1, 0},
        {Module1, :fun_2, 0},
        {Module1, :fun_3, 0},
        {Module2, :fun_1, 0},
        {Module2, :fun_2, 1}
      ]

      modules = list_ir_modules(mfas, module_info_plt)

      assert Enum.count(modules, &(&1 == Module1)) == 1
      assert Enum.count(modules, &(&1 == Module2)) == 1
      refute Module3 in modules
    end

    test "lists the modules of the manually ported MFAs", %{module_info_plt: module_info_plt} do
      assert list_ir_modules([], module_info_plt) == [Hologram.JS]
    end

    test "lists String.Unicode, whose clause heads aren't rendered, only for its own MFAs", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, String.Unicode, %{})

      assert list_ir_modules([], module_info_plt) == [Hologram.JS]
      assert String.Unicode in list_ir_modules([{String.Unicode, :version, 0}], module_info_plt)
    end

    test "leaves out modules the module info PLT doesn't hold", %{
      module_info_plt: module_info_plt
    } do
      mfas = [{Module1, :fun_1, 0}, {:lists, :map, 2}, {Module4, :fun_1, 0}]

      modules = list_ir_modules(mfas, module_info_plt)

      assert Enum.sort(modules) == Enum.sort([Module1, Hologram.JS])
    end
  end

  describe "list_js_import_modules/3" do
    test "returns the modules that declare JS imports", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [{Module12, :func, 0}, {Enum, :map, 2}, {Module14, :func, 0}]

      assert list_js_import_modules(mfas, ir_plt, module_info_plt) == [Module12, Module14]
    end

    test "filters out Erlang modules, modules without JS imports and duplicates", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      mfas = [
        {:erlang, :+, 2},
        {Enum, :map, 2},
        {Module13, :func, 0},
        {Module12, :func, 0},
        {Module12, :func_2, 0}
      ]

      assert list_js_import_modules(mfas, ir_plt, module_info_plt) == [Module12]
    end

    test "a module the module info PLT marks as having no imports is not asked", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      {:ok, info} = PLT.get(module_info_plt, Module12)
      module_info_plt = PLT.clone(module_info_plt)
      PLT.put(module_info_plt, Module12, %{info | js_imports?: false})

      assert list_js_import_modules([{Module12, :func, 0}], ir_plt, module_info_plt) == []
    end

    test "a nil module info PLT asks every module", %{ir_plt: ir_plt} do
      assert list_js_import_modules([{Module12, :func, 0}], ir_plt, nil) == [Module12]
    end
  end

  describe "list_kept_modules/3" do
    setup do
      [module_info_plt: small_module_info_plt()]
    end

    test "lists the modules of the runtime MFAs", %{module_info_plt: module_info_plt} do
      modules = list_kept_modules([{Module1, :fun_1, 0}], [], module_info_plt)

      assert Enum.sort(modules) == Enum.sort([Module1, Hologram.JS])
    end

    test "lists the modules of the manually ported MFAs", %{module_info_plt: module_info_plt} do
      assert list_kept_modules([], [], module_info_plt) == [Hologram.JS]
    end

    test "lists the modules the pages reach", %{module_info_plt: module_info_plt} do
      modules_by_page = [
        {Module11, MapSet.new([Module1, Module2])},
        {Module12, MapSet.new([Module2, Module3])}
      ]

      modules = list_kept_modules([], modules_by_page, module_info_plt)

      assert Enum.sort(modules) == Enum.sort([Hologram.JS, Module1, Module2, Module3])
    end

    test "leaves out modules the module info PLT doesn't hold", %{
      module_info_plt: module_info_plt
    } do
      modules_by_page = [{Module11, MapSet.new([Module1, Module4, :lists])}]

      modules = list_kept_modules([], modules_by_page, module_info_plt)

      assert Enum.sort(modules) == Enum.sort([Hologram.JS, Module1])
    end

    test "lists each module once", %{module_info_plt: module_info_plt} do
      modules_by_page = [{Module11, MapSet.new([Module1])}]

      modules = list_kept_modules([{Module1, :fun_1, 0}], modules_by_page, module_info_plt)

      assert Enum.sort(modules) == Enum.sort([Hologram.JS, Module1])
    end
  end

  describe "list_pattern_making_types/2" do
    setup do
      [
        pattern_makers: %{
          regex_compiler: MapSet.new([{Module22, :my_fun, 0}]),
          regex_engine: MapSet.new([{Module1, :my_fun, 0}, {Module22, :my_fun, 0}])
        }
      ]
    end

    test "gives every type of each signature the scripts its chunks need", %{
      pattern_makers: pattern_makers
    } do
      mfas_by_signature = %{
        MapSet.new([Date]) => [{Module18, :my_fun, 0}],
        MapSet.new([Date, Version]) => [{Module1, :my_fun, 0}, {Module18, :my_fun, 0}],
        MapSet.new([Time, Version]) => [{Module22, :my_fun, 0}],
        MapSet.new([:regex_compiler]) => [],
        MapSet.new([:regex_engine]) => []
      }

      assert list_pattern_making_types(mfas_by_signature, pattern_makers) == %{
               Date => [:regex_engine],
               Time => [:regex_compiler, :regex_engine],
               Version => [:regex_compiler, :regex_engine]
             }
    end

    test "gives an exception callback the scripts its chunk needs", %{
      pattern_makers: pattern_makers
    } do
      mfas_by_signature = %{
        MapSet.new([{:blame, KeyError}]) => [{Module18, :my_fun, 0}],
        MapSet.new([{:exception, KeyError}]) => [{Module1, :my_fun, 0}]
      }

      assert list_pattern_making_types(mfas_by_signature, pattern_makers) == %{
               {:exception, KeyError} => [:regex_engine]
             }
    end

    test "gives none when no chunk holds a pattern maker", %{pattern_makers: pattern_makers} do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}

      assert list_pattern_making_types(mfas_by_signature, pattern_makers) == %{}
    end
  end

  describe "list_query_shapes/3" do
    setup do
      filter_a = {:filter, [[a: {:==, %Placeholder{name: :a}}]]}

      [
        module_6_shapes: [{Entity2, [filter_a, sort: [:b], take: [5]]}],
        module_7_shapes: [
          {Entity2, [filter: [[a: {:==, true}]], count: []]},
          {Entity2, [filter: [[b: {:==, %Placeholder{name: :b}}]], one: []]}
        ]
      ]
    end

    test "returns the shapes of the queries each module writes, server code included, building the IR it needs",
         %{module_6_shapes: module_6_shapes, module_7_shapes: module_7_shapes} do
      module_info_plt = stage_callers_plt([QueryChainsModule6, QueryChainsModule7])
      ir_plt = PLT.start()

      assert list_query_shapes(module_info_plt, ir_plt) == %{
               QueryChainsModule6 => module_6_shapes,
               QueryChainsModule7 => module_7_shapes
             }

      assert PLT.member?(ir_plt, QueryChainsModule6)
      assert PLT.member?(ir_plt, QueryChainsModule7)
    end

    test "returns the shapes of the given modules only", %{module_6_shapes: module_6_shapes} do
      module_info_plt = stage_callers_plt([QueryChainsModule6, QueryChainsModule7])
      ir_plt = PLT.start()

      # The module info PLT doesn't hold Module1.
      modules = [QueryChainsModule6, Module1]

      assert list_query_shapes(module_info_plt, ir_plt, modules) == %{
               QueryChainsModule6 => module_6_shapes
             }

      refute PLT.member?(ir_plt, QueryChainsModule7)
    end

    test "returns nothing for no given modules" do
      module_info_plt = stage_callers_plt([QueryChainsModule6])

      assert list_query_shapes(module_info_plt, PLT.start(), []) == %{}
    end

    test "reads no module that calls no query stage" do
      module_info_plt =
        PLT.start()
        |> PLT.put(QueryChainsModule6, %{digest: 1, query_stages?: false})
        |> PLT.put(QueryChainsModule7, %{digest: 2})

      ir_plt = PLT.start()

      assert list_query_shapes(module_info_plt, ir_plt) == %{}
      assert PLT.get_all(ir_plt) == %{}
    end

    test "leaves out a module writing no query in one piece" do
      module_info_plt = stage_callers_plt([QueryChainsModule8])

      assert list_query_shapes(module_info_plt, PLT.start()) == %{}
    end

    test "returns the shapes of the queries the bodies of macros build, public and private" do
      module_info_plt = stage_callers_plt([QueryChainsModule12])

      %{QueryChainsModule12 => shapes} = list_query_shapes(module_info_plt, PLT.start())

      assert {Entity2, [sort: [:b], take: [5]]} in shapes
      assert {Entity2, [filter: [[a: {:==, true}]], count: []]} in shapes
    end

    test "returns the shape of a query in a macro's quote for the module it lands in only" do
      module_info_plt = stage_callers_plt([QueryChainsModule13, QueryChainsModule14])

      assert list_query_shapes(module_info_plt, PLT.start()) == %{
               QueryChainsModule14 => [{Entity2, [filter: [[b: {:==, 1}]], take: [3]]}]
             }
    end

    test "leaves out a macro whose body can't be read" do
      module_info_plt = stage_callers_plt([QueryChainsModule15])

      assert list_query_shapes(module_info_plt, PLT.start()) == %{
               QueryChainsModule15 => [{Entity2, [take: [1]]}]
             }
    end

    test "keeps macros out of the IR PLT" do
      ir_plt = PLT.start()

      [QueryChainsModule12]
      |> stage_callers_plt()
      |> list_query_shapes(ir_plt)

      assert PLT.get!(ir_plt, QueryChainsModule12) == IR.for_module(QueryChainsModule12)
    end

    test "passes over a module with no beam" do
      module_info_plt = stage_callers_plt([QueryChainsModule6, :module_with_no_beam])

      assert %{QueryChainsModule6 => _shapes} =
               shapes = list_query_shapes(module_info_plt, PLT.start())

      assert map_size(shapes) == 1
    end
  end

  describe "list_reach_by_page/3" do
    test "lists the MFAs each page reaches and the struct types it names", %{
      call_graph: call_graph
    } do
      [{PageModule13, reach}] = list_reach_by_page([PageModule13], call_graph)

      assert {PageModule13, :action, 3} in reach.mfas
      refute {Entity4, :__struct__, 0} in reach.mfas
      assert Entity4 in reach.types
      refute Map.has_key?(reach, :impl_mfas)
    end

    test "lists what a page reaches through the implementations it can dispatch to when asked", %{
      call_graph: call_graph
    } do
      split_graph =
        call_graph
        |> CallGraph.clone()
        |> CallGraph.remove_manually_ported_mfas()

      [{ImplPage1, reach}] = list_reach_by_page([ImplPage1], split_graph, impls?: true)

      assert {Module.safe_concat(ImplProtocol, ImplStruct1), :run, 1} in reach.impl_mfas
    end

    test "lists every given page", %{call_graph: call_graph} do
      pages = Reflection.list_pages()

      listed_pages =
        pages
        |> list_reach_by_page(call_graph)
        |> Enum.map(fn {page, _reach} -> page end)

      assert listed_pages == pages
    end

    test "reads no graph for no page" do
      assert list_reach_by_page([], nil) == []
    end
  end

  describe "list_page_copy_mfas/3" do
    setup :setup_waiting_graph

    test "a page with no waiting function holds no copy", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      mfas = [{Module2, :helper, 1}, {Module3, :mapper, 2}, {Module5, :helper, 1}]

      assert list_page_copy_mfas(mfas, mfa_sets, waiting_graph) == MapSet.new()
    end

    test "a page holds the copies its own waiting code reaches", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      mfas = [{Module1, :action, 3}, {Module2, :helper, 1}, {Module3, :mapper, 2}]

      assert list_page_copy_mfas(mfas, mfa_sets, waiting_graph) ==
               MapSet.new([{Module2, :helper, 1}, {Module3, :mapper, 2}])
    end

    test "a page holds no copy of a function it reaches that its waiting code doesn't", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      mfas = [{Module1, :action, 3}, {Module2, :helper, 1}, {Module5, :helper, 1}]

      assert list_page_copy_mfas(mfas, mfa_sets, waiting_graph) ==
               MapSet.new([{Module2, :helper, 1}])
    end

    test "its waiting code reaches copies through functions outside the page, like the runtime's",
         %{
           mfa_sets: mfa_sets,
           waiting_graph: waiting_graph
         } do
      mfas = [{Module1, :action, 3}, {Module3, :mapper, 2}]

      assert list_page_copy_mfas(mfas, mfa_sets, waiting_graph) ==
               MapSet.new([{Module3, :mapper, 2}])
    end

    test "a page holds the copy of a function of its modules that another bundle owns", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      mfas = [{Module1, :action, 3}, {Module2, :other, 0}]

      assert list_page_copy_mfas(mfas, mfa_sets, waiting_graph) ==
               MapSet.new([{Module2, :helper, 1}])
    end
  end

  describe "list_page_links/2" do
    test "a page links to the pages whose modules it reaches" do
      modules_by_page = [{Module1, MapSet.new([Module1, Module2, Module3])}]

      assert list_page_links(modules_by_page, [Module1, Module2, Module3]) == %{
               Module1 => MapSet.new([Module2, Module3]),
               Module2 => MapSet.new(),
               Module3 => MapSet.new()
             }
    end

    test "a page does not link to itself" do
      modules_by_page = [{Module1, MapSet.new([Module1])}]

      assert list_page_links(modules_by_page, [Module1]) == %{Module1 => MapSet.new()}
    end

    test "a reached module that is not a page is not a link" do
      modules_by_page = [{Module1, MapSet.new([Module2])}]

      assert list_page_links(modules_by_page, [Module1]) == %{Module1 => MapSet.new()}
    end

    test "a page with no modules links to no page" do
      assert list_page_links([{Module1, MapSet.new()}], [Module1, Module2]) == %{
               Module1 => MapSet.new(),
               Module2 => MapSet.new()
             }
    end

    test "a page whose modules are not given links to no page" do
      assert list_page_links([], [Module1]) == %{Module1 => MapSet.new()}
    end

    test "every given page gets an entry" do
      modules_by_page = [{Module1, MapSet.new([Module2])}]

      assert list_page_links(modules_by_page, [Module1, Module2]) == %{
               Module1 => MapSet.new([Module2]),
               Module2 => MapSet.new()
             }
    end
  end

  describe "list_reached_copy_mfas/4" do
    setup :setup_waiting_graph

    test "lists the copies of the modules' functions the waiting functions reach only", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      modules = MapSet.new([Module1, Module2, Module3, Module5])

      assert list_reached_copy_mfas([{Module1, :action, 3}], modules, mfa_sets, waiting_graph) ==
               MapSet.new([{Module2, :helper, 1}, {Module3, :mapper, 2}])
    end

    test "leaves out the copies of other modules' functions, but walks through them", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      modules = MapSet.new([Module1, Module3])

      assert list_reached_copy_mfas([{Module1, :action, 3}], modules, mfa_sets, waiting_graph) ==
               MapSet.new([{Module3, :mapper, 2}])
    end

    test "lists nothing without waiting functions", %{
      mfa_sets: mfa_sets,
      waiting_graph: waiting_graph
    } do
      modules = MapSet.new([Module1, Module2, Module3])

      assert list_reached_copy_mfas([], modules, mfa_sets, waiting_graph) == MapSet.new()
    end
  end

  test "list_pages/1" do
    info = fn page?, component? ->
      %{digest: 1, mtime: 1, size: 1, page?: page?, component?: component?}
    end

    plt =
      PLT.start()
      |> PLT.put(Module3, info.(false, true))
      |> PLT.put(Module1, info.(false, false))
      |> PLT.put(Module2, info.(true, false))
      |> PLT.put(Module11, info.(true, false))

    assert list_pages(plt) == [Module11, Module2]
    assert count_calls({PLT, :get_all, 1}, fn -> list_pages(plt) end) == 0
  end

  describe "list_templatables_to_validate/3" do
    setup do
      [
        empty_diff: %{added_modules: [], edited_modules: [], removed_modules: []},
        template_modules: %{
          page_1: MapSet.new([:component_1]),
          page_2: MapSet.new([:component_2]),
          component_1: MapSet.new(),
          component_2: MapSet.new()
        },
        templatable_modules: [:component_1, :component_2, :page_1, :page_2]
      ]
    end

    test "lists every templatable when no validation is kept", %{
      empty_diff: diff,
      templatable_modules: templatable_modules
    } do
      assert list_templatables_to_validate(templatable_modules, diff, nil) == templatable_modules
    end

    test "lists none with no change", context do
      assert list_templatables_to_validate(
               context.templatable_modules,
               context.empty_diff,
               context.template_modules
             ) == []
    end

    test "lists an edited templatable", context do
      diff = %{context.empty_diff | edited_modules: [:page_2]}

      assert list_templatables_to_validate(
               context.templatable_modules,
               diff,
               context.template_modules
             ) == [:page_2]
    end

    test "lists an added templatable", context do
      templatable_modules = [:page_3 | context.templatable_modules]
      diff = %{context.empty_diff | added_modules: [:page_3]}

      assert list_templatables_to_validate(templatable_modules, diff, context.template_modules) ==
               [:page_3]
    end

    test "lists an edited component and the templatables whose template uses it, not the others",
         context do
      diff = %{context.empty_diff | edited_modules: [:component_1]}

      assert list_templatables_to_validate(
               context.templatable_modules,
               diff,
               context.template_modules
             ) == [:component_1, :page_1]
    end

    test "lists a templatable whose template uses a removed module", context do
      templatable_modules = context.templatable_modules -- [:component_2]
      diff = %{context.empty_diff | removed_modules: [:component_2]}

      assert list_templatables_to_validate(templatable_modules, diff, context.template_modules) ==
               [:page_2]
    end

    # A usage of a module that did not exist when the template was last validated.
    test "lists a templatable whose template uses an added module", context do
      template_modules = %{context.template_modules | page_2: MapSet.new([:component_3])}
      diff = %{context.empty_diff | added_modules: [:component_3]}

      assert list_templatables_to_validate(context.templatable_modules, diff, template_modules) ==
               [:page_2]
    end

    test "lists none when the edited module is used by no template", context do
      diff = %{context.empty_diff | edited_modules: [:plain_module]}

      assert list_templatables_to_validate(
               context.templatable_modules,
               diff,
               context.template_modules
             ) == []
    end
  end

  describe "list_used_regex_properties/2" do
    @describetag :tmp_dir

    defmodule PropertyFormatEntity do
      use Hologram.Entity

      attribute :name, :string, format: ~r/^\p{Nd}+$/u
      attribute :token, :string, format: ~r/^\p{Zs}+$/u, server_only: true

      allow :read
    end

    defmodule ShorthandFormatEntity do
      use Hologram.Entity

      attribute :name, :string, format: ~r/^\w+$/u

      allow :read
    end

    # Compiles the given Elixir code, or the given Erlang forms, and loads the modules from BEAM files,
    # since the literals are read from those. Returns the pattern makers with the given functions.
    defp load_makers(code, makers, tmp_dir) do
      for {module, beam} <- compile_makers(code) do
        path = Path.join(tmp_dir, Atom.to_string(module))
        File.write!(path <> ".beam", beam)

        :code.purge(module)
        :code.delete(module)

        {:module, ^module} =
          path
          |> String.to_charlist()
          |> :code.load_abs()

        on_exit(fn ->
          :code.purge(module)
          :code.delete(module)
        end)
      end

      %{regex_compiler: MapSet.new(), regex_engine: MapSet.new(makers)}
    end

    # Returns the properties listed for a module with only the given regex, written as Elixir code.
    defp list_literal_properties(literal, tmp_dir) do
      code = """
      defmodule Hologram.CompilerTest.PropertyLiteral do
        def made, do: #{literal}
      end
      """

      code
      |> load_makers([{Hologram.CompilerTest.PropertyLiteral, :made, 0}], tmp_dir)
      |> list_used_regex_properties([])
    end

    defp compile_makers(code) when is_binary(code) do
      {beams, _diagnostics} = Code.with_diagnostics(fn -> Code.compile_string(code) end)
      beams
    end

    defp compile_makers(forms) do
      {:ok, module, beam} = :compile.forms(forms, [:binary])
      [{module, beam}]
    end

    test "reads the regexes of every function of an Elixir module, each property once", %{
      tmp_dir: tmp_dir
    } do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyLiterals do
        def made, do: ~r/\p{Nd}[^\p{Greek}]/u
        def not_made, do: [~r/a|(\P{Nd}\p{Pc})+/u, ~r/abc/]
      end
      """

      makers = [{Hologram.CompilerTest.PropertyLiterals, :made, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["Nd", "Pc", "scx=Grek"]
    end

    test "reads a regex with the E modifier", %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyExported do
        def made, do: ~r/\p{Nd}/uE
      end
      """

      makers = [{Hologram.CompilerTest.PropertyExported, :made, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["Nd"]
    end

    test "reads the persisted attributes only when module_info/0 or module_info/1 makes patterns",
         %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyAttribute do
        Module.register_attribute(__MODULE__, :my_regex, persist: true)
        @my_regex ~r/\p{Nd}/uE

        def made, do: :ok
      end
      """

      module = Hologram.CompilerTest.PropertyAttribute

      list_properties = fn function, arity ->
        code
        |> load_makers([{module, function, arity}], tmp_dir)
        |> list_used_regex_properties([])
      end

      assert list_properties.(:module_info, 0) == ["Nd"]
      assert list_properties.(:module_info, 1) == ["Nd"]
      assert list_properties.(:made, 0) == []
    end

    test "reads the regexes of an Erlang module", %{tmp_dir: tmp_dir} do
      {:ok, exported} = :re.compile("\\p{Nd}", [:export, :unicode])

      forms = [
        {:attribute, 1, :module, :hologram_compiler_test_property_literals},
        {:attribute, 1, :export, [made: 0]},
        {:function, 1, :made, 0, [{:clause, 1, [], [], [:erl_parse.abstract({:ok, exported})]}]}
      ]

      makers = [{:hologram_compiler_test_property_literals, :made, 0}]

      assert forms
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["Nd"]
    end

    test "reads the regexes in an improper list and in a map", %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyNested do
        def improper, do: [~r/\p{Nd}/uE | ~r/\p{Pc}/uE]
        def map, do: %{a: ~r/\p{Zs}/uE}
      end
      """

      makers = [{Hologram.CompilerTest.PropertyNested, :improper, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["Nd", "Pc", "Zs"]
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "reads the regexes in a native record", %{tmp_dir: tmp_dir} do
        {:ok, exported} = :re.compile("\\p{Nd}", [:export, :unicode])
        module = :hologram_compiler_test_property_record
        record = :records.create(module, :info, [regex: exported], %{is_exported: true})

        forms = [{:attribute, 1, :module, module}, {:attribute, 1, :my_regex, [record]}]

        assert forms
               |> load_makers([{module, :module_info, 0}], tmp_dir)
               |> list_used_regex_properties([]) == ["Nd"]
      end
    end

    test "gives what a word boundary class needs, and nothing for a regex the parser doesn't handle",
         %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyParsed do
        def word_start, do: ~r/[[:<:]]a/u
        def unparsable, do: ~r/\p{Zs}(?C1)/u
      end
      """

      makers = [{Hologram.CompilerTest.PropertyParsed, :word_start, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == RegexUnicode.data_names("Xwd")
    end

    test "reads the operands of an extended character class", %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyExtendedClass do
        def made, do: ~r/(?[ \p{Nd} + ([a\p{Zs}] - !\P{Pc}) ])/u
      end
      """

      makers = [{Hologram.CompilerTest.PropertyExtendedClass, :made, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["Nd", "Pc", "Zs"]
    end

    test "gives what a caseless property and a PCRE2 one need", %{tmp_dir: tmp_dir} do
      code = ~S"""
      defmodule Hologram.CompilerTest.PropertyNeeds do
        def caseless, do: ~r/(?i)\p{Lu}/u
        def xan, do: ~r/\p{Xan}/u
        def any, do: ~r/\p{Any}/u
      end
      """

      makers = [{Hologram.CompilerTest.PropertyNeeds, :caseless, 0}]

      assert code
             |> load_makers(makers, tmp_dir)
             |> list_used_regex_properties([]) == ["L", "LC", "Lu", "N"]
    end

    test "reads the format: regexes of the attributes the client's data model holds" do
      pattern_makers = %{regex_compiler: MapSet.new(), regex_engine: MapSet.new()}

      assert list_used_regex_properties(pattern_makers, [Entity1, Entity47, PropertyFormatEntity]) ==
               ["Nd"]
    end

    test "gives what each shorthand needs with ucp, inside and outside a class", %{
      tmp_dir: tmp_dir
    } do
      word_names = ["L", "Mn", "N", "Pc"]

      for {letter, names} <- [
            {"d", ["Nd"]},
            {"D", ["Nd"]},
            {"s", ["space"]},
            {"S", ["space"]},
            {"w", word_names},
            {"W", word_names}
          ],
          source <- ["\\#{letter}", "[a\\#{letter}]", "(b|\\#{letter}+)?"] do
        assert {source, list_literal_properties("~r/#{source}/u", tmp_dir)} == {source, names}
      end
    end

    test "gives what word boundaries need with ucp", %{tmp_dir: tmp_dir} do
      assert list_literal_properties(~S"~r/\ba/u", tmp_dir) == ["L", "Mn", "N", "Pc"]
      assert list_literal_properties(~S"~r/\Ba/u", tmp_dir) == ["L", "Mn", "N", "Pc"]
    end

    # The names have to match the client's UCP_POSIX_SETS. Lu and Ll need LC too.
    test "gives what each POSIX class needs with ucp", %{tmp_dir: tmp_dir} do
      for {class, names} <- [
            {"alnum", ["L", "N"]},
            {"alpha", ["L"]},
            {"ascii", []},
            {"blank", []},
            {"cntrl", ["Cc"]},
            {"digit", ["Nd"]},
            {"graph", ["Cc", "Cn", "Co", "Cs", "Z"]},
            {"lower", ["LC", "Ll"]},
            {"print", ["Cc", "Cn", "Co", "Cs", "Zl", "Zp"]},
            {"punct", ["P"]},
            {"space", ["space"]},
            {"upper", ["LC", "Lu"]},
            {"word", ["L", "Mn", "N", "Pc"]},
            {"xdigit", []}
          ],
          source <- ["[[:#{class}:]]", "[a[:^#{class}:]]"] do
        assert {source, list_literal_properties("~r/#{source}/u", tmp_dir)} == {source, names}
      end
    end

    test "gives what the classes need with (*UCP), also after another start option", %{
      tmp_dir: tmp_dir
    } do
      assert list_literal_properties(~S"~r/(*UCP)\d/", tmp_dir) == ["Nd"]
      assert list_literal_properties(~S"~r/(*UTF)(*UCP)a|[[:punct:]]/", tmp_dir) == ["P"]
    end

    test "gives none for shorthands, POSIX classes and word boundaries without ucp", %{
      tmp_dir: tmp_dir
    } do
      assert list_literal_properties(~S"~r/\b\d\s\w[\D[:alpha:]]\B/", tmp_dir) == []
      assert list_literal_properties(~S"~r/(*UTF)\b\w[[:alpha:]]/", tmp_dir) == []
    end

    test "gives none for the shorthands and anchors that ucp doesn't change", %{tmp_dir: tmp_dir} do
      assert list_literal_properties(~S"~r/^\h\H\v\V[\h\v]\A.\z$/u", tmp_dir) == []
    end

    test "gives what a shorthand in a format: regex needs" do
      pattern_makers = %{regex_compiler: MapSet.new(), regex_engine: MapSet.new()}

      assert list_used_regex_properties(pattern_makers, [ShorthandFormatEntity]) ==
               ["L", "Mn", "N", "Pc"]
    end

    test "gives none for a module without a BEAM file, and for no makers" do
      makers = MapSet.new([{Hologram.CompilerTest.NoSuchModule, :made, 0}])

      assert list_used_regex_properties(%{regex_engine: makers}, []) == []
      assert list_used_regex_properties(%{regex_engine: MapSet.new()}, []) == []
    end
  end

  describe "live_reload?/0" do
    setup do
      hologram_env = System.get_env("HOLOGRAM_ENV")

      on_exit(fn ->
        if hologram_env,
          do: System.put_env("HOLOGRAM_ENV", hologram_env),
          else: System.delete_env("HOLOGRAM_ENV")
      end)
    end

    test "is true in dev and test" do
      System.put_env("HOLOGRAM_ENV", "dev")
      assert live_reload?()

      System.put_env("HOLOGRAM_ENV", "test")
      assert live_reload?()
    end

    test "is false in any other env" do
      System.put_env("HOLOGRAM_ENV", "prod")
      refute live_reload?()

      System.put_env("HOLOGRAM_ENV", "staging")
      refute live_reload?()
    end
  end

  test "looks_up_atoms?/1" do
    assert looks_up_atoms?([{Module22, :my_fun, 0}, {:erlang, :_existing_atom, 1}])
    refute looks_up_atoms?([{Module22, :my_fun, 0}, {:erlang, :binary_to_atom, 1}])
  end

  describe "maybe_load_module_info_plt/1" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "maybe_load_module_info_plt_1"])

      build_dir = Path.join(test_tmp_dir, "build")
      clean_dir(build_dir)

      dump_path = Path.join(build_dir, Reflection.module_info_plt_dump_file_name())

      [build_dir: build_dir, dump_path: dump_path]
    end

    test "dump file doesn't exist", %{build_dir: build_dir, dump_path: dump_path} do
      assert {plt = %PLT{}, ^dump_path, nil} = maybe_load_module_info_plt(build_dir)
      assert PLT.get_all(plt) == %{}
    end

    test "dump file exists", %{build_dir: build_dir, dump_path: dump_path} do
      PLT.start()
      |> PLT.put(:a, 1)
      |> PLT.put(:b, 2)
      |> PLT.dump(dump_path)

      dumped_at = File.stat!(dump_path, time: :posix).mtime

      assert {plt = %PLT{}, ^dump_path, ^dumped_at} = maybe_load_module_info_plt(build_dir)
      assert PLT.get_all(plt) == %{a: 1, b: 2}
    end
  end

  describe "module_info_dumped_at/1" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "module_info_dumped_at_1"])
      clean_dir(test_tmp_dir)

      [dump_path: Path.join(test_tmp_dir, Reflection.module_info_plt_dump_file_name())]
    end

    test "dump file exists", %{dump_path: dump_path} do
      File.write!(dump_path, "dump")

      assert module_info_dumped_at(dump_path) == File.stat!(dump_path, time: :posix).mtime
    end

    test "dump file doesn't exist", %{dump_path: dump_path} do
      assert module_info_dumped_at(dump_path) == nil
    end
  end

  describe "module_info_dump_stamp/1" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "module_info_dump_stamp_1"])
      clean_dir(test_tmp_dir)

      [dump_path: Path.join(test_tmp_dir, Reflection.module_info_plt_dump_file_name())]
    end

    test "dump with a token", %{dump_path: dump_path} do
      File.write!(dump_path, "dump")
      File.write!(dump_path <> ".token", "token")

      assert module_info_dump_stamp(dump_path) ==
               {File.stat!(dump_path, time: :posix).mtime, "token"}
    end

    test "dump with no token", %{dump_path: dump_path} do
      File.write!(dump_path, "dump")

      assert module_info_dump_stamp(dump_path) == {File.stat!(dump_path, time: :posix).mtime, nil}
    end

    test "no dump", %{dump_path: dump_path} do
      File.write!(dump_path <> ".token", "token")

      assert module_info_dump_stamp(dump_path) == nil
    end
  end

  describe "partition_affected_pages/6" do
    setup do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "partition_affected_pages_6"])
      clean_dir(test_tmp_dir)

      bundle_path = Path.join(test_tmp_dir, "page-kept.js")
      File.write!(bundle_path, "bundle")
      File.write!(bundle_path <> ".gz", "gzip copy")
      File.write!(bundle_path <> ".map", "map")

      page_state = fn modules, path ->
        %{
          bundle_info: %{
            js_inputs: %{},
            static_bundle_path: path,
            static_source_map_path: path <> ".map"
          },
          component_modules: MapSet.new(),
          mfas: Enum.map(modules, &{&1, :fun_1, 0}),
          modules: MapSet.new(modules),
          shared_bundle_infos: %{}
        }
      end

      pages_plt = PLT.start()

      [
        bundle_path: bundle_path,
        page_state: page_state,
        pages_plt: pages_plt,
        static_dir: test_tmp_dir
      ]
    end

    test "a page whose recorded input no longer matches the files is rebuilt", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      state = page_state.([Module1], bundle_path)
      js_inputs = %{"/app/helpers.mjs" => {:digest, 1}}
      PLT.put(pages_plt, Module1, put_in(state.bundle_info.js_inputs, js_inputs))

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               %{"/app/helpers.mjs" => {:digest, 2}},
               MapSet.new(),
               pages_plt,
               static_dir
             ) == {[Module1], []}
    end

    test "a page whose recorded inputs match the files is kept", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      state = page_state.([Module1], bundle_path)
      js_inputs = %{"/app/helpers.mjs" => {:digest, 1}}
      kept_state = put_in(state.bundle_info.js_inputs, js_inputs)
      PLT.put(pages_plt, Module1, kept_state)

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               %{"/app/helpers.mjs" => {:digest, 1}, "/app/other.mjs" => {:digest, 3}},
               MapSet.new(),
               pages_plt,
               static_dir
             ) == {[], [{Module1, kept_state}]}
    end

    test "a page with no kept state is rebuilt", %{pages_plt: pages_plt, static_dir: static_dir} do
      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[Module1], []}
    end

    test "a page whose kept modules meet the reaching modules is rebuilt", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1, Module2], bundle_path))

      assert partition_affected_pages(
               [Module1],
               MapSet.new([Module2]),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[Module1], []}
    end

    # A component whose client functions are all in the runtime is not among the page's modules.
    test "a page whose kept component modules meet the reaching modules is rebuilt", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      state = page_state.([Module1], bundle_path)
      PLT.put(pages_plt, Module1, %{state | component_modules: MapSet.new([Module1, Module2])})

      assert partition_affected_pages(
               [Module1],
               MapSet.new([Module2]),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[Module1], []}
    end

    test "a page whose kept modules do not meet them is kept with its state", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      state = page_state.([Module1], bundle_path)
      PLT.put(pages_plt, Module1, state)

      assert partition_affected_pages(
               [Module1],
               MapSet.new([Module2]),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[], [{Module1, state}]}
    end

    test "a page whose kept bundle is gone is rebuilt", %{
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1], Path.join(static_dir, "page-gone.js")))

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[Module1], []}
    end

    test "a page whose kept source map is gone is rebuilt", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1], bundle_path))
      File.rm!(bundle_path <> ".map")

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               static_dir
             ) ==
               {[Module1], []}
    end

    test "a page whose kept bundle lives in another static dir is rebuilt", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1], bundle_path))

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new(),
               pages_plt,
               "/other/static"
             ) ==
               {[Module1], []}
    end

    test "keeps the given order in both lists", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1], bundle_path))
      PLT.put(pages_plt, Module3, page_state.([Module3], bundle_path))

      assert {[Module2, Module4], [{Module1, _state_1}, {Module3, _state_3}]} =
               partition_affected_pages(
                 [Module1, Module2, Module3, Module4],
                 MapSet.new(),
                 MapSet.new(),
                 MapSet.new(),
                 pages_plt,
                 static_dir
               )
    end

    test "a pending page is rebuilt although its kept state is usable", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      PLT.put(pages_plt, Module1, page_state.([Module1], bundle_path))

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new([Module1]),
               pages_plt,
               static_dir
             ) == {[Module1], []}
    end

    test "a pending page that is not among the given pages is left out", %{
      bundle_path: bundle_path,
      page_state: page_state,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      state = page_state.([Module1], bundle_path)
      PLT.put(pages_plt, Module1, state)

      assert partition_affected_pages(
               [Module1],
               MapSet.new(),
               MapSet.new(),
               MapSet.new([Module2]),
               pages_plt,
               static_dir
             ) == {[], [{Module1, state}]}
    end
  end

  describe "partition_pages_to_rebuild/3" do
    setup %{
      component_modules_by_page: component_modules_by_page,
      mfas_by_page_with_ported: mfas_by_page
    } do
      test_tmp_dir = Path.join([@tmp_dir, "tests", "compiler", "partition_pages_to_rebuild_3"])
      clean_dir(test_tmp_dir)
      bundle_path = Path.join(test_tmp_dir, "page-kept.js")
      File.write!(bundle_path, "bundle")
      File.write!(bundle_path <> ".gz", "gzip copy")
      File.write!(bundle_path <> ".map", "map")
      static_dir = test_tmp_dir

      pages_plt = PLT.start()
      page_mfas_plt = PLT.start()

      Enum.each(mfas_by_page, fn {page_module, mfas} ->
        PLT.put(pages_plt, page_module, %{
          bundle_info: %{
            js_inputs: %{},
            static_bundle_path: bundle_path,
            static_source_map_path: bundle_path <> ".map"
          },
          component_modules: component_modules_by_page[page_module],
          lists_atoms?: false,
          looks_up_atoms?: false,
          modules: MapSet.new(mfas, &elem(&1, 0)),
          reached_copies: MapSet.new(),
          shared_bundle_infos: %{},
          waiting_mfas: []
        })

        PLT.put(page_mfas_plt, page_module, mfas)
      end)

      [
        mfas_by_page: mfas_by_page,
        page_mfas_plt: page_mfas_plt,
        pages_plt: pages_plt,
        static_dir: static_dir
      ]
    end

    test "rebuilds a page whose recorded input no longer matches the files", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      mfas_by_page: mfas_by_page,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [{page_module, _mfas} | _rest] = mfas_by_page
      {:ok, state} = PLT.get(pages_plt, page_module)
      js_inputs = %{"/app/helpers.mjs" => {:digest, 1}}
      PLT.put(pages_plt, page_module, put_in(state.bundle_info.js_inputs, js_inputs))

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          js_fingerprints: %{"/app/helpers.mjs" => {:digest, 2}},
          pages_plt: pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: static_dir
        )

      assert rebuilt == [page_module]
      assert length(kept) == length(page_modules) - 1
    end

    test "rebuilds a page when a recorded input of a file it shares no longer matches the files",
         context do
      [page_module | _rest] = context.page_modules
      {:ok, state} = PLT.get(context.pages_plt, page_module)

      shared_bundle_info = %{
        state.bundle_info
        | js_inputs: %{"/app/helpers.mjs" => {:digest, 1}}
      }

      update_page_state(context.pages_plt, page_module, %{
        shared_bundle_infos: %{"key" => shared_bundle_info}
      })

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          context.page_modules,
          context.call_graph_without_runtime_mfas,
          js_fingerprints: %{"/app/helpers.mjs" => {:digest, 2}},
          pages_plt: context.pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: context.static_dir
        )

      assert rebuilt == [page_module]
      assert length(kept) == length(context.page_modules) - 1
    end

    test "rebuilds a page when a file it shares is gone", context do
      [page_module | _rest] = context.page_modules

      shared_bundle_info = %{
        js_inputs: %{},
        static_bundle_path: Path.join(context.static_dir, "chunk-gone.js"),
        static_source_map_path: Path.join(context.static_dir, "chunk-gone.js.map")
      }

      update_page_state(context.pages_plt, page_module, %{
        shared_bundle_infos: %{"key" => shared_bundle_info}
      })

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          context.page_modules,
          context.call_graph_without_runtime_mfas,
          pages_plt: context.pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: context.static_dir
        )

      assert rebuilt == [page_module]
      assert length(kept) == length(context.page_modules) - 1
    end

    test "names the pages to rebuild and keeps the rest", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      mfas_by_page: mfas_by_page,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [{reaching_page, _mfas} | _rest] = mfas_by_page

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          pages_plt: pages_plt,
          reaching_modules: MapSet.new([reaching_page]),
          static_dir: static_dir
        )

      assert rebuilt == [reaching_page]
      assert length(kept) == length(page_modules) - 1
      refute reaching_page in Enum.map(kept, &elem(&1, 0))
    end

    test "keeps every page when nothing reaches them", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      assert {[], kept} =
               partition_pages_to_rebuild(
                 page_modules,
                 call_graph_without_runtime_mfas,
                 pages_plt: pages_plt,
                 reaching_modules: MapSet.new(),
                 static_dir: static_dir
               )

      assert length(kept) == length(page_modules)
    end

    test "rebuilds the pages with an atom list they shouldn't have", context do
      [own_page, listed_page | _rest] = context.page_modules

      update_page_state(context.pages_plt, own_page, %{
        lists_atoms?: true,
        looks_up_atoms?: true
      })

      # A page that has the list only because the runtime or a chunk looked up atoms.
      update_page_state(context.pages_plt, listed_page, %{lists_atoms?: true})

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          context.page_modules,
          context.call_graph_without_runtime_mfas,
          list_atoms?: false,
          pages_plt: context.pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: context.static_dir
        )

      assert rebuilt == [listed_page]
      assert length(kept) == length(context.page_modules) - 1
    end

    test "rebuilds the pages without an atom list once every page must have one", context do
      [listed_page | other_pages] = context.page_modules
      update_page_state(context.pages_plt, listed_page, %{lists_atoms?: true})

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          context.page_modules,
          context.call_graph_without_runtime_mfas,
          list_atoms?: true,
          pages_plt: context.pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: context.static_dir
        )

      assert Enum.sort(rebuilt) == Enum.sort(other_pages)
      assert Enum.map(kept, &elem(&1, 0)) == [listed_page]
    end

    test "rebuilds the pending pages although nothing reaches them", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      mfas_by_page: mfas_by_page,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [{pending_page, _mfas} | _rest] = mfas_by_page

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          pages_plt: pages_plt,
          pending_pages: MapSet.new([pending_page]),
          reaching_modules: MapSet.new(),
          static_dir: static_dir
        )

      assert rebuilt == [pending_page]
      assert length(kept) == length(page_modules) - 1
    end

    test "relisting keeps the pages whose MFAs are unchanged", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_mfas_plt: page_mfas_plt,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      assert {[], kept} =
               partition_pages_to_rebuild(
                 page_modules,
                 call_graph_without_runtime_mfas,
                 page_mfas_plt: page_mfas_plt,
                 pages_plt: pages_plt,
                 reaching_modules: MapSet.new(),
                 relist_all?: true,
                 static_dir: static_dir
               )

      assert length(kept) == length(page_modules)
    end

    test "relisting lists the kept pages with the given gate", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_mfas_plt: page_mfas_plt,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      gate = closed_gate()

      put_gated_pages(
        page_modules,
        call_graph_without_runtime_mfas,
        gate,
        pages_plt,
        page_mfas_plt
      )

      opts = [
        page_mfas_plt: page_mfas_plt,
        pages_plt: pages_plt,
        reaching_modules: MapSet.new(),
        relist_all?: true,
        static_dir: static_dir
      ]

      assert {[], _kept} =
               partition_pages_to_rebuild(
                 page_modules,
                 call_graph_without_runtime_mfas,
                 [{:gate, gate} | opts]
               )

      # Listed without it, the pages whose reflection functions the gate leaves out look moved.
      assert {[_moved_page | _more], _kept} =
               partition_pages_to_rebuild(page_modules, call_graph_without_runtime_mfas, opts)
    end

    test "relisting rebuilds a page with no MFA list", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      mfas_by_page: mfas_by_page,
      page_mfas_plt: page_mfas_plt,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [{listless_page, _mfas} | _rest] = mfas_by_page

      # A page state loaded from the compile state dump comes without its MFA list.
      PLT.delete(page_mfas_plt, listless_page)

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          page_mfas_plt: page_mfas_plt,
          pages_plt: pages_plt,
          reaching_modules: MapSet.new(),
          relist_all?: true,
          static_dir: static_dir
        )

      assert rebuilt == [listless_page]
      assert length(kept) == length(page_modules) - 1
    end

    test "relisting rebuilds a page whose component modules moved with its MFAs unchanged", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_mfas_plt: page_mfas_plt,
      page_modules: [moved_page | _rest] = page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      component_modules = PLT.get!(pages_plt, moved_page).component_modules

      update_page_state(pages_plt, moved_page, %{
        component_modules: MapSet.delete(component_modules, moved_page)
      })

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          page_mfas_plt: page_mfas_plt,
          pages_plt: pages_plt,
          reaching_modules: MapSet.new(),
          relist_all?: true,
          static_dir: static_dir
        )

      assert rebuilt == [moved_page]
      refute moved_page in Enum.map(kept, &elem(&1, 0))
    end

    test "relisting rebuilds a page whose MFAs moved", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      mfas_by_page: mfas_by_page,
      page_mfas_plt: page_mfas_plt,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [{moved_page, moved_page_mfas} | _rest] = mfas_by_page

      # The page MFAs PLT decides, not the list in the page state, which is left as the setup put it.
      PLT.put(page_mfas_plt, moved_page, tl(moved_page_mfas))

      {rebuilt, kept} =
        partition_pages_to_rebuild(
          page_modules,
          call_graph_without_runtime_mfas,
          page_mfas_plt: page_mfas_plt,
          pages_plt: pages_plt,
          reaching_modules: MapSet.new(),
          relist_all?: true,
          static_dir: static_dir
        )

      assert rebuilt == [moved_page]
      refute moved_page in Enum.map(kept, &elem(&1, 0))
    end

    test "rebuild_all? rebuilds every page", %{
      call_graph_without_runtime_mfas: call_graph_without_runtime_mfas,
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      assert {rebuilt, []} =
               partition_pages_to_rebuild(
                 page_modules,
                 call_graph_without_runtime_mfas,
                 pages_plt: pages_plt,
                 reaching_modules: MapSet.new(),
                 rebuild_all?: true,
                 static_dir: static_dir
               )

      assert Enum.sort(rebuilt) == Enum.sort(page_modules)
    end

    test "rebuilds a page whose waiting code reaches other copies than recorded only", %{
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [changed_page, unchanged_page | _rest] = page_modules

      waiting_graph =
        put_waiting_pages(pages_plt, %{
          changed_page => MapSet.new(),
          unchanged_page => MapSet.new([{unchanged_page, :helper, 1}])
        })

      {rebuilt, kept} =
        partition_pages_to_rebuild(page_modules, nil,
          mfa_sets: waiting_mfa_sets([changed_page, unchanged_page]),
          pages_plt: pages_plt,
          reaching_modules: MapSet.new(),
          static_dir: static_dir,
          waiting_graph: waiting_graph
        )

      assert rebuilt == [changed_page]
      assert length(kept) == length(page_modules) - 1
      refute changed_page in Enum.map(kept, &elem(&1, 0))
    end

    test "checks no copies without a waiting graph", %{
      page_modules: page_modules,
      pages_plt: pages_plt,
      static_dir: static_dir
    } do
      [changed_page | _rest] = page_modules
      put_waiting_pages(pages_plt, %{changed_page => MapSet.new()})

      assert {[], kept} =
               partition_pages_to_rebuild(page_modules, nil,
                 mfa_sets: waiting_mfa_sets([changed_page]),
                 pages_plt: pages_plt,
                 reaching_modules: MapSet.new(),
                 static_dir: static_dir
               )

      assert length(kept) == length(page_modules)
    end
  end

  describe "patch_erlang_modules!/3" do
    @tag :tmp_dir
    test "puts the modules' new infos and edges into the call graph", %{tmp_dir: tmp_dir} do
      module = :compiler_test_patch_erlang_modules
      erlang_info_plt = PLT.start()

      call_graph =
        CallGraph.start(erlang_info_plt: erlang_info_plt, erlang_js_dir: @erlang_js_dir)

      PLT.put(erlang_info_plt, module, CompiledErlang.info(module, @erlang_js_dir))
      CallGraph.add_edge(call_graph, {Module1, :my_fun, 0}, {module, :run, 1})

      write_erlang_module(
        """
        -module(compiler_test_patch_erlang_modules).
        -export([run/1]).
        run(X) -> lists:reverse(X).
        """,
        module,
        tmp_dir
      )

      assert patch_erlang_modules!(call_graph, PLT.start(), [module]) == call_graph

      edges = CallGraph.edges(call_graph)
      assert {{Module1, :my_fun, 0}, {module, :run, 1}} in edges
      assert {{module, :run, 1}, {:lists, :reverse, 1}} in edges

      kept_info = PLT.get!(erlang_info_plt, module)
      info = CompiledErlang.info(module, @erlang_js_dir)

      # The stamp goes from nil to a value as the file ages.
      assert %{kept_info | beam_stamp: nil} == %{info | beam_stamp: nil}

      assert check_erlang_modules(call_graph) == []
    end

    @tag :tmp_dir
    test "raises for an Elixir module without debug info", %{tmp_dir: tmp_dir} do
      module = :compiler_test_patch_erlang_modules_no_debug_info

      [{^module, binary}] =
        Code.compile_string("defmodule #{inspect(module)} do\n  def run, do: 1\nend")

      :code.delete(module)
      :code.purge(module)

      {:ok, {^module, stripped_binary}} = :beam_lib.strip(binary)
      write_beam(stripped_binary, module, tmp_dir)

      call_graph =
        CallGraph.start(erlang_info_plt: PLT.start(), erlang_js_dir: @erlang_js_dir)

      assert_raise Hologram.CompileError, ~r/#{inspect(module)} has no debug info/, fn ->
        patch_erlang_modules!(call_graph, PLT.start(), [module])
      end
    end

    test "builds the missing IR of an Elixir module and its dynamic calls", %{
      module_info_plt: module_info_plt
    } do
      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      ir_plt = PLT.start()

      patch_erlang_modules!(call_graph, ir_plt, [CallGraphModule47])

      dynamic_call =
        {:dynamic_call, {CallGraphModule47, :my_fun_1, 1}, :__changeset__, 0, {:param, 0}}

      assert PLT.member?(ir_plt, CallGraphModule47)
      assert CallGraph.has_edge?(call_graph, {CallGraphModule47, :my_fun_1, 1}, dynamic_call)
    end

    test "reads a protocol's consolidated BEAM file while its dir is off the code path", %{
      module_info_plt: module_info_plt
    } do
      {_own_beam_path, consolidated_beam_path} =
        load_protocol_from_own_beam(FallbackProtocol, off_code_path: true)

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      patch_erlang_modules!(call_graph, PLT.start(), [FallbackProtocol])

      info = PLT.get!(call_graph.erlang_info_plt, FallbackProtocol)
      assert info.beam_path == consolidated_beam_path
    end

    test "builds no IR of an Erlang module", %{
      module_info_plt: module_info_plt
    } do
      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      ir_plt = PLT.start()

      patch_erlang_modules!(call_graph, ir_plt, [CallGraphModule47, :lists])

      assert PLT.keys(ir_plt) == [CallGraphModule47]
      assert PLT.member?(call_graph.erlang_info_plt, :lists)
    end

    @tag :tmp_dir
    test "keeps track of an Elixir-named module that isn't in the module info PLT", %{
      module_info_plt: module_info_plt,
      tmp_dir: tmp_dir
    } do
      module = Hologram.Test.Fixtures.Compiler.NotListed
      erlang_info_plt = PLT.start()

      call_graph =
        CallGraph.start(
          erlang_info_plt: erlang_info_plt,
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      ir_plt = PLT.start()

      patch_erlang_modules!(call_graph, ir_plt, [module])
      missing_info = PLT.get!(erlang_info_plt, module)
      assert CompiledErlang.missing?(missing_info)

      write_erlang_module(
        "-module('#{module}').\n-export([run/0]).\nrun() -> ok.",
        module,
        tmp_dir
      )

      assert check_erlang_modules(call_graph) == [module]

      patch_erlang_modules!(call_graph, ir_plt, [module])

      assert erlang_info_plt
             |> PLT.get!(module)
             |> CompiledErlang.unlisted?()

      refute PLT.member?(ir_plt, module)
      refute module in CallGraph.modules(call_graph)
      assert check_erlang_modules(call_graph) == []

      tmp_dir
      |> Path.join("#{module}.beam")
      |> File.rm!()

      assert check_erlang_modules(call_graph) == [module]

      patch_erlang_modules!(call_graph, ir_plt, [module])
      assert PLT.get!(erlang_info_plt, module) == missing_info
    end

    test "builds a module again when it's put into the module info PLT or leaves it", %{
      module_info_plt: module_info_plt
    } do
      erlang_info_plt = PLT.start()

      unlisting_call_graph =
        CallGraph.start(
          erlang_info_plt: erlang_info_plt,
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: PLT.start()
        )

      listing_call_graph = %{unlisting_call_graph | module_info_plt: module_info_plt}
      ir_plt = PLT.start()

      patch_erlang_modules!(unlisting_call_graph, ir_plt, [CallGraphModule45])
      assert check_erlang_modules(unlisting_call_graph) == []
      assert check_erlang_modules(listing_call_graph) == [CallGraphModule45]

      patch_erlang_modules!(listing_call_graph, ir_plt, [CallGraphModule45])
      assert PLT.get!(erlang_info_plt, CallGraphModule45).compiled != %{}
      assert CallGraphModule45 in CallGraph.modules(listing_call_graph)
      assert check_erlang_modules(listing_call_graph) == []
      assert check_erlang_modules(unlisting_call_graph) == [CallGraphModule45]

      patch_erlang_modules!(unlisting_call_graph, ir_plt, [CallGraphModule45])
      assert PLT.get!(erlang_info_plt, CallGraphModule45).compiled == %{}
      refute CallGraphModule45 in CallGraph.modules(unlisting_call_graph)
    end

    test "builds no IR of an Elixir module whose BEAM file is gone" do
      module = Hologram.Test.Fixtures.Compiler.NotExisting

      call_graph =
        CallGraph.start(
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir
        )

      ir_plt = PLT.start()

      patch_erlang_modules!(call_graph, ir_plt, [module])

      refute PLT.member?(ir_plt, module)
      assert PLT.get!(call_graph.erlang_info_plt, module).digest == {:missing, []}
    end
  end

  describe "patch_module_info_plt!/5" do
    setup do
      [empty_diff: %{added_modules: [], edited_modules: [], removed_modules: []}]
    end

    test "reads a module the compiler did not report when its beam moved since its entry", %{
      empty_diff: empty_diff
    } do
      # Another OS process compiled it: this VM's compiler reported nothing, but the beam's mtime
      # moved.
      beam_path = :code.which(Hologram.Reflection)
      beam_info = Reflection.beam_info(beam_path)
      old_info = %{beam_info | digest: 1, mtime: 0}
      plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      result =
        patch_module_info_plt!(
          plt,
          beam_info.mtime + 2,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new()
        )

      assert result ==
               {%{empty_diff | edited_modules: [Hologram.Reflection]}, true,
                %{Hologram.Reflection => old_info}}

      assert PLT.get!(plt, Hologram.Reflection) == beam_info
    end

    test "keeps the entry of a module the compiler did not report when its beam matches it", %{
      empty_diff: empty_diff
    } do
      beam_path = :code.which(Hologram.Reflection)

      # The faked digest would show as an edit if the beam were read.
      old_info = %{Reflection.beam_info(beam_path) | digest: 1}
      plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      # Untouched and a second older than the dump, so the entry is reused.
      result =
        patch_module_info_plt!(
          plt,
          old_info.mtime + 1,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new()
        )

      assert result == {empty_diff, false, %{}}
      assert PLT.get!(plt, Hologram.Reflection) == old_info
    end

    test "reads a compiled module and reports an edit when its digest moved", %{
      empty_diff: empty_diff
    } do
      beam_path = :code.which(Hologram.Reflection)

      old_info = %{Reflection.beam_info(beam_path) | digest: 1}
      plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      result =
        patch_module_info_plt!(
          plt,
          nil,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new([Hologram.Reflection])
        )

      assert result ==
               {%{empty_diff | edited_modules: [Hologram.Reflection]}, true,
                %{Hologram.Reflection => old_info}}

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "reports no change for a compiled module whose beam reads as its entry", %{
      empty_diff: empty_diff
    } do
      beam_path = :code.which(Hologram.Reflection)
      plt = PLT.put(PLT.start(), Hologram.Reflection, Reflection.beam_info(beam_path))

      result =
        patch_module_info_plt!(
          plt,
          nil,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new([Hologram.Reflection])
        )

      assert result == {empty_diff, false, %{}}
    end

    test "reports a change but no edit when only the mtime moved", %{empty_diff: empty_diff} do
      beam_path = :code.which(Hologram.Reflection)

      old_info = %{Reflection.beam_info(beam_path) | mtime: 0}
      plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      result =
        patch_module_info_plt!(
          plt,
          nil,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new([Hologram.Reflection])
        )

      assert result == {empty_diff, true, %{Hologram.Reflection => old_info}}
      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "adds a beam that has no entry", %{empty_diff: empty_diff} do
      beam_path = :code.which(Hologram.Reflection)
      plt = PLT.start()

      result =
        patch_module_info_plt!(
          plt,
          nil,
          MapSet.new(),
          [{Hologram.Reflection, beam_path}],
          MapSet.new()
        )

      assert result ==
               {%{empty_diff | added_modules: [Hologram.Reflection]}, true,
                %{Hologram.Reflection => nil}}

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "removes an editable module whose beam is gone", %{empty_diff: empty_diff} do
      old_info = %{digest: "removed"}
      plt = PLT.put(PLT.start(), :removed_module, old_info)

      result = patch_module_info_plt!(plt, nil, MapSet.new([:removed_module]), [], MapSet.new())

      assert result ==
               {%{empty_diff | removed_modules: [:removed_module]}, true,
                %{removed_module: old_info}}

      assert PLT.get(plt, :removed_module) == :error
    end

    test "checks a module that left the listing while the VM still has its beam", %{
      empty_diff: empty_diff
    } do
      # A consolidated protocol whose directory is off the code path for a moment, in an umbrella,
      # where Mix's consolidation dir is not read, is listed nowhere, yet the VM loads it from another
      # beam.
      beam_path = :code.which(Hologram.Reflection)

      old_info = %{Reflection.beam_info(beam_path) | digest: 1}
      plt = PLT.put(PLT.start(), Hologram.Reflection, old_info)

      result =
        patch_module_info_plt!(plt, nil, MapSet.new([Hologram.Reflection]), [], MapSet.new())

      assert result ==
               {%{empty_diff | edited_modules: [Hologram.Reflection]}, true,
                %{Hologram.Reflection => old_info}}

      assert PLT.get!(plt, Hologram.Reflection) == Reflection.beam_info(beam_path)
    end

    test "keeps a module recompiled in memory that left the listing, by its file in the code path",
         %{empty_diff: empty_diff} do
      module = Module26
      {^module, bytecode, beam_path} = :code.get_object_code(module)
      {:module, ^module} = :code.load_binary(module, [], bytecode)

      on_exit(fn ->
        :code.purge(module)
        {:module, ^module} = :code.load_file(module)
      end)

      old_info = %{Reflection.beam_info(beam_path) | digest: 1}
      plt = PLT.put(PLT.start(), module, old_info)

      result = patch_module_info_plt!(plt, nil, MapSet.new([module]), [], MapSet.new())

      assert result == {%{empty_diff | edited_modules: [module]}, true, %{module => old_info}}
      assert PLT.get!(plt, module) == Reflection.beam_info(beam_path)
    end

    test "removes a module that left the listing when the path the VM names has no file", %{
      empty_diff: empty_diff
    } do
      module = Hologram.Test.Fixtures.Compiler.PatchModuleInfoPlt.InMemoryModule
      Code.compile_string("defmodule #{inspect(module)} do end")

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      # A module compiled in memory: the VM names an empty path for it.
      assert :code.which(module) == []

      old_info = %{digest: 1}
      plt = PLT.put(PLT.start(), module, old_info)

      result = patch_module_info_plt!(plt, nil, MapSet.new([module]), [], MapSet.new())

      assert result == {%{empty_diff | removed_modules: [module]}, true, %{module => old_info}}
      assert PLT.get(plt, module) == :error
    end

    test "leaves every entry as the beams and the reported modules say, and finds the diff" do
      reflection_path = :code.which(Hologram.Reflection)
      compiler_path = :code.which(Hologram.Compiler)
      enumerable_path = :code.which(Enumerable)

      plt_path = :code.which(Hologram.Commons.PLT)
      tracer_path = :code.which(Hologram.Compiler.Tracer)

      # The faked digest would show as an edit if the beam were read.
      kept_reflection_info = %{Reflection.beam_info(reflection_path) | digest: 1}
      old_compiler_info = %{Reflection.beam_info(compiler_path) | digest: 1}
      old_enumerable_info = %{Reflection.beam_info(enumerable_path) | digest: 1, mtime: 0}
      old_removed_info = %{digest: "removed"}
      old_tracer_info = %{Reflection.beam_info(tracer_path) | digest: 1, mtime: 0}

      plt =
        PLT.put(PLT.start(), [
          # Not editable.
          {Enum, %{digest: "kept"}},
          # Editable, not reported, beam as its entry says: left as it is.
          {Hologram.Reflection, kept_reflection_info},
          # Editable, not reported, mtime moved, as when another OS process compiled it: read
          # again.
          {Hologram.Compiler.Tracer, old_tracer_info},
          # Reported: read again.
          {Hologram.Compiler, old_compiler_info},
          # A protocol not reported, mtime moved: read again.
          {Enumerable, old_enumerable_info},
          # Editable, no beam: removed.
          {:removed_module, old_removed_info}
        ])

      editable_modules =
        MapSet.new([
          Hologram.Reflection,
          Hologram.Compiler.Tracer,
          Hologram.Compiler,
          Enumerable,
          :removed_module
        ])

      editable_beams = [
        {Hologram.Reflection, reflection_path},
        {Hologram.Compiler.Tracer, tracer_path},
        {Hologram.Compiler, compiler_path},
        {Enumerable, enumerable_path},
        # No entry: added.
        {Hologram.Commons.PLT, plt_path}
      ]

      compiled_modules = MapSet.new([Hologram.Compiler])

      # Past every beam's mtime, so that a beam its entry matches is not read.
      dumped_at =
        editable_beams
        |> Enum.map(fn {_module, beam_path} -> Reflection.beam_info(beam_path).mtime end)
        |> Enum.max()
        |> Kernel.+(2)

      {diff, changed?, previous_infos} =
        patch_module_info_plt!(plt, dumped_at, editable_modules, editable_beams, compiled_modules)

      assert PLT.get_all(plt) == %{
               Enum => %{digest: "kept"},
               Hologram.Reflection => kept_reflection_info,
               Hologram.Compiler.Tracer => Reflection.beam_info(tracer_path),
               Hologram.Compiler => Reflection.beam_info(compiler_path),
               Enumerable => Reflection.beam_info(enumerable_path),
               Hologram.Commons.PLT => Reflection.beam_info(plt_path)
             }

      assert diff == %{
               added_modules: [Hologram.Commons.PLT],
               edited_modules: [Enumerable, Hologram.Compiler, Hologram.Compiler.Tracer],
               removed_modules: [:removed_module]
             }

      assert changed?

      assert previous_infos == %{
               Hologram.Compiler => old_compiler_info,
               Hologram.Compiler.Tracer => old_tracer_info,
               Enumerable => old_enumerable_info,
               Hologram.Commons.PLT => nil,
               removed_module: old_removed_info
             }
    end
  end

  describe "patch_module_metadata/2" do
    setup do
      [empty_diff: %{added_modules: [], edited_modules: [], removed_modules: []}]
    end

    test "drops the entries of removed and edited modules and builds the entries of added and edited ones",
         %{empty_diff: diff} do
      module_metadata = %{
        Aaa.Bbb => %{app: nil},
        Enum => %{app: :elixir},
        Hologram.Reflection => %{app: :stale}
      }

      diff = %{
        diff
        | added_modules: [Hologram.Compiler],
          edited_modules: [Hologram.Reflection],
          removed_modules: [Aaa.Bbb]
      }

      assert patch_module_metadata(module_metadata, diff) == %{
               Enum => %{app: :elixir},
               Hologram.Compiler => %{app: :hologram},
               Hologram.Reflection => %{app: :hologram}
             }
    end

    test "an empty diff changes nothing", %{empty_diff: diff} do
      module_metadata = %{Enum => %{app: :stale}}

      assert patch_module_metadata(module_metadata, diff) == module_metadata
    end

    test "names the application the full build names", %{empty_diff: diff} do
      # Every 25th module of the loaded applications, and one that none of them lists.
      modules =
        Reflection.list_module_applications()
        |> Map.keys()
        |> Enum.sort()
        |> Enum.take_every(25)
        |> then(&[Aaa.Bbb | &1])

      module_info_plt = PLT.put(PLT.start(), Enum.map(modules, &{&1, %{}}))
      diff = %{diff | added_modules: modules}

      assert patch_module_metadata(%{}, diff) == build_module_metadata(module_info_plt)
    end
  end

  describe "ported_functions_digest/1" do
    test "digests the names" do
      assert ported_functions_digest(["Kernel.inspect/2", "String.trim/1"]) ==
               CryptographicUtils.short_digest("Kernel.inspect/2,String.trim/1", 16)
    end

    test "differs when the names do" do
      assert ported_functions_digest(["String.trim/1"]) !=
               ported_functions_digest(["Kernel.inspect/2", "String.trim/1"])
    end
  end

  describe "prune_ir_plt/2" do
    setup do
      ir_plt =
        PLT.start()
        |> PLT.put(Module1, :ir_1)
        |> PLT.put(Module2, :ir_2)
        |> PLT.put(Module3, :ir_3)

      [ir_plt: ir_plt]
    end

    test "deletes the entries of modules not in the list", %{ir_plt: ir_plt} do
      prune_ir_plt(ir_plt, [Module1, Module3])

      assert PLT.get(ir_plt, Module2) == :error
    end

    test "keeps the entries of the listed modules", %{ir_plt: ir_plt} do
      prune_ir_plt(ir_plt, [Module1, Module3, Module4])

      assert PLT.get(ir_plt, Module1) == {:ok, :ir_1}
      assert PLT.get(ir_plt, Module3) == {:ok, :ir_3}
      assert PLT.get(ir_plt, Module4) == :error
    end

    test "keeps the library IR of the listed modules only", %{ir_plt: ir_plt} do
      ir_plt
      |> PLT.put({:library_ir, Module1}, {true, :library_ir_1})
      |> PLT.put({:library_ir, Module2}, {true, :library_ir_2})
      |> PLT.put({:library_ir, Module4}, {false, :library_ir_4})

      prune_ir_plt(ir_plt, [Module1, Module4])

      assert PLT.get_all(ir_plt) == %{
               Module1 => :ir_1,
               {:library_ir, Module1} => {true, :library_ir_1},
               {:library_ir, Module4} => {false, :library_ir_4}
             }
    end
  end

  describe "put_code_chunks/1" do
    test "puts the chunks with no MFAs among the others" do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}

      assert put_code_chunks(mfas_by_signature) == %{
               MapSet.new([:code_loader]) => [],
               MapSet.new([:code_table]) => [],
               MapSet.new([Date]) => [{Module18, :my_fun, 0}]
             }
    end

    test "leaves chunks that hold them already as they are" do
      mfas_by_signature = put_code_chunks(%{MapSet.new([Date]) => []})

      assert put_code_chunks(mfas_by_signature) == mfas_by_signature
    end
  end

  describe "put_file_system_chunk/1" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
    end

    test "puts the chunk with no MFAs among the others" do
      Application.put_env(:hologram, :pausable_execution, true)
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}

      assert put_file_system_chunk(mfas_by_signature) == %{
               MapSet.new([Date]) => [{Module18, :my_fun, 0}],
               MapSet.new([:file_system]) => []
             }
    end

    test "puts no chunk when pausable execution is off" do
      Application.put_env(:hologram, :pausable_execution, false)
      mfas_by_signature = %{MapSet.new([Date]) => [{:file, :read_file, 1}]}

      assert put_file_system_chunk(mfas_by_signature) == mfas_by_signature
    end
  end

  describe "put_regex_chunks/2" do
    test "puts the chunks with no MFAs among the others" do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}

      assert put_regex_chunks(mfas_by_signature, ["Lu"]) == %{
               MapSet.new([Date]) => [{Module18, :my_fun, 0}],
               MapSet.new([:regex_compiler]) => [],
               MapSet.new([:regex_engine]) => [],
               MapSet.new([:regex_unicode]) => [],
               MapSet.new([:regex_used_unicode]) => []
             }
    end

    test "puts no chunk for the used properties when there are none" do
      assert put_regex_chunks(%{}, []) == %{
               MapSet.new([:regex_compiler]) => [],
               MapSet.new([:regex_engine]) => [],
               MapSet.new([:regex_unicode]) => []
             }
    end

    test "leaves chunks that hold them already as they are" do
      mfas_by_signature = put_regex_chunks(%{MapSet.new([Date]) => []}, ["Lu"])

      assert put_regex_chunks(mfas_by_signature, ["Lu"]) == mfas_by_signature
    end
  end

  describe "put_runtime_atoms_chunk/2" do
    test "puts the chunk with no MFAs among the others" do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}

      assert put_runtime_atoms_chunk(mfas_by_signature, [{Module22, :my_fun, 0}]) == %{
               MapSet.new([Date]) => [{Module18, :my_fun, 0}],
               MapSet.new([:runtime_atoms]) => []
             }
    end

    test "puts no chunk when the runtime looks up atoms" do
      mfas_by_signature = %{MapSet.new([Date]) => [{Module18, :my_fun, 0}]}
      runtime_mfas = [{Module22, :my_fun, 0}, {:erlang, :_existing_atom, 1}]

      assert put_runtime_atoms_chunk(mfas_by_signature, runtime_mfas) == mfas_by_signature
    end
  end

  describe "remove_data_model_bundles/2" do
    setup do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "remove_data_model_bundles_2"])
      clean_dir(static_dir)

      for file_name <- [
            "data-model-AAAAAAAA.js",
            "data-model-AAAAAAAA.js.gz",
            "data-model-BBBBBBBB.js",
            "data-model-BBBBBBBB.js.gz",
            "runtime-CCCCCCCC.js",
            "page-MyPage-DDDDDDDD.js"
          ] do
        static_dir
        |> Path.join(file_name)
        |> File.write!("content")
      end

      [static_dir: static_dir]
    end

    test "removes every data model bundle and leaves the other bundles", %{static_dir: static_dir} do
      assert remove_data_model_bundles(static_dir) == true

      assert list_sorted_files(static_dir) == ["page-MyPage-DDDDDDDD.js", "runtime-CCCCCCCC.js"]
    end

    test "keeps the bundle at the given path with its gzip copy", %{static_dir: static_dir} do
      kept_bundle_path = Path.join(static_dir, "data-model-BBBBBBBB.js")
      assert remove_data_model_bundles(static_dir, kept_bundle_path) == true

      assert list_sorted_files(static_dir) == [
               "data-model-BBBBBBBB.js",
               "data-model-BBBBBBBB.js.gz",
               "page-MyPage-DDDDDDDD.js",
               "runtime-CCCCCCCC.js"
             ]
    end

    test "removes nothing, and says so, when the only data model bundle is the kept one", %{
      static_dir: static_dir
    } do
      remove_data_model_bundles(static_dir, Path.join(static_dir, "data-model-BBBBBBBB.js"))

      refute remove_data_model_bundles(
               static_dir,
               Path.join(static_dir, "data-model-BBBBBBBB.js")
             )
    end

    test "doesn't count a bundle that can't be deleted" do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "remove_data_model_bundles_2"])
      clean_dir(static_dir)

      # File.rm/1 deletes no directory.
      undeletable_path = Path.join(static_dir, "data-model-AAAAAAAA.js")
      File.mkdir!(undeletable_path)

      assert remove_data_model_bundles(static_dir) == false
      assert File.dir?(undeletable_path)
    end

    test "finds the bundles in a static dir whose path holds glob characters" do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "remove_data_model_bundles_2[x]{y}"])
      clean_dir(static_dir)

      static_dir
      |> Path.join("data-model-AAAAAAAA.js")
      |> File.write!("content")

      assert remove_data_model_bundles(static_dir) == true
      assert File.ls!(static_dir) == []
    end
  end

  describe "render_manually_ported_clause_heads/3" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
    end

    test "renders the clause heads when client stacktraces are enabled", %{ir_plt: ir_plt} do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert render_manually_ported_clause_heads(ir_plt, []) =~
               ~s/Interpreter.defineFunctionClauseHeads("Code", "ensure_compiled", 1, "public"/
    end

    test "renders the same from library IR as from full IR", %{
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      modules = list_ir_modules([], module_info_plt)
      library_ir_plt = build_missing_module_defs!(PLT.start(), modules, module_info_plt)
      assert PLT.member?(library_ir_plt, {:library_ir, Code})

      assert render_manually_ported_clause_heads(library_ir_plt, []) ==
               render_manually_ported_clause_heads(ir_plt, [])
    end

    test "renders nothing when client stacktraces are disabled", %{ir_plt: ir_plt} do
      Application.put_env(:hologram, :client_stacktraces, false)

      assert render_manually_ported_clause_heads(ir_plt, []) == ""
    end

    test "leaves out a private function with the name of a port", %{ir_plt: ir_plt} do
      Application.put_env(:hologram, :client_stacktraces, true)

      js = render_manually_ported_clause_heads(ir_plt, [])

      assert String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Inspect.Algebra", "format", 2, "public"/
             )

      refute String.contains?(
               js,
               ~s/Interpreter.defineFunctionClauseHeads("Inspect.Algebra", "format", 4/
             )
    end

    test "renders the clause heads of every port and private function of the given functions' modules, and of the error bundle's",
         %{ir_plt: ir_plt} do
      Application.put_env(:hologram, :client_stacktraces, true)

      js = render_manually_ported_clause_heads(ir_plt, [], [{String, :trim, 1}])

      functions =
        ~r/Interpreter\.defineFunctionClauseHeads\("([^"]+)", "([^"]+)"/
        |> Regex.scan(js, capture: :all_but_first)
        |> Enum.uniq()

      assert functions == [
               ["ErlangError", "normalize"],
               ["FunctionClauseError", "blame"],
               ["FunctionClauseError", "message"],
               ["Protocol.UndefinedError", "message"],
               ["String", "contains?"],
               ["String", "list_contains?"],
               ["String", "replace"],
               ["String", "trim"]
             ]
    end
  end

  describe "render_ported_functions/2" do
    test "renders an import per module and an entry per function, sorted" do
      mfas = [{String, :trim, 1}, {Code, :ensure_compiled, 1}, {String, :contains?, 2}]

      assert render_ported_functions(mfas, "/my_dir") == %{
               entries:
                 normalize_newlines("""
                 [
                   ["Code", "ensure_compiled/1", "public", PortedElixirCode["ensure_compiled/1"]],
                   ["String", "contains?/2", "public", PortedElixirString["contains?/2"]],
                   ["String", "trim/1", "public", PortedElixirString["trim/1"]],
                 ]\
                 """),
               import_statements:
                 normalize_newlines("""
                 import * as PortedElixirCode from "/my_dir/elixir/code.mjs";
                 import * as PortedElixirString from "/my_dir/elixir/string.mjs";\
                 """)
             }
    end

    test "names a nested module's import and file after the whole module" do
      mfas = [{Inspect.Hologram.Query, :inspect, 2}]

      assert render_ported_functions(mfas, "/my_dir") == %{
               entries:
                 ~s/[\n  ["Inspect.Hologram.Query", "inspect\/2", "public", PortedElixirInspectHologramQuery["inspect\/2"]],\n]/,
               import_statements:
                 ~s'import * as PortedElixirInspectHologramQuery from "/my_dir/elixir/inspect/hologram/query.mjs";'
             }
    end

    test "gives the waiting version of a function that has one" do
      assert render_ported_functions([{String, :replace, 3}], "/my_dir").entries ==
               ~s'[\n  ["String", "replace/3", "public", PortedElixirString["replace/3"], PortedElixirString["replace@async/3"]],\n]'
    end

    test "marks a private function" do
      assert render_ported_functions([{String.Unicode, :case_context, 1}], "/my_dir").entries ==
               ~s'[\n  ["String.Unicode", "case_context/1", "private", PortedElixirStringUnicode["case_context/1"]],\n]'
    end

    test "renders an empty list and no import for no functions" do
      assert render_ported_functions([], "/my_dir") == %{entries: "[]", import_statements: ""}
    end
  end

  describe "render_rules/1" do
    # A server sends these to a client built with other rules, so they keep the values a rule
    # compares a server-only attribute with off the wire as the bundle does.
    test "leaves off the values a rule compares a server-only attribute with" do
      rules_json =
        render_rules([
          Hologram.CompilerTest.BakedSecretBoard,
          Hologram.CompilerTest.BakedSecretNote,
          Hologram.CompilerTest.BakedSecretTag
        ])

      assert String.contains?(rules_json, ~s/{"server":true}/)
      refute String.contains?(rules_json, "secret-")
    end

    # A client swaps these in for the rules its bundle was built with, so an entry reads the way the
    # bundle spells it.
    test "renders the entry of a type declaring rules the way a build bakes it" do
      put_derived_definitions([Entity42])

      label = "Hologram.Test.Fixtures.Entity.Module42"

      assert without_terms(decoded_rules([Entity42])[label]) ==
               without_terms(baked_model([Entity42])[label])
    end

    # The browser walks a set's chain through these types' entries to judge one change, though
    # neither declares a rule or a role and the rule's planned form reads neither.
    test "includes the types only a condition on the row after a change reads" do
      rules = decoded_rules([ExactOnlyTask, ExactOnlyProject, ExactOnlyMember])

      assert Map.has_key?(rules, inspect(ExactOnlyProject))
      assert Map.has_key?(rules, inspect(ExactOnlyMember))
    end

    # The runtime script spells them as JavaScript, and a sync frame carries JSON.
    test "serializes the terms among the defaults" do
      entry = decoded_rules([Entity13])["Hologram.Test.Fixtures.Entity.Module13"]

      assert entry["defaults"] == %{"public" => serialized(false)}
    end

    test "leaves out the default of a server-only attribute" do
      entity_type = Hologram.CompilerTest.BakedServerOnlyDefault
      entry = decoded_rules([entity_type])[inspect(entity_type)]

      assert entry["defaults"] == %{"label" => serialized("label-default")}
    end

    test "serializes the terms among the constraints" do
      entry = decoded_rules([Entity47])["Hologram.Test.Fixtures.Entity.Module47"]

      assert entry["constraints"] == %{
               "count" => %{"min" => serialized(1)},
               "email" => %{
                 "format" => %{
                   "opts" => serialized([:dotall, {:newline, :anycrlf}]),
                   "parsed" => [0, [[25, "skipsStartInsideCrlf"], "@"]],
                   "source" => "@"
                 },
                 "min_length" => 1,
                 "optional" => true
               }
             }
    end

    test "carries the parsed form of a format, unless the parser doesn't handle it" do
      entity_type = Hologram.CompilerTest.BakedFormats
      constraints = decoded_rules([entity_type])[inspect(entity_type)]["constraints"]

      assert constraints["unicode"]["format"] == %{
               "opts" => serialized(Regex.opts(~r/é\d+/u)),
               "parsed" => [0, ["é", [2, 1, nil, 0, [5, "d", 0]]]],
               "source" => "é\\d+"
             }

      assert constraints["callout"]["format"] == %{
               "opts" => serialized([]),
               "source" => "a(?C1)b"
             }
    end

    # The bound a key puts on its strings is the server's to work out, so a frame carries it
    # like the runtime script does.
    test "carries the byte bound a key puts on its strings" do
      entry = decoded_rules([Entity53])["Hologram.Test.Fixtures.Entity.Module53"]

      assert entry["constraints"] == %{
               "a" => %{"max_bytes" => 1335, "min_length" => 1, "optional" => true},
               "b" => %{"max_bytes" => 1335, "min_length" => 1, "optional" => true},
               "c" => %{"max_bytes" => 2657, "min_length" => 1, "optional" => true},
               "d" => %{"max_bytes" => 886, "min_length" => 1, "optional" => true},
               "e" => %{"max_bytes" => 886, "min_length" => 1, "optional" => true},
               "f" => %{"max_bytes" => 886, "min_length" => 1, "optional" => true},
               "flag" => %{"optional" => true},
               "held_at" => %{"optional" => true},
               "kind" => %{"optional" => true},
               "slug" => %{
                 "max_bytes" => 2673,
                 "min_length" => 1,
                 "optional" => true,
                 "unique" => true
               },
               "title" => %{"min_length" => 1, "optional" => true}
             }
    end

    test "leaves out the constraints of a server-only attribute" do
      entity_type = Hologram.CompilerTest.BakedServerOnlyConstraints
      entry = decoded_rules([entity_type])[inspect(entity_type)]

      assert entry["constraints"] == %{
               "label" => %{"max_length" => 10, "min_length" => 1},
               "slug" => %{"max_bytes" => 1335, "min_length" => 1}
             }
    end

    # A client boxing a row of a type the bundle never held reads the type's entry.
    test "renders a type an inverse of a rendered type leads to" do
      rules = decoded_rules([Entity44, Entity46])

      assert Map.keys(rules) == [
               "Hologram.Test.Fixtures.Entity.Module44",
               "Hologram.Test.Fixtures.Entity.Module46"
             ]
    end

    # Rules a deploy added can read a type the client's bundle never held, and the client needs its
    # entry to box a row of it and follow a path to it.
    test "renders a type declaring no rule or role that a rule reads through a relationship" do
      label = "Hologram.Test.Fixtures.Entity.Module44"

      assert without_terms(decoded_rules([Entity44, Entity45])[label]) ==
               without_terms(baked_model([Entity44, Entity45])[label])
    end

    # A type declaring no rule and no role is one the client reads as the server's default deny, by
    # finding no entry for it.
    test "leaves out a type declaring no rule and no role that no rule reads" do
      assert decoded_rules([Entity4]) == %{}
    end

    # The grant store's rules are the framework's, baked into every build whose model has one.
    test "renders the grant store's entry when the model holds it" do
      label = "Hologram.Auth.RoleGrant"
      rules = decoded_rules([RoleGrant])

      assert Map.keys(rules) == [label]
      assert without_terms(rules[label]) == without_terms(baked_model([RoleGrant])[label])
    end

    # A model with no user entity type has no grant store, and a client of it holds no grant rows.
    test "leaves the grant store out of a model without one" do
      assert decoded_rules([]) == %{}
    end
  end

  describe "resolve_derived_definitions/2" do
    test "resolves definitions natively and by walking the query builders they call" do
      assert resolve_derived_definitions([Entity35, Entity33], PLT.start()) == %{
               definitions: %{
                 {Entity33, :channel_name} => {:name, [:channel, :name]},
                 {Entity33, :later_count} =>
                   {:query,
                    %Query{
                      cardinality: :count,
                      entity: Entity33,
                      filter: [{:position, :>, {:attribute, {:outer, 1, :position}}}],
                      source: {Entity33, [:channel, :messages]}
                    }},
                 {Entity33, :tier} => {:value, :low},
                 {Entity35, :channel_name} => {:name, [:channel, :name]},
                 {Entity35, :latest} =>
                   {:query,
                    %Query{
                      entity: Entity33,
                      sort: [position: :desc, id: :asc],
                      source: {Entity35, [:channel, :messages]},
                      take: 1
                    }},
                 {Entity35, :recent} =>
                   {:query,
                    %Query{
                      entity: Entity33,
                      sort: [position: :desc, id: :asc],
                      source: {Entity35, [:channel, :messages]},
                      take: 2
                    }}
               },
               read_modules: [DerivedModule2, Entity35]
             }
    end

    test "resolves definitions calling query builders of the entity type's own" do
      assert resolve_derived_definitions([Entity43], PLT.start()) == %{
               definitions: %{
                 {Entity43, :piped_recent} =>
                   {:query,
                    %Query{
                      entity: Entity33,
                      sort: [position: :asc, id: :asc],
                      source: {Entity43, [:channel, :messages]},
                      take: 1
                    }},
                 {Entity43, :recent} =>
                   {:query,
                    %Query{
                      entity: Entity33,
                      sort: [position: :asc, id: :asc],
                      source: {Entity43, [:channel, :messages]},
                      take: 2
                    }},
                 {Entity43, :unread} =>
                   {:query,
                    %Query{
                      entity: Entity33,
                      filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                      sort: [position: :asc, id: :asc],
                      source: {Entity43, [:channel, :messages]}
                    }}
               },
               read_modules: [Entity43]
             }
    end

    test "names no read module when no derived field calls a query builder" do
      assert %{definitions: definitions, read_modules: []} =
               resolve_derived_definitions([Entity33], PLT.start())

      assert definitions[{Entity33, :tier}] == {:value, :low}
    end

    test "resolves nothing for entity types declaring no derived field" do
      assert resolve_derived_definitions([Entity1, Entity2], PLT.start()) == %{
               definitions: %{},
               read_modules: []
             }
    end
  end

  describe "restore_module_infos/2" do
    test "deletes an entry the update added" do
      plt = PLT.start()
      editable_beams = [{Hologram.Reflection, :code.which(Hologram.Reflection)}]

      {_diff, _changed?, previous_infos} =
        patch_module_info_plt!(plt, nil, MapSet.new(), editable_beams, MapSet.new())

      assert PLT.get_all(plt) != %{}

      assert restore_module_infos(plt, previous_infos) == plt
      assert PLT.get_all(plt) == %{}
    end

    test "puts back an entry the update removed" do
      old_infos = %{removed_module: %{digest: "removed"}}
      plt = PLT.start(items: Map.to_list(old_infos))

      {_diff, _changed?, previous_infos} =
        patch_module_info_plt!(plt, nil, MapSet.new([:removed_module]), [], MapSet.new())

      assert PLT.get_all(plt) != old_infos

      restore_module_infos(plt, previous_infos)

      assert PLT.get_all(plt) == old_infos
    end

    test "puts back an entry the update replaced" do
      beam_path = :code.which(Hologram.Reflection)
      old_infos = %{Hologram.Reflection => %{Reflection.beam_info(beam_path) | digest: 1}}
      plt = PLT.start(items: Map.to_list(old_infos))

      {_diff, _changed?, previous_infos} =
        patch_module_info_plt!(
          plt,
          nil,
          MapSet.new([Hologram.Reflection]),
          [{Hologram.Reflection, beam_path}],
          MapSet.new([Hologram.Reflection])
        )

      assert PLT.get_all(plt) != old_infos

      restore_module_infos(plt, previous_infos)

      assert PLT.get_all(plt) == old_infos
    end
  end

  describe "runtime_changed?/4" do
    setup do
      kept_runtime = %{
        app_versions: [hologram: "1.0.0"],
        bundle_info: %{digest: "a"},
        eager_mfas: [{Module1, :fun_1, 0}],
        error_mfas: [{Module1, :fun_2, 0}],
        js_binding_modules: MapSet.new([Module1])
      }

      [kept_runtime: kept_runtime]
    end

    test "false when nothing differs", %{kept_runtime: kept_runtime} do
      refute runtime_changed?(
               kept_runtime,
               kept_runtime,
               kept_runtime.js_binding_modules,
               kept_runtime.app_versions
             )
    end

    test "true when there is no kept runtime", %{kept_runtime: kept_runtime} do
      assert runtime_changed?(
               nil,
               kept_runtime,
               kept_runtime.js_binding_modules,
               kept_runtime.app_versions
             )
    end

    test "true when the eager MFAs differ", %{kept_runtime: kept_runtime} do
      assert runtime_changed?(
               kept_runtime,
               %{kept_runtime | eager_mfas: [{Module2, :fun_1, 0}]},
               kept_runtime.js_binding_modules,
               kept_runtime.app_versions
             )
    end

    test "true when the error MFAs differ", %{kept_runtime: kept_runtime} do
      assert runtime_changed?(
               kept_runtime,
               %{kept_runtime | error_mfas: [{Module2, :fun_2, 0}]},
               kept_runtime.js_binding_modules,
               kept_runtime.app_versions
             )
    end

    test "true when the JS binding modules differ", %{kept_runtime: kept_runtime} do
      assert runtime_changed?(
               kept_runtime,
               kept_runtime,
               MapSet.new([Module2]),
               kept_runtime.app_versions
             )
    end

    test "true when the app versions differ", %{kept_runtime: kept_runtime} do
      assert runtime_changed?(
               kept_runtime,
               kept_runtime,
               kept_runtime.js_binding_modules,
               hologram: "1.0.1"
             )
    end
  end

  describe "validate_operations!/3" do
    # Entity13's lines carry the names :publish, :triage and :unlink, with roles :editor and
    # :owner; PolicyEntity's carry :archive and :publish, with :editor, :maintainer, :owner and
    # :viewer - so the build's vocabulary is the framework's seven plus four, and its roles four.
    @declaring_model [Entity13, PolicyEntity]

    defp single_ask_plt(operation) do
      asker_plt("""
      defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
        def f(user, entity), do: Hologram.Auth.can?(user, #{operation}, entity)
      end
      """)
    end

    # Without the ask found first, a check that reads nothing would pass too.
    defp assert_operation_accepted(entity_types, ir_plt) do
      info_plt = asker_info_plt()

      assert [%{mfa: {@asker, :f, _arity}}] = operation_asks(info_plt, ir_plt)
      assert validate_operations!(entity_types, info_plt, ir_plt) == :ok
    end

    test "doesn't raise for a framework operation on a model declaring nothing" do
      assert_operation_accepted([Entity1], single_ask_plt(":read"))
    end

    # An app with no entity type at all - the umbrella test app's shape - still has the framework's
    # own asks judged, Hologram.WriteBatch asking :read among them.
    test "doesn't raise for a framework operation when the build has no entity type" do
      assert_operation_accepted([], single_ask_plt(":read"))
    end

    test "doesn't raise for an operation some entity type declares" do
      assert_operation_accepted(@declaring_model, single_ask_plt(":triage"))
    end

    test "doesn't raise for a role tuple naming a role some entity type declares" do
      assert_operation_accepted(
        @declaring_model,
        single_ask_plt("{:grant_role, :viewer}")
      )
    end

    test "doesn't raise for a computed operation" do
      plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def f(user, operation, entity), do: Hologram.Auth.can?(user, operation, entity)
        end
        """)

      assert_operation_accepted([Entity1], plt)
    end

    test "doesn't raise for an update tuple naming a field some entity type's update sets" do
      assert_operation_accepted(@declaring_model, single_ask_plt("{:update, :title}"))
    end

    test "doesn't raise for an update list naming fields some entity types' updates set" do
      assert_operation_accepted(
        @declaring_model,
        single_ask_plt("{:update, [:title, :author]}")
      )
    end

    test "doesn't raise for an update list holding a computed field" do
      plt =
        asker_plt(~S"""
        defmodule Hologram.Test.Fixtures.Compiler.OperationAsker do
          def f(user, field, entity), do: Hologram.Auth.can?(user, {:update, [:title, field]}, entity)
        end
        """)

      assert_operation_accepted(@declaring_model, plt)
    end

    test "doesn't raise for an update list holding a literal that is not an atom" do
      assert_operation_accepted(
        @declaring_model,
        single_ask_plt(~s({:update, [:title, "x"]}))
      )
    end

    test "doesn't raise for a grant lifecycle tuple naming a list of roles" do
      assert_operation_accepted(
        @declaring_model,
        single_ask_plt("{:grant_role, [:editr]}")
      )
    end

    test "raises on an update tuple naming a field no entity type's update sets" do
      expected_msg =
        "unknown field :titel in {:update, :titel} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - no entity type has a field an update sets by that name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          @declaring_model,
          asker_info_plt(),
          single_ask_plt("{:update, :titel}")
        )
      end
    end

    test "raises on an update tuple naming nil as its field" do
      expected_msg =
        "unknown field nil in {:update, nil} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - no entity type has a field an update sets by that name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(@declaring_model, asker_info_plt(), single_ask_plt("{:update, nil}"))
      end
    end

    test "raises on an update list naming nil among its fields" do
      expected_msg =
        "unknown field nil in {:update, [:title, nil, :titel]} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - no entity type has a field an update sets by that name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          @declaring_model,
          asker_info_plt(),
          single_ask_plt("{:update, [:title, nil, :titel]}")
        )
      end
    end

    test "raises on an update list naming a field no entity type's update sets" do
      expected_msg =
        "unknown field :parent_id in {:update, [:title, :parent_id]} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - no entity type has a field an update sets by that name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          @declaring_model,
          asker_info_plt(),
          single_ask_plt("{:update, [:title, :parent_id]}")
        )
      end
    end

    test "raises on an update list naming no field" do
      expected_msg =
        "unknown operation {:update, []} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - {:update, fields} names at least one field"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(@declaring_model, asker_info_plt(), single_ask_plt("{:update, []}"))
      end
    end

    test "doesn't raise for a literal :dynamic an allow line carries as its name" do
      defmodule DynamicNameFixture do
        use Hologram.Entity

        allow :delete, as: :dynamic
      end

      assert_operation_accepted([DynamicNameFixture], single_ask_plt(":dynamic"))
    end

    test "raises on a literal :dynamic no allow line carries" do
      expected_msg =
        "unknown operation :dynamic in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; the names this build's allow lines carry are :archive, :publish, :triage and :unlink"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(@declaring_model, asker_info_plt(), single_ask_plt(":dynamic"))
      end
    end

    test "raises on an atom that is neither a framework operation nor a name" do
      expected_msg =
        "unknown operation :publsh in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; the names this build's allow lines carry are :archive, :publish, :triage and :unlink"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(@declaring_model, asker_info_plt(), single_ask_plt(":publsh"))
      end
    end

    test "raises on an operation when no allow line in the model carries a name" do
      expected_msg =
        "unknown operation :publsh in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; no allow line in this build carries a name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!([Entity1], asker_info_plt(), single_ask_plt(":publsh"))
      end
    end

    test "raises on an operation when the allow lines in the model carry one name" do
      expected_msg =
        "unknown operation :publsh in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; the name this build's allow lines carry is :archive"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          [Hologram.Test.Fixtures.Policy.Module4],
          asker_info_plt(),
          single_ask_plt(":publsh")
        )
      end
    end

    test "doesn't raise for a job operation when the model has a job type" do
      assert_operation_accepted([Entity1, JobModule1], single_ask_plt(":cancel"))
    end

    test "raises on a job operation when the model has no job type" do
      expected_msg =
        "unknown operation :cancel in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; no allow line in this build carries a name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!([Entity1], asker_info_plt(), single_ask_plt(":cancel"))
      end
    end

    test "leaves a job operation out of the names when only job types bring it" do
      expected_msg =
        "unknown operation :publsh in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; no allow line in this build carries a name"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!([JobModule1], asker_info_plt(), single_ask_plt(":publsh"))
      end
    end

    test "lists a job operation among the names when a line of another type carries it" do
      defmodule CancelNameFixture do
        use Hologram.Entity

        allow :update, as: :cancel
      end

      expected_msg =
        "unknown operation :publsh in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - it is neither a framework operation nor a name an allow line carries; the name this build's allow lines carry is :cancel"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          [CancelNameFixture, JobModule1],
          asker_info_plt(),
          single_ask_plt(":publsh")
        )
      end
    end

    test "raises on a tuple whose name is not a grant lifecycle operation" do
      expected_msg =
        "unknown operation {:publish, :editor} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          @declaring_model,
          asker_info_plt(),
          single_ask_plt("{:publish, :editor}")
        )
      end
    end

    test "raises on a role tuple naming a role no entity type declares" do
      expected_msg =
        "unknown role :editr in {:grant_role, :editr} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - declared roles are: :editor, :maintainer, :owner, :viewer"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          @declaring_model,
          asker_info_plt(),
          single_ask_plt("{:grant_role, :editr}")
        )
      end
    end

    test "raises on a role tuple when no entity type declares a role" do
      expected_msg =
        "unknown role :editor in {:revoke_role, :editor} in Hologram.Test.Fixtures.Compiler.OperationAsker.f/2 (line 2) - no entity type declares a role"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_operations!(
          [Entity1],
          asker_info_plt(),
          single_ask_plt("{:revoke_role, :editor}")
        )
      end
    end
  end

  describe "validate_prop_usages/2" do
    test "doesn't raise when every required prop is written at the usage" do
      plt = PLT.put(PLT.start(), Module32, IR.for_module(Module32))

      assert validate_prop_usages([Module32], plt) == %{Module32 => MapSet.new([Module31])}
    end

    test "raises when a required prop is missing from the usage" do
      # The offending usage is built as IR rather than as a file fixture, because a file fixture
      # would raise in the compile.hologram Mix task tests, which compile the whole project.
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module31, [{"label", [text: "abc"]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module32, module_ir_with_template(ir))

      expected_msg =
        "component Hologram.Test.Fixtures.Compiler.Module31 is missing required prop " <>
          ~s/"size" in Hologram.Test.Fixtures.Compiler.Module32's template/

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_prop_usages([Module32], plt)
      end
    end

    test "doesn't raise when the usage carries a spread" do
      plt = PLT.put(PLT.start(), Module34, IR.for_module(Module34))

      assert validate_prop_usages([Module34], plt) == %{Module34 => MapSet.new([Module31])}
    end

    test "doesn't raise when the required prop is sourced from context" do
      plt = PLT.put(PLT.start(), Module36, IR.for_module(Module36))

      assert validate_prop_usages([Module36], plt) == %{Module36 => MapSet.new([Module35])}
    end

    # A component node is an ordinary 4-tuple, so code outside the template can hold one without any
    # template rendering it.
    test "ignores a component tuple returned by a non-template function" do
      plt = PLT.put(PLT.start(), Module40, IR.for_module(Module40))

      # Nor is it counted among the modules the template uses.
      assert validate_prop_usages([Module40], plt) == %{Module40 => MapSet.new()}
    end

    test "skips modules that are not in the IR PLT" do
      assert validate_prop_usages([Module32], PLT.start()) == %{Module32 => MapSet.new()}
    end

    test "returns the modules each given template uses" do
      plt =
        PLT.start()
        |> PLT.put(Module32, IR.for_module(Module32))
        |> PLT.put(Module38, IR.for_module(Module38))

      assert validate_prop_usages([Module32, Module38], plt) == %{
               Module32 => MapSet.new([Module31]),
               Module38 => MapSet.new([Module37])
             }
    end

    test "doesn't raise when a written value is in the prop's :values list" do
      plt = PLT.put(PLT.start(), Module38, IR.for_module(Module38))

      assert validate_prop_usages([Module38], plt) == %{Module38 => MapSet.new([Module37])}
    end

    test "raises when a literal expression value is not in the prop's :values list" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module37, [{"size", [expression: {:huge}]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      expected_msg =
        ~s/prop "size" of component Hologram.Test.Fixtures.Compiler.Module37 must be one of / <>
          "[:small, :large], got: :huge, " <>
          "in Hologram.Test.Fixtures.Compiler.Module38's template"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_prop_usages([Module38], plt)
      end
    end

    test "raises when a text value is not in the prop's :values list" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module37, [{"label", [text: "nope"]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      expected_msg =
        ~s/prop "label" of component Hologram.Test.Fixtures.Compiler.Module37 must be one of / <>
          ~s/["abc", "xyz"], got: "nope", / <>
          "in Hologram.Test.Fixtures.Compiler.Module38's template"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_prop_usages([Module38], plt)
      end
    end

    test "raises for a value written at a usage that also carries a spread" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module37, [{"size", [expression: {:huge}]}, {:spread, {vars.props}}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      expected_msg =
        ~s/prop "size" of component Hologram.Test.Fixtures.Compiler.Module37 must be one of / <>
          "[:small, :large], got: :huge, " <>
          "in Hologram.Test.Fixtures.Compiler.Module38's template"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_prop_usages([Module38], plt)
      end
    end

    test "raises when a composite literal value is not in the prop's :values list" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module39, [{"size", [expression: {[:huge]}]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      expected_msg =
        ~s/prop "size" of component Hologram.Test.Fixtures.Compiler.Module39 must be one of / <>
          "[[:small], [:large]], got: [:huge], " <>
          "in Hologram.Test.Fixtures.Compiler.Module38's template"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_prop_usages([Module38], plt)
      end
    end

    test "doesn't raise when a composite literal value is in the prop's :values list" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module39, [{"size", [expression: {[:small]}]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      assert validate_prop_usages([Module38], plt) == %{Module38 => MapSet.new([Module39])}
    end

    # One expression anywhere inside makes the whole composite unknowable until it runs.
    test "doesn't raise when a composite value holds an expression" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module39, [{"size", [expression: {[vars.x]}]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      assert validate_prop_usages([Module38], plt) == %{Module38 => MapSet.new([Module39])}
    end

    test "doesn't raise when the value is not known at compile time" do
      ir =
        IR.for_code(
          ~s/[{:component, Hologram.Test.Fixtures.Compiler.Module37, [{"size", [expression: {vars.x}]}], []}]/,
          %Context{}
        )

      plt = PLT.put(PLT.start(), Module38, module_ir_with_template(ir))

      assert validate_prop_usages([Module38], plt) == %{Module38 => MapSet.new([Module37])}
    end
  end

  describe "usable_bundle?/2" do
    setup do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "usable_bundle_2"])
      clean_dir(static_dir)

      bundle_path = Path.join(static_dir, "page-kept.js")
      File.write!(bundle_path, "bundle")
      File.write!(bundle_path <> ".gz", "gzip copy")
      File.write!(bundle_path <> ".map", "map")

      bundle_info = %{
        static_bundle_path: bundle_path,
        static_source_map_path: bundle_path <> ".map"
      }

      [bundle_info: bundle_info, static_dir: static_dir]
    end

    test "a bundle, its gzip copy and its source map on disk in the given static dir", %{
      bundle_info: bundle_info,
      static_dir: static_dir
    } do
      assert usable_bundle?(bundle_info, static_dir)
    end

    test "a bundle whose file is gone", %{bundle_info: bundle_info, static_dir: static_dir} do
      File.rm!(bundle_info.static_bundle_path)

      refute usable_bundle?(bundle_info, static_dir)
    end

    test "a bundle whose gzip copy is gone", %{bundle_info: bundle_info, static_dir: static_dir} do
      File.rm!(bundle_info.static_bundle_path <> ".gz")

      refute usable_bundle?(bundle_info, static_dir)
    end

    test "a bundle whose source map is gone", %{bundle_info: bundle_info, static_dir: static_dir} do
      File.rm!(bundle_info.static_source_map_path)

      refute usable_bundle?(bundle_info, static_dir)
    end

    test "a bundle in another static dir", %{bundle_info: bundle_info} do
      refute usable_bundle?(bundle_info, "/other/static")
    end
  end

  describe "usable_page_bundles?/2" do
    setup do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "usable_page_bundles_2"])
      clean_dir(static_dir)

      [page_bundle_info, shared_bundle_info] =
        for bundle_name <- ["page-kept", "chunk-kept"] do
          bundle_path = Path.join(static_dir, bundle_name <> ".js")
          File.write!(bundle_path, "bundle")
          File.write!(bundle_path <> ".gz", "gzip copy")
          File.write!(bundle_path <> ".map", "map")

          %{static_bundle_path: bundle_path, static_source_map_path: bundle_path <> ".map"}
        end

      page_state = %{
        bundle_info: page_bundle_info,
        shared_bundle_infos: %{"key" => shared_bundle_info}
      }

      [
        page_bundle_info: page_bundle_info,
        page_state: page_state,
        shared_bundle_info: shared_bundle_info,
        static_dir: static_dir
      ]
    end

    test "a page whose bundle and shared files are all there", context do
      assert usable_page_bundles?(context.page_state, context.static_dir)
    end

    test "a page that shares no code", context do
      page_state = %{context.page_state | shared_bundle_infos: %{}}

      assert usable_page_bundles?(page_state, context.static_dir)
    end

    test "a page whose bundle is gone", context do
      File.rm!(context.page_bundle_info.static_bundle_path)

      refute usable_page_bundles?(context.page_state, context.static_dir)
    end

    test "a page with a shared file gone", context do
      File.rm!(context.shared_bundle_info.static_bundle_path)

      refute usable_page_bundles?(context.page_state, context.static_dir)
    end
  end

  test "uses_file_system?/1" do
    assert uses_file_system?([{Module22, :my_fun, 0}, {:file, :read_file, 1}])

    # It waits for a promise too, but doesn't use the class.
    refute uses_file_system?([{Module22, :my_fun, 0}, {:file, :altname, 1}])
  end

  describe "validate_page_modules/2" do
    # An error page's module info PLT entry. Nothing is asked from the page, so it needs no module.
    defp error_page_entry(module, statuses) do
      info = %{
        route: nil,
        error_statuses: statuses,
        layout_module: Hologram.Test.Fixtures.LayoutFixture
      }

      {module, info}
    end

    # The module info PLT entries of the given pages: the fixture PLT's for file fixtures, and the
    # given ones for pages defined in a test, which are compiled without debug info.
    defp page_module_info_plt(module_info_plt, file_pages, inline_entries) do
      file_entries = Enum.map(file_pages, &{&1, PLT.get!(module_info_plt, &1)})

      PLT.start(items: file_entries ++ inline_entries)
    end

    test "doesn't raise any error if all pages have a route and a layout specified", %{
      module_info_plt: module_info_plt
    } do
      plt = page_module_info_plt(module_info_plt, [Module9, Module11], [])

      assert validate_page_modules([Module9, Module11], plt) == :ok
    end

    test "raises error if any of the pages doesn't have a route specified", %{
      module_info_plt: module_info_plt
    } do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture1 do
        use Hologram.Page

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template do
          ~HOLO""
        end
      end

      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {InlinePageModuleFixture1,
           %{route: nil, error_statuses: nil, layout_module: Hologram.Test.Fixtures.LayoutFixture}}
        ])

      expected_msg =
        "page 'Hologram.CompilerTest.InlinePageModuleFixture1' doesn't have a route specified (use the route/1 macro to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, InlinePageModuleFixture1], plt)
      end
    end

    test "raises error if any of the pages doesn't have a layout specified", %{
      module_info_plt: module_info_plt
    } do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture2 do
        use Hologram.Page

        route "/hologram-compilertest-inline-page-module-fixture-2"

        @impl Page
        def template do
          ~HOLO""
        end
      end

      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {InlinePageModuleFixture2,
           %{
             route: "/hologram-compilertest-inline-page-module-fixture-2",
             error_statuses: nil,
             layout_module: nil
           }}
        ])

      expected_msg =
        "page 'Hologram.CompilerTest.InlinePageModuleFixture2' doesn't have a layout module specified (use the layout/1 macro to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, InlinePageModuleFixture2], plt)
      end
    end

    test "raises error if any of the pages has a route that is not a string", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: :admin,
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        "page 'Hologram.Test.Fixtures.Compiler.Module9' has a route that is not a string: :admin (pass a string to the route/1 macro to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "raises error if any of the pages has a route with an empty segment in the middle", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: "/admin//users",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with an empty segment: "/admin//users" (remove the extra slash to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "raises error if any of the pages has a route starting with a double slash", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [], [
          {Module9,
           %{
             route: "//admin",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with an empty segment: "//admin" (remove the extra slash to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module9], plt)
      end
    end

    test "raises error if any of the pages has a route with a single dot segment", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: "/admin/./users",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with a dot segment: "/admin/./users" (browsers remove . and .. segments from the path, percent-encoded or not, so the page could never be opened - remove or rename the segment to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "raises error if any of the pages has a route with a double dot segment", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: "/admin/../users",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with a dot segment: "/admin/../users" (browsers remove . and .. segments from the path, percent-encoded or not, so the page could never be opened - remove or rename the segment to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "raises error if any of the pages has a route with a percent-encoded dot segment", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: "/admin/.%2e/users",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with a dot segment: "/admin/.%2e/users" (browsers remove . and .. segments from the path, percent-encoded or not, so the page could never be opened - remove or rename the segment to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "raises error if any of the pages has a route ending with a dot segment", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [Module11], [
          {Module9,
           %{
             route: "/admin/%2E",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      expected_msg =
        ~s{page 'Hologram.Test.Fixtures.Compiler.Module9' has a route with a dot segment: "/admin/%2E" (browsers remove . and .. segments from the path, percent-encoded or not, so the page could never be opened - remove or rename the segment to fix it)}

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([Module11, Module9], plt)
      end
    end

    test "accepts a route with segments that only resemble dot segments", %{
      module_info_plt: module_info_plt
    } do
      plt =
        page_module_info_plt(module_info_plt, [], [
          {Module9,
           %{
             route: "/.well-known/..a/.../a%2E",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      assert validate_page_modules([Module9], plt) == :ok
    end

    test "accepts a route with a trailing slash", %{module_info_plt: module_info_plt} do
      plt =
        page_module_info_plt(module_info_plt, [], [
          {Module9,
           %{
             route: "/admin/",
             error_statuses: nil,
             layout_module: Hologram.Test.Fixtures.LayoutFixture
           }}
        ])

      assert validate_page_modules([Module9], plt) == :ok
    end

    test "accepts the root route", %{module_info_plt: module_info_plt} do
      plt =
        page_module_info_plt(module_info_plt, [], [
          {Module9,
           %{route: "/", error_statuses: nil, layout_module: Hologram.Test.Fixtures.LayoutFixture}}
        ])

      assert validate_page_modules([Module9], plt) == :ok
    end

    test "asks the page for a route built at runtime, and accepts a string", %{
      module_info_plt: module_info_plt
    } do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture3 do
        use Hologram.Page

        @prefix "hologram-compilertest"

        route "/#{@prefix}/inline-page-module-fixture-3"

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template do
          ~HOLO""
        end
      end

      plt =
        page_module_info_plt(module_info_plt, [], [
          {InlinePageModuleFixture3,
           %{route: nil, error_statuses: nil, layout_module: Hologram.Test.Fixtures.LayoutFixture}}
        ])

      assert validate_page_modules([InlinePageModuleFixture3], plt) == :ok
    end

    test "raises error if a route built at runtime is not a string", %{
      module_info_plt: module_info_plt
    } do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture4 do
        use Hologram.Page

        route String.to_existing_atom("admin")

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template do
          ~HOLO""
        end
      end

      plt =
        page_module_info_plt(module_info_plt, [], [
          {InlinePageModuleFixture4,
           %{route: nil, error_statuses: nil, layout_module: Hologram.Test.Fixtures.LayoutFixture}}
        ])

      expected_msg =
        "page 'Hologram.CompilerTest.InlinePageModuleFixture4' has a route that is not a string: :admin (pass a string to the route/1 macro to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([InlinePageModuleFixture4], plt)
      end
    end

    test "accepts an error page without a route" do
      plt =
        PLT.start(items: [error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage1, [404])])

      assert validate_page_modules([Hologram.Test.Fixtures.Compiler.ErrorPage1], plt) == :ok
    end

    test "accepts error pages that name different statuses, :any among them" do
      entries = [
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage1, [401, 404]),
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage2, [403]),
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage3, :any)
      ]

      plt = PLT.start(items: entries)
      page_modules = Enum.map(entries, fn {module, _info} -> module end)

      assert validate_page_modules(page_modules, plt) == :ok
    end

    test "raises error if an error page doesn't have a layout specified" do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture5 do
        use Hologram.ErrorPage

        status 404

        @impl Page
        def template do
          ~HOLO""
        end
      end

      plt =
        PLT.start(
          items: [
            {InlinePageModuleFixture5, %{route: nil, error_statuses: [404], layout_module: nil}}
          ]
        )

      expected_msg =
        "page 'Hologram.CompilerTest.InlinePageModuleFixture5' doesn't have a layout module specified (use the layout/1 macro to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([InlinePageModuleFixture5], plt)
      end
    end

    test "raises error if two error pages name the same status, the same one in any order" do
      entries = [
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage1, [403, 404, 410]),
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage2, [404, 410])
      ]

      plt = PLT.start(items: entries)
      page_modules = Enum.map(entries, fn {module, _info} -> module end)

      expected_msg =
        "error pages 'Hologram.Test.Fixtures.Compiler.ErrorPage1' and 'Hologram.Test.Fixtures.Compiler.ErrorPage2' name the same status: 404 (leave it in only one of them to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules(page_modules, plt)
      end

      assert_raise Hologram.CompileError, expected_msg, fn ->
        page_modules
        |> Enum.reverse()
        |> validate_page_modules(plt)
      end
    end

    test "asks the page for statuses its entry does not hold" do
      # Inline fixture used, because file fixture would raise error in compile.hologram Mix task tests.
      defmodule InlinePageModuleFixture6 do
        use Hologram.ErrorPage

        status 404

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template do
          ~HOLO""
        end
      end

      error_page = Hologram.Test.Fixtures.Compiler.ErrorPage1

      plt =
        PLT.start(
          items: [
            error_page_entry(InlinePageModuleFixture6, nil),
            error_page_entry(error_page, [404])
          ]
        )

      assert validate_page_modules([InlinePageModuleFixture6], plt) == :ok

      expected_msg =
        "error pages 'Hologram.CompilerTest.InlinePageModuleFixture6' and 'Hologram.Test.Fixtures.Compiler.ErrorPage1' name the same status: 404 (leave it in only one of them to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules([InlinePageModuleFixture6, error_page], plt)
      end
    end

    test "raises error if two error pages name :any" do
      entries = [
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage1, :any),
        error_page_entry(Hologram.Test.Fixtures.Compiler.ErrorPage2, :any)
      ]

      plt = PLT.start(items: entries)
      page_modules = Enum.map(entries, fn {module, _info} -> module end)

      expected_msg =
        "error pages 'Hologram.Test.Fixtures.Compiler.ErrorPage1' and 'Hologram.Test.Fixtures.Compiler.ErrorPage2' name the same status: :any (leave it in only one of them to fix it)"

      assert_raise Hologram.CompileError, expected_msg, fn ->
        validate_page_modules(page_modules, plt)
      end
    end
  end

  describe "write_data_model_bundle!/1" do
    setup do
      static_dir = Path.join([@tmp_dir, "tests", "compiler", "write_data_model_bundle_1"])
      clean_dir(static_dir)

      bundle = data_model_bundle("globalThis.Hologram.sync = {};", [:data_layer], static_dir)

      [bundle: bundle, static_dir: static_dir]
    end

    test "writes the bundle and its gzip copy", %{bundle: bundle} do
      assert write_data_model_bundle!(bundle) == true

      assert File.read!(bundle.static_bundle_path) == bundle.js

      gzip_copy =
        bundle.static_bundle_path
        |> gzip_path()
        |> File.read!()

      assert :zlib.gunzip(gzip_copy) == bundle.js
    end

    test "writes nothing when the bundle and its gzip copy are on disk", %{bundle: bundle} do
      write_data_model_bundle!(bundle)
      File.write!(bundle.static_bundle_path, "kept")

      assert write_data_model_bundle!(bundle) == false
      assert File.read!(bundle.static_bundle_path) == "kept"
    end

    test "writes the bundle again when its gzip copy is gone", %{bundle: bundle} do
      write_data_model_bundle!(bundle)
      gzip_path = gzip_path(bundle.static_bundle_path)
      File.rm!(gzip_path)

      assert write_data_model_bundle!(bundle) == true
      assert File.exists?(gzip_path)
    end

    # The asset path registry names the old bundle until the compile tells it to reload.
    test "leaves the data model bundles it replaces", %{bundle: bundle, static_dir: static_dir} do
      old_bundle_path = Path.join(static_dir, "data-model-AAAAAAAA.js")
      File.write!(old_bundle_path, "old")

      assert write_data_model_bundle!(bundle) == true
      assert File.read!(old_bundle_path) == "old"
    end
  end
end
