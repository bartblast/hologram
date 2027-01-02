defmodule Mix.Tasks.Compile.HologramTest do
  use Hologram.Test.BasicCase, async: false
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, defined_in_minified?: 5]
  import Mix.Tasks.Compile.Hologram

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults
  alias Hologram.Compiler.Cache
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.CompileInputs
  alias Hologram.Compiler.DataModelInputs
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.LibraryIR
  alias Hologram.Compiler.Tracer
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Component.Action
  alias Hologram.Entity
  alias Hologram.Entity.Derived.Validator, as: DerivedValidator
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
  alias Hologram.Migration.History
  alias Hologram.Migration.Loader
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Query
  alias Hologram.Reflection
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3, as: DynamicCallGateModule3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity12, as: ImplEntity12
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity3, as: ImplEntity3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity4, as: ImplEntity4
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity6, as: ImplEntity6
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity7, as: ImplEntity7
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Entity8, as: ImplEntity8
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Helper, as: ImplHelper
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page1, as: ImplPage1
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page6, as: ImplPage6
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Page7, as: ImplPage7
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Protocol, as: ImplProtocol
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Protocol3, as: ImplProtocol3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Protocol4, as: ImplProtocol4
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Struct1, as: ImplStruct1
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Struct3, as: ImplStruct3
  alias Hologram.Test.Fixtures.Compiler.ImplReach.Struct4, as: ImplStruct4
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module155, as: QueryExtractorModule155
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module157, as: QueryExtractorModule157
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53, as: QueryExtractorModule53
  alias Hologram.Test.Fixtures.Component.Module40, as: ComponentModule40
  alias Hologram.Test.Fixtures.Component.Module43, as: ComponentModule43
  alias Hologram.Test.Fixtures.Component.Module54, as: ComponentModule54
  alias Hologram.Test.Fixtures.Component.Module55, as: ComponentModule55
  alias Hologram.Test.Fixtures.Entity.Module1, as: Entity1
  alias Hologram.Test.Fixtures.Entity.Module10, as: Entity10
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2
  alias Hologram.Test.Fixtures.Entity.Module33, as: Entity33
  alias Hologram.Test.Fixtures.Entity.Module36, as: Entity36
  alias Hologram.Test.Fixtures.Entity.Module69, as: Entity69
  alias Hologram.Test.Fixtures.LayoutFixture
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module11
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module12
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module13
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module15
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module16
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module17
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module18
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module19
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module20
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module21
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module22
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module23
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module24
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module25
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module27
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module29
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module3
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module4
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module5
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module7
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module8
  alias Hologram.Test.Fixtures.Page.Module18, as: PageModule18
  alias Hologram.Test.Fixtures.Reflection.Module7, as: ReflectionModule7
  alias Hologram.Test.IncrementalBuild

  # The module is most of the lib suite's serial phase, so CI runs it in jobs of its own, which deal
  # its tests out by line (see lib_compile_task_tests in .github/workflows/ci.yml).
  @moduletag :compile_task

  @lib_js_dir Path.join([Reflection.root_dir(), "assets", "js"])

  # Two processes can run the module's tests at the same time in one checkout, each with a run number
  # of its own (see .github/scripts/compile_task_tests.sh).
  @test_dir Path.join([
              Reflection.tmp_dir(),
              "tests",
              "mix",
              "tasks",
              "compile.hologram",
              "run_#{System.get_env("COMPILE_TASK_TEST_RUN", "1")}"
            ])

  @build_dir Path.join(@test_dir, "build")
  @build_lib_dir Path.join(@test_dir, "build_lib")
  @incremental_snapshot_dir Path.join(@test_dir, "incremental_snapshot")
  @js_fixtures_dir Path.join(@test_dir, "js_fixtures")
  @legacy_bundles_dir Path.join([@test_dir, "app_static", "hologram"])
  @snapshot_build_dir Path.join(@test_dir, "snapshot_build")
  @snapshot_static_dir Path.join(@test_dir, "snapshot_static")
  @static_dir Path.join(@test_dir, "static")
  @tmp_dir Path.join(@test_dir, "tmp")

  @compile_inputs_path Path.join(@build_dir, Reflection.compile_inputs_dump_file_name())
  @data_model_inputs_path Path.join(@build_dir, Reflection.data_model_inputs_dump_file_name())
  @compiler_lock_file_name Reflection.compiler_lock_file_name()
  @lock_path Path.join(@build_dir, @compiler_lock_file_name)

  # The Elixir compile manifest of the :hologram app, the one app with a manifest in the test
  # build lib dir, apart from the fake app of the incremental build test (see @incremental_app).
  @manifest_path Path.join([@build_lib_dir, "hologram", ".mix", "compile.elixir"])
  @manifest_dir Path.dirname(@manifest_path)

  # A fake OTP app whose modules the incremental build test writes, edits and removes while the VM
  # runs, with its beams and its Elixir compile manifest where Mix puts them.
  @incremental_app :hologram_incremental_build
  @incremental_app_dir Path.join(@build_lib_dir, "hologram_incremental_build")
  @incremental_ebin_dir Path.join(@incremental_app_dir, "ebin")
  @incremental_manifest_path Path.join([@incremental_app_dir, ".mix", "compile.elixir"])

  @init_protocol_atom_impl Module.concat(IncrementalBuild.InitProtocol, Atom)

  @pausing_protocol_impl Module.concat(IncrementalBuild.PausingProtocol, Any)

  @waiting_protocol_entity_impl Module.concat(IncrementalBuild.WaitingProtocol, ImplEntity7)
  @waiting_protocol_impl Module.concat(
                           IncrementalBuild.WaitingProtocol,
                           IncrementalBuild.Struct1
                         )

  @waiting_protocol_integer_impl Module.concat(IncrementalBuild.WaitingProtocol, Integer)

  @compile_fixtures_dir Path.join([@fixtures_dir, "mix", "tasks", "compile", "hologram"])

  # The tests write its BEAM file to a dir of their own, which is on the code path only while they run.
  @called_erlang_module :compile_task_test_called_erlang_module
  @erlang_module :compile_task_test_erlang_module

  # An application loaded by the tests of a changed version, and the one module it names.
  @versioned_app :compile_task_test_versioned_app

  # The compiles leave out most of the test project, which is what keeps them cheap: every page, struct
  # type and module left in is paid for by each of the hundreds of compiles the tests make.

  # The fixtures the tests use, and the ones those refer to, by namespace where the tests use all of it.
  # Every other fixture is ignored, so a fixture a new test uses has to be here, with what it refers to.
  # The names are relative to Hologram.Test.Fixtures. A module nested in a listed one is kept with it.
  @kept_fixtures ~w(
    Compiler.DynamicCallGate
    Compiler.ImplReach
    Mix.Tasks.Compile.Hologram
    Compiler.CallGraph.Module9
    Compiler.CallGraph.Module12
    Compiler.CallGraph.Module17
    Compiler.CallGraph.Module18
    Compiler.CallGraph.Module23
    Compiler.CallGraph.Module24
    Compiler.CallGraph.Module25
    Compiler.CallGraph.Module32
    Compiler.CallGraph.Module33
    Compiler.CallGraph.Module34
    Compiler.CallGraph.Module35
    Compiler.CallGraph.Module36
    Compiler.CallGraph.Module37
    Compiler.CallGraph.Module43
    Compiler.CallGraph.Module44
    Compiler.CallGraph.Module51
    Compiler.CallGraph.Module52
    Compiler.CallGraph.Module53
    Compiler.CallGraph.Module54
    Compiler.CallGraph.Module55
    Compiler.CallGraph.Module56
    Compiler.CallGraph.Module57
    Compiler.CallGraph.Module76
    Compiler.CallGraph.Protocol2
    Compiler.Module41
    Compiler.Module47
    Compiler.QueryChains.Module6
    Compiler.QueryChains.Module7
    Compiler.QueryExtractor.Module53
    Compiler.QueryExtractor.Module55
    Compiler.QueryExtractor.Module155
    Compiler.QueryExtractor.Module156
    Compiler.QueryExtractor.Module157
    Component.Module40
    Component.Module43
    Component.Module54
    Component.Module55
    Entity.Module1
    Entity.Module2
    Entity.Module10
    Entity.Module14
    Entity.Module15
    Entity.Module32
    Entity.Module33
    Entity.Module34
    Entity.Module36
    Entity.Module39
    Entity.Module40
    Entity.Module41
    Entity.Module53
    Entity.Module54
    Entity.Module69
    Job.Module5
    LayoutFixture
    Page.Module2
    Page.Module4
    Page.Module5
    Page.Module18
    Page.Module23
    Reflection.Module5
    Reflection.Module7
    Reflection.Module9
    Template.Renderer.Module202
    UI.Link.Module3
  )

  # Every library neither the test pages nor the tests use. LazyHTML stays in, since the regex chunk tests
  # need a struct type whose code makes a regex pattern. Only the test that builds the whole test project
  # leaves these in.
  @ignored_apps [
    :bandit,
    :beam_file,
    :bunt,
    :cc_precompiler,
    :credo,
    :db_connection,
    :decimal,
    :dialyxir,
    :doctor,
    :ecto,
    :ecto_sql,
    :eex,
    :elixir_make,
    :erlex,
    :ex_check,
    :ex_unit,
    :file_system,
    :fine,
    :hpax,
    :html_entities,
    :httpoison,
    :iex,
    :interceptor,
    :jason,
    :logger,
    :mime,
    :mix,
    :mix_audit,
    :mox,
    :nimble_ownership,
    :phoenix,
    :phoenix_pubsub,
    :phoenix_template,
    :plug,
    :plug_crypto,
    :postgrex,
    :sobelow,
    :tesla,
    :thousand_island,
    :uuid,
    :wallaby,
    :web_driver_client,
    :websock,
    :websock_adapter,
    :yaml_elixir
  ]

  # A protocol implementation's name holds its protocol's and its type's, so it can name two fixtures.
  # It's ignored when either is, and kept otherwise.
  @ignored_fixtures [:hologram]
                    |> Reflection.list_candidate_modules()
                    |> Enum.filter(fn module ->
                      [_before | named_fixtures] =
                        module
                        |> inspect()
                        |> String.split("Hologram.Test.Fixtures.")

                      not Enum.all?(named_fixtures, fn named_fixture ->
                        Enum.any?(
                          @kept_fixtures,
                          &String.starts_with?(named_fixture <> ".", &1 <> ".")
                        )
                      end)
                    end)

  @ignored_modules @ignored_apps
                   |> Reflection.list_candidate_modules()
                   |> Enum.concat(@ignored_fixtures)
                   |> MapSet.new()

  # See list_test_pages/0.
  @num_pages Enum.count(Reflection.list_pages(), &(&1 not in @ignored_modules))

  @uncovered_data_model_msg "warning: the data model has changes the migrations and the draft don't cover - run mix holo.db.migrate"

  @stale_data_model_msg "the code changed since the last compile that validated the data model - fix the compile error, if there is one, and save again"

  # An entity type whose attribute and relationship derive the same column. The entity macro
  # refuses that collision while the module compiles, so the entity contract is written by hand
  # here, and the mapping-error test below is what reaches the collision through the compile
  # task. The module sits at this level rather than inside that test so that the contract tests
  # below can read it: a module defined inside a test body exists only once that test has run.
  # It has no beam in any application's ebin directory, so the data model lists it only through
  # the application spec the mapping-error test loads.
  defmodule InvalidMappingEntityFixture do
    defstruct __meta__: %Metadata{},
              created_at: nil,
              id: nil,
              owner: %NotIncluded{__meta__: %{field: :owner}},
              owner_id: nil,
              server_created_at: nil,
              server_created_seq: nil,
              server_updated_at: nil,
              server_updated_seq: nil,
              updated_at: nil

    @spec __attributes__() :: list({atom, atom, keyword})
    def __attributes__, do: [{:owner_id, :string, []}]

    @spec __derived__() :: list({atom, atom | module | list(module), keyword})
    def __derived__, do: []

    @spec __derived_builder_calls__() :: list(atom)
    def __derived_builder_calls__, do: []

    @spec __derived_locations__() :: %{atom => {String.t(), pos_integer}}
    def __derived_locations__, do: %{}

    @spec __inverse_relationships__() :: list({atom, module | list(module), keyword})
    def __inverse_relationships__, do: []

    @spec __is_hologram_entity__() :: boolean
    def __is_hologram_entity__, do: true

    @spec __policies__() :: list({Entity.operation(), term, atom | nil, keyword})
    def __policies__, do: []

    @spec __policy_hints__() :: list(list(Hologram.Query.Stage.name_hint()))
    def __policy_hints__, do: []

    @spec __policy_sources__() :: list(module)
    def __policy_sources__, do: []

    @spec __relationship_locations__() :: %{atom => {String.t(), pos_integer}}
    def __relationship_locations__, do: %{}

    @spec __relationships__() :: list({atom, module | list(module), keyword})
    def __relationships__, do: [{:owner, Entity1, []}]

    @spec __role_declarations__() :: list({atom, keyword, module})
    def __role_declarations__, do: []

    @spec __roles__() :: list({atom, keyword})
    def __roles__, do: []

    @spec __system_attributes__() :: list({atom, atom, keyword})
    def __system_attributes__ do
      [
        {:created_at, :datetime, []},
        {:id, :id, []},
        {:server_created_at, :datetime, []},
        {:server_created_seq, :integer, []},
        {:server_updated_at, :datetime, []},
        {:server_updated_seq, :integer, []},
        {:updated_at, :datetime, []}
      ]
    end

    @spec __uniques__() :: list({list(atom), keyword})
    def __uniques__, do: []

    @spec new(%{optional(atom) => any} | keyword) :: struct
    def new(values \\ []), do: Entity.new(__MODULE__, values)
  end

  # Two entity types whose reference columns derive one plain index name - the plan's collision,
  # which no mapping check sees.
  defmodule PlanCollisionEntityFixture do
    defstruct __meta__: %Metadata{},
              created_at: nil,
              id: nil,
              b_c: %NotIncluded{__meta__: %{field: :b_c}},
              b_c_id: nil,
              server_created_at: nil,
              server_created_seq: nil,
              server_updated_at: nil,
              server_updated_seq: nil,
              updated_at: nil

    @spec __attributes__() :: list({atom, atom, keyword})
    def __attributes__, do: []

    @spec __derived__() :: list({atom, atom | module | list(module), keyword})
    def __derived__, do: []

    @spec __derived_builder_calls__() :: list(atom)
    def __derived_builder_calls__, do: []

    @spec __derived_locations__() :: %{atom => {String.t(), pos_integer}}
    def __derived_locations__, do: %{}

    @spec __inverse_relationships__() :: list({atom, module | list(module), keyword})
    def __inverse_relationships__, do: []

    @spec __is_hologram_entity__() :: boolean
    def __is_hologram_entity__, do: true

    @spec __policies__() :: list({Entity.operation(), term, atom | nil, keyword})
    def __policies__, do: []

    @spec __policy_hints__() :: list(list(Hologram.Query.Stage.name_hint()))
    def __policy_hints__, do: []

    @spec __policy_sources__() :: list(module)
    def __policy_sources__, do: []

    @spec __relationship_locations__() :: %{atom => {String.t(), pos_integer}}
    def __relationship_locations__, do: %{}

    @spec __relationships__() :: list({atom, module | list(module), keyword})
    def __relationships__, do: [{:b_c, Entity1, []}]

    @spec __role_declarations__() :: list({atom, keyword, module})
    def __role_declarations__, do: []

    @spec __roles__() :: list({atom, keyword})
    def __roles__, do: []

    @spec __system_attributes__() :: list({atom, atom, keyword})
    def __system_attributes__ do
      [
        {:created_at, :datetime, []},
        {:id, :id, []},
        {:server_created_at, :datetime, []},
        {:server_created_seq, :integer, []},
        {:server_updated_at, :datetime, []},
        {:server_updated_seq, :integer, []},
        {:updated_at, :datetime, []}
      ]
    end

    @spec __uniques__() :: list({list(atom), keyword})
    def __uniques__, do: []

    @spec new(%{optional(atom) => any} | keyword) :: struct
    def new(values \\ []), do: Entity.new(__MODULE__, values)
  end

  defmodule PlanCollisionEntityFixtureB do
    defstruct __meta__: %Metadata{},
              created_at: nil,
              id: nil,
              c: %NotIncluded{__meta__: %{field: :c}},
              c_id: nil,
              server_created_at: nil,
              server_created_seq: nil,
              server_updated_at: nil,
              server_updated_seq: nil,
              updated_at: nil

    @spec __attributes__() :: list({atom, atom, keyword})
    def __attributes__, do: []

    @spec __derived__() :: list({atom, atom | module | list(module), keyword})
    def __derived__, do: []

    @spec __derived_builder_calls__() :: list(atom)
    def __derived_builder_calls__, do: []

    @spec __derived_locations__() :: %{atom => {String.t(), pos_integer}}
    def __derived_locations__, do: %{}

    @spec __inverse_relationships__() :: list({atom, module | list(module), keyword})
    def __inverse_relationships__, do: []

    @spec __is_hologram_entity__() :: boolean
    def __is_hologram_entity__, do: true

    @spec __policies__() :: list({Entity.operation(), term, atom | nil, keyword})
    def __policies__, do: []

    @spec __policy_hints__() :: list(list(Hologram.Query.Stage.name_hint()))
    def __policy_hints__, do: []

    @spec __policy_sources__() :: list(module)
    def __policy_sources__, do: []

    @spec __relationship_locations__() :: %{atom => {String.t(), pos_integer}}
    def __relationship_locations__, do: %{}

    @spec __relationships__() :: list({atom, module | list(module), keyword})
    def __relationships__, do: [{:c, Entity1, []}]

    @spec __role_declarations__() :: list({atom, keyword, module})
    def __role_declarations__, do: []

    @spec __roles__() :: list({atom, keyword})
    def __roles__, do: []

    @spec __system_attributes__() :: list({atom, atom, keyword})
    def __system_attributes__ do
      [
        {:created_at, :datetime, []},
        {:id, :id, []},
        {:server_created_at, :datetime, []},
        {:server_created_seq, :integer, []},
        {:server_updated_at, :datetime, []},
        {:server_updated_seq, :integer, []},
        {:updated_at, :datetime, []}
      ]
    end

    @spec __uniques__() :: list({list(atom), keyword})
    def __uniques__, do: []

    @spec new(%{optional(atom) => any} | keyword) :: struct
    def new(values \\ []), do: Entity.new(__MODULE__, values)
  end

  # The data model bundle the kept data layer's statement makes for this build (see
  # Hologram.Compiler.data_model_bundle/3).
  defp data_model_bundle(opts) do
    Compiler.data_model_bundle(
      Cache.get().data_layer.sync_constants_js,
      [:data_layer],
      opts[:static_dir]
    )
  end

  defp data_model_file_names(bundle) do
    file_name = Path.basename(bundle.static_bundle_path)
    [file_name, file_name <> ".gz"]
  end

  # The files only the dev tools bring into the runtime.
  @dev_tools_files [
    "database_notice.mjs",
    "dev_tools.mjs",
    "error_overlay.mjs",
    "server_error_overlay.mjs",
    "uncaught_error_overlay.mjs"
  ]

  # A page whose template holds a link to another page, and that page.
  @linked_page Hologram.Test.Fixtures.Page.Module2
  @linking_page Hologram.Test.Fixtures.Page.Module5

  # The page that needs the code table: it deletes a module.
  @page_deleting_module Module29

  # The page that looks up atoms: it starts a GenServer.
  @page_looking_up_atoms Module23

  # Matches a bundle that lists an atom which only Hologram's own JavaScript names.
  @runtime_atom_listed ~r/registerAtoms\(\[[^\]]*Elixir\.Hologram\.Template\.TrustedHTML/

  # An atom which only the code of the error bundle names.
  @error_bundle_atom "override_segment_position"

  # The signature of the chunk with the runtime's atoms.
  @runtime_atoms_signature MapSet.new([:runtime_atoms])
  @used_unicode_signature MapSet.new([:regex_used_unicode])

  @worker_pool_files [
    "erts/shared_state.mjs",
    "erts/threads.mjs",
    "erts/worker_pool.mjs",
    "erts/worker_runtime.mjs"
  ]

  # An implementation of String.Chars for a struct of the test build that no page and no runtime
  # function names, so that only the chunks reach it, and the struct.
  @chunk_only_impl String.Chars.Hologram.Test.Fixtures.Compiler.CallGraph.Module12
  @chunk_only_type Hologram.Test.Fixtures.Compiler.CallGraph.Module12

  # A struct of the test build with a String.Chars implementation, which the client code of one
  # page alone names (Module7's action).
  @page_named_type Hologram.Test.Fixtures.Reflection.Module5

  # A struct of the test build with no protocol implementation, which no page and no runtime
  # function names.
  @unnamed_struct_type Hologram.Test.Fixtures.Reflection.Module9

  # A module of the test build that no page and no runtime function reaches.
  @unreached_module Hologram.Test.Fixtures.Compiler.CallGraph.Module9

  # A module no page reaches that writes queries on an entity type, and the need of its read.
  @query_shape_module Hologram.Test.Fixtures.Compiler.QueryChains.Module6
  @query_shape_need %{
    table: "test_fixtures_entity_module2",
    eq: MapSet.new(["a"]),
    range: nil,
    range_sorted: false,
    order: ["b"],
    nulls_first: MapSet.new(),
    null_checked: MapSet.new()
  }

  # Pages whose inits put an Ecto schema into state. The open page calls a reflection function on a
  # module it does not name, the impl page dispatches a protocol whose implementation for a struct
  # does, the held types page dispatches one implemented only for struct types it does not name, the
  # exception page asks for the message of an exception whose message/1 does, and the closed page calls
  # none (see the dynamic call gate tests). Only broadcasting code names the broadcast exception, whose
  # message/1 does too.
  @reflection_broadcast_exception Hologram.Test.Fixtures.Compiler.CallGraph.Module76
  @reflection_closed_page Hologram.Test.Fixtures.Compiler.CallGraph.Module43
  @reflection_exception_page Hologram.Test.Fixtures.Compiler.CallGraph.Module55
  @reflection_held_types_page Hologram.Test.Fixtures.Compiler.CallGraph.Module52
  @reflection_impl_page Hologram.Test.Fixtures.Compiler.CallGraph.Module57
  @reflection_open_page Hologram.Test.Fixtures.Compiler.CallGraph.Module44
  # A component whose template declares atom refs, and one no template renders.
  @ref_component Hologram.Test.Fixtures.Compiler.Module41
  @unrendered_component Hologram.Test.Fixtures.Compiler.Module47

  @reflection_schema Hologram.Test.Fixtures.Compiler.CallGraph.Module24

  # The files bundled into the given bundle, from its source map.
  defp bundle_sources(bundle_info) do
    bundle_info.static_source_map_path
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("sources")
  end

  # The files of the dev tools that the runtime holds.
  defp bundled_dev_tools_files do
    sources = runtime_sources()

    Enum.filter(@dev_tools_files, fn file ->
      Enum.any?(sources, &String.ends_with?(&1, "/assets/js/#{file}"))
    end)
  end

  # The files of the worker pool that the runtime holds.
  defp bundled_worker_pool_files do
    sources = runtime_sources()

    Enum.filter(@worker_pool_files, fn file ->
      Enum.any?(sources, &String.ends_with?(&1, "/assets/js/#{file}"))
    end)
  end

  # The cache's state with the kept module infos as a map, nil while they are untrusted (no editable
  # modules kept), as the tests read them.
  defp cache_state do
    state = Cache.get()
    module_infos = if state.editable_modules, do: PLT.get_all(state.module_info_plt)

    Map.put(state, :module_infos, module_infos)
  end

  # Gathers the modules list_ir_builds/1 is told were built, until it is asked for them.
  defp collect_ir_builds(modules) do
    receive do
      {:trace, _pid, :call, {IR, :for_module, [_module, _beam_source]}, module} ->
        collect_ir_builds([module | modules])

      {:trace, _pid, :call, {LibraryIR, :build, [_module, _debug_info, _heads?]}, module} ->
        collect_ir_builds([{:library_ir, module} | modules])

      {:list, from} ->
        send(from, {:ir_builds, Enum.reverse(modules)})
    end
  end

  defp compilers_order_msg(late_compilers) do
    "mix.exs runs the :hologram compiler before #{inspect(late_compilers)}, but it builds from what they compile - put :hologram after them, like compilers: Mix.compilers() ++ [:hologram]"
  end

  # Whether the function's run compiles the module's functions to JavaScript.
  defp compiles_to_js?(module, fun) do
    calls?({Bytecode, :compile, [%{module: module}, :_, :_]}, fun)
  end

  # Whether the given function's run calls another function with args that match the given ones. Meta
  # tracing sees the calls of every process, and sends them to a process of its own, since the compile
  # can take messages off this one's mailbox.
  defp calls?({module, function, args}, fun) do
    mfa = {module, function, length(args)}
    match_spec = [{args, [], []}]
    tracer = spawn_link(fn -> report_traced_call() end)
    :erlang.trace_pattern(mfa, match_spec, [{:meta, tracer}])

    try do
      fun.()
    after
      :erlang.trace_pattern(mfa, false, [:meta])
    end

    # Every trace message is in the tracer's mailbox once this arrives.
    ref = :erlang.trace_delivered(:all)

    receive do
      {:trace_delivered, :all, ^ref} -> :ok
    end

    send(tracer, {:done, self()})

    receive do
      {:traced_call?, traced_call?} -> traced_call?
    end
  end

  # How many times the compile state dump is written while the given function runs: each write goes
  # through a private function of the cache, whose local calls are counted.
  defp count_compile_state_writes(fun) do
    mfa = {Cache, :write_compile_state, 2}
    :erlang.trace_pattern(mfa, true, [:local, :call_count])

    try do
      fun.()
      {:call_count, count} = :erlang.trace_info(mfa, :call_count)
      count
    after
      :erlang.trace_pattern(mfa, false, [:local, :call_count])
    end
  end

  # How many times the index needs PLT, the page types PLT and the queries PLT are dumped while the
  # given function runs, in that order: each goes through a private function of the task, whose
  # local calls are counted.
  defp count_data_layer_dumps(fun) do
    mfas = [
      {Mix.Tasks.Compile.Hologram, :dump_index_needs_plt, 2},
      {Mix.Tasks.Compile.Hologram, :dump_page_types_plt, 2},
      {Mix.Tasks.Compile.Hologram, :dump_queries_plt, 2}
    ]

    Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:local, :call_count]))

    try do
      fun.()

      Enum.map(mfas, fn mfa ->
        {:call_count, count} = :erlang.trace_info(mfa, :call_count)
        count
      end)
    after
      Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:local, :call_count]))
    end
  end

  # How many times a page's code is walked while the given function runs, whatever the walk lists. The
  # walks of what a page holds through rows are left out (see CallGraph.list_page_impl_mfas/6).
  defp count_page_walks(fun) do
    count_calls(
      [
        {CallGraph, :list_page_mfas, 5},
        {CallGraph, :list_page_reach, 5}
      ],
      fun
    )
  end

  defp count_resolutions(fun) do
    count_calls({Compiler, :resolve_derived_definitions, 2}, fun)
  end

  # How many times the call graph and the module info PLT are dumped while the given function runs.
  # PLT.dump/2 also writes the page digest PLT and the chunk registry PLT, once before the batches
  # and once after each, and the index needs PLT, the page types PLT and the queries PLT, once
  # before the batches, through private functions whose local calls are counted and taken off.
  defp count_dumps(fun) do
    counted = [
      {CallGraph, :dump, 2, [:call_count]},
      {PLT, :dump, 2, [:call_count]},
      {Mix.Tasks.Compile.Hologram, :dump_chunk_registry_plt, 2, [:local, :call_count]},
      {Mix.Tasks.Compile.Hologram, :dump_index_needs_plt, 2, [:local, :call_count]},
      {Mix.Tasks.Compile.Hologram, :dump_page_digest_plt, 2, [:local, :call_count]},
      {Mix.Tasks.Compile.Hologram, :dump_page_types_plt, 2, [:local, :call_count]},
      {Mix.Tasks.Compile.Hologram, :dump_queries_plt, 2, [:local, :call_count]}
    ]

    Enum.each(counted, fn {module, function, arity, flags} ->
      :erlang.trace_pattern({module, function, arity}, true, flags)
    end)

    try do
      fun.()

      [
        call_graph_dumps,
        plt_dumps,
        chunk_registry_dumps,
        index_needs_dumps,
        page_digest_dumps,
        page_types_dumps,
        queries_dumps
      ] =
        Enum.map(counted, fn {module, function, arity, _flags} ->
          {:call_count, count} = :erlang.trace_info({module, function, arity}, :call_count)
          count
        end)

      [
        call_graph_dumps,
        plt_dumps - chunk_registry_dumps - index_needs_dumps - page_digest_dumps -
          page_types_dumps - queries_dumps
      ]
    after
      Enum.each(counted, fn {module, function, arity, flags} ->
        :erlang.trace_pattern({module, function, arity}, false, flags)
      end)
    end
  end

  # How many pages hold the given module in the reach the data layer kept of them.
  defp count_pages_holding(module) do
    Enum.count(cache_state().data_layer.pages, fn {_page_module, reach} ->
      MapSet.member?(reach.modules, module)
    end)
  end

  # Compiles without the implementation's beam, puts it back, compiles again, and checks that the
  # page then names the entity, as a cold compile has it.
  defp assert_added_impl_names(impl, page, entity, opts) do
    beam_path = :code.which(impl)
    bytecode = File.read!(beam_path)

    remove_beam(impl)
    run(opts)

    refute entity in cache_state().data_layer.pages[page].modules

    File.write!(beam_path, bytecode)
    report_compiled(impl)
    run(opts)

    assert entity in cache_state().data_layer.pages[page].modules
    assert_data_layer_pages_match_cold(opts)
  end

  # The bytecode of the module the given source defines, with debug info, which code compiled
  # inside the test run carries only when asked for. The compiler warns about the redefinition.
  defp compile_module(source) do
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    try do
      {[{_module, bytecode}], _diagnostics} =
        Code.with_diagnostics(fn -> Code.compile_string(source) end)

      bytecode
    after
      Code.put_compiler_option(:debug_info, debug_info?)
    end
  end

  # Compiles with the module and again without its beam. Returns its module info and a function that
  # puts the beam back, as a compile reports it.
  defp compile_without_beam(module, opts) do
    run(opts)

    module_info = cache_state().module_infos[module]
    beam_path = :code.which(module)
    bytecode = File.read!(beam_path)

    remove_beam(module)
    run(opts)

    put_beam_back = fn ->
      File.write!(beam_path, bytecode)
      report_compiled(module)
    end

    {module_info, put_beam_back}
  end

  # Compiles with the kept entry of a held type's implementation saying it was what the given fields
  # say, with no walk having entered it, so that its beam reads as an edit of that module. What it
  # names then syncs.
  defp assert_edited_impl_syncs(previous_fields, opts) do
    impl = Module.safe_concat(ImplProtocol3, ImplEntity7)
    {impl_info, put_beam_back} = compile_without_beam(impl, opts)

    refute ImplEntity8 in synced_types(opts)

    %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
      cache_state()

    previous_info =
      impl_info
      |> Map.merge(previous_fields)
      |> Map.put(:digest, "previous")

    put_kept_module_infos(
      Map.put(module_infos, impl, previous_info),
      dumped_at,
      MapSet.put(editable_modules, impl)
    )

    put_beam_back.()
    run(opts)

    assert ImplEntity8 in synced_types(opts)
  end

  # The modules the walks of the implementations of the types the given page holds through rows name.
  defp held_impl_names(page) do
    cache_state().data_layer.held_impl_walks
    |> Map.get(page, %{})
    |> Map.values()
    |> Enum.reduce(MapSet.new(), &MapSet.union(&2, &1.read.names))
  end

  defp synced_types(opts) do
    plt = PLT.start()

    PLT.load(plt, Path.join(opts[:build_dir], Reflection.queries_plt_dump_file_name()))

    PLT.get!(plt, :synced_types)
  end

  # Checks the kept reach of the pages against what a compile that keeps no data layer lists, which
  # reads the IR again and bundles nothing. The reset is what empties the kept IR. The walk of the
  # chunks isn't redone. The count tells that every page was listed again, not kept.
  defp assert_data_layer_pages_match_cold(opts) do
    pages = cache_state().data_layer.pages

    Cache.reset()
    File.rm(@compile_inputs_path)
    run(opts)
    Cache.put_data_layer(nil)

    assert count_page_walks(fn -> run(opts) end) >= @num_pages
    assert cache_state().data_layer.pages == pages
  end

  # A fixture the compiled ones refer to has to be compiled too, or the tests check code that can't
  # run (see @kept_fixtures).
  defp assert_names_no_ignored_fixture do
    named_modules =
      cache_state().call_graph
      |> CallGraph.vertices()
      |> MapSet.new(fn
        {module, _function, _arity} -> module
        module -> module
      end)

    assert Enum.filter(@ignored_fixtures, &(&1 in named_modules)) == []
  end

  defp count_pages_holding_impl_module(module) do
    Enum.count(cache_state().data_layer.pages, fn {_page_module, reach} ->
      MapSet.member?(reach.impl_modules, module)
    end)
  end

  # How many kept pages reach the given module, as their states record it.
  defp count_pages_reaching(module) do
    cache_state().pages_plt
    |> PLT.get_all()
    |> Enum.count(fn {_page_module, page_state} -> MapSet.member?(page_state.modules, module) end)
  end

  defp count_plt_processes do
    Enum.count(Process.list(), fn pid ->
      case Process.info(pid, :dictionary) do
        {:dictionary, dict} -> Keyword.get(dict, :"$initial_call") == {PLT, :init, 1}
        nil -> false
      end
    end)
  end

  # Has the given function call @erlang_module, which has no BEAM file yet, as a compile that met the
  # call would have left the kept call graph.
  defp call_missing_erlang_module(caller) do
    call_graph = kept_call_graph()

    info = CompiledErlang.info(@erlang_module, call_graph.erlang_js_dir)
    assert info.digest == {:missing, []}

    CallGraph.add_edge(call_graph, caller, {@erlang_module, :run, 1})
    PLT.put(call_graph.erlang_info_plt, @erlang_module, info)

    # Walks the graph again, so that the function the caller calls now counts as reached.
    Compiler.build_reach!(call_graph, cache_state().ir_plt)
  end

  defp erlang_beam_path(module \\ @erlang_module) do
    Path.join([@test_dir, "erlang_ebin", "#{module}.beam"])
  end

  # What @erlang_module's run/1 calls in the kept call graph.
  defp erlang_module_callees do
    for {{@erlang_module, :run, 1}, callee} <- CallGraph.edges(cache_state().call_graph) do
      callee
    end
  end

  # Fakes an edit of the Erlang module since the given call graph was built: its entry gets a digest
  # the BEAM file does not have.
  defp fake_erlang_edit(%{erlang_info_plt: erlang_info_plt}, module) do
    info = PLT.get!(erlang_info_plt, module)
    PLT.put(erlang_info_plt, module, %{info | digest: "edited"})
  end

  # Whether the given module's run/1 is a pausable function in Module1's bundle.
  defp pausable?(module) do
    js = page_bundle_js(Module1)
    pausable? = defined_in_minified?(js, "definePausableFunction", module, "run", 1)
    assert pausable? or defined_in_minified?(js, "defineErlangFunction", module, "run", 1)

    pausable?
  end

  # Puts a file into Hologram's build dir in each of the given dirs. Returns the files' paths.
  defp write_build_files(root_path, dirs) do
    for dir <- dirs do
      file_path = Path.join([root_path, dir, "lib", "hologram", "priv", "dummy.txt"])
      FileUtils.write_p!(file_path, "dummy")

      file_path
    end
  end

  # The entry of the application in the version table of a minified runtime bundle.
  defp app_version_js(app, version) do
    codepoints =
      version
      |> String.to_charlist()
      |> Enum.join(",")

    ~r/\["#{app}",[\w$]+\.list\(\[#{codepoints}\]\)\]/
  end

  # Has Module1's page call @versioned_app's module through @erlang_module.
  defp call_versioned_app do
    call_missing_erlang_module({Module1, :template, 0})
    write_erlang_beam("run(X) -> #{@versioned_app}:my_fun(X).")
  end

  # Compiles with client stack traces off. The setting is part of every Elixir module's digest, so the
  # compile builds the graph's modules again and drops a call that call_missing_erlang_module/1 added.
  defp turn_client_stacktraces_off(opts) do
    Application.put_env(:hologram, :client_stacktraces, false)
    run(opts)
  end

  # Loads @versioned_app with the given version, in place of an earlier one, as Mix does for an
  # application whose version changed.
  defp load_versioned_app(vsn) do
    :application.unload(@versioned_app)
    app_spec = [modules: [@versioned_app], vsn: vsn]
    :ok = :application.load({:application, @versioned_app, app_spec})
  end

  defp runtime_bundle_js(opts) do
    [path] =
      opts[:static_dir]
      |> Path.join("runtime-????????.js")
      |> Path.wildcard()

    File.read!(path)
  end

  # Writes the BEAM file of the given module with the given definition of run/1.
  defp write_erlang_beam(module \\ @erlang_module, run_function) do
    binary =
      compile_erlang("""
      -module(#{module}).
      -export([run/1]).
      #{run_function}
      """)

    module
    |> erlang_beam_path()
    |> File.write!(binary)
  end

  # Writes the BEAM file of @erlang_module as an Elixir module whose run/1 builds a struct of the
  # given type, with debug info, which code compiled inside the test run carries only when asked for.
  defp write_struct_builder_beam(type) do
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    [{@erlang_module, binary}] =
      try do
        Code.compile_string("""
        defmodule #{inspect(@erlang_module)} do
          def run(label), do: %#{inspect(type)}{label: label}
        end
        """)
      after
        Code.put_compiler_option(:debug_info, debug_info?)
      end

    # Compiling loads the module, which the compile finds by its BEAM file instead.
    :code.purge(@erlang_module)
    :code.delete(@erlang_module)

    File.write!(erlang_beam_path(), binary)
  end

  # Writes the BEAM file of the given struct type with the given fields and nothing else, loads it and
  # reports it as compiled. Its own BEAM file has to be removed with remove_beam/1 before, which puts
  # it back after the test.
  defp write_struct_beam(type, beam_path, fields) do
    source = "defmodule #{inspect(type)} do defstruct #{inspect(fields)} end"
    File.write!(beam_path, compile_module(source))
    reload_beam(type)
    report_compiled(type)
  end

  # Recompiles Module12 in memory with another default of its server-only token, with the BEAM files
  # left as they are, and loads the modules from those files again after the test. The source also
  # defines Module12's Inspect implementation. The compiler warns about the redefinitions.
  defp redefine_token_default(default) do
    source =
      Module12.__info__(:compile)[:source]
      |> File.read!()
      |> String.replace(~s/default: "token-default"/, ~s/default: "#{default}"/)

    modules = [Module12, Module.safe_concat(Inspect, Module12)]

    on_exit(fn ->
      for module <- modules do
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
        {:module, ^module} = :code.load_file(module)
      end
    end)

    {beams, _diagnostics} = Code.with_diagnostics(fn -> Code.compile_string(source) end)

    compiled_modules =
      beams
      |> Keyword.keys()
      |> Enum.sort()

    assert compiled_modules == Enum.sort(modules)
  end

  # How many bundles are built while the given function runs, the pages', the runtime's and the
  # chunks' alike: each one built is moved into the static dir by a private function, whose local
  # calls are counted. The calls of the bundling functions do not tell: the chunks are bundled in
  # groups (see Hologram.Compiler.bundle_chunks/2).
  defp count_built_bundles(fun) do
    mfa = {Compiler, :move_bundle_to_static_dir, 3}
    :erlang.trace_pattern(mfa, true, [:local, :call_count])

    try do
      fun.()
      {:call_count, count} = :erlang.trace_info(mfa, :call_count)
      count
    after
      :erlang.trace_pattern(mfa, false, [:local, :call_count])
    end
  end

  # How many templates are validated while the given function runs: each goes through a private
  # function once, whose local calls are counted.
  defp count_validated_templates(fun) do
    mfa = {Compiler, :validate_module_prop_usages, 2}
    :erlang.trace_pattern(mfa, true, [:local, :call_count])

    try do
      fun.()
      {:call_count, count} = :erlang.trace_info(mfa, :call_count)
      count
    after
      :erlang.trace_pattern(mfa, false, [:local, :call_count])
    end
  end

  # How many templates have their refs summarized while the given function runs, and what it
  # returns.
  defp count_template_summaries(fun) do
    mfa = {Compiler, :list_template_refs, 1}
    :erlang.trace_pattern(mfa, true, [:local, :call_count])

    try do
      result = fun.()
      {:call_count, count} = :erlang.trace_info(mfa, :call_count)
      {count, result}
    after
      :erlang.trace_pattern(mfa, false, [:local, :call_count])
    end
  end

  # Whether the signature is one of a chunk of exception callbacks. No signature mixes them with types.
  defp callback_signature?(signature), do: Enum.all?(signature, &is_tuple/1)

  # Whether the bundle at the given path holds the implementation only the chunks reach.
  defp defines_chunk_only_impl?(bundle_path) do
    bundle_path
    |> File.read!()
    |> defined_in_minified?("defineErlangFunction", @chunk_only_impl, "to_string", 1)
  end

  # Whether the bundle at the given path holds the given struct type's struct function of the given
  # arity.
  defp defines_struct_function?(bundle_path, type, arity) do
    # __struct__/1 calls Enum.reduce/3, so it can pause.
    define = if arity == 1, do: "definePausableFunction", else: "defineErlangFunction"

    bundle_path
    |> File.read!()
    |> defined_in_minified?(define, type, "__struct__", arity)
  end

  # Fakes an edit of the module after which it is no longer the entity type, role or policy the
  # given flag names: the kept entry it replaces has the flag set.
  defp fake_demotion(module, flag) do
    %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
      cache_state()

    report_compiled(module)
    info_before = Map.merge(module_infos[module], %{:digest => "edited", flag => true})

    put_kept_module_infos(%{module_infos | module => info_before}, dumped_at, editable_modules)
  end

  # Fakes an edit of the module in the kept state: the compiler reports it, so its beam is read, and
  # the digest read differs from the kept one.
  defp fake_edit(module) do
    %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
      cache_state()

    report_compiled(module)
    edited_info = %{module_infos[module] | digest: "edited"}
    put_kept_module_infos(%{module_infos | module => edited_info}, dumped_at, editable_modules)
  end

  # Fakes an edit of the module since the dumps were written, as a new VM sees one: the module info
  # dump gets a digest the beam does not have and an mtime the beam does not have, so the scan reads
  # the beam again and finds a digest that differs from the dumped one.
  defp fake_edit_in_dump(module, opts) do
    dump_path = Path.join(opts[:build_dir], Reflection.module_info_plt_dump_file_name())
    module_infos = load_module_info_items(opts)
    info = module_infos[module]
    edited_info = %{info | digest: "edited", mtime: info.mtime - 100}

    plt = PLT.start(items: Map.to_list(%{module_infos | module => edited_info}))
    Compiler.dump_module_info_plt(plt, dump_path)
    PLT.stop(plt)
  end

  # A recompile that changed no module, as the Elixir compiler leaves one: the manifest rewritten,
  # every beam as it was. It opens the gate of the first compile in a new VM, which a test of what
  # that compile does needs.
  defp fake_recompile do
    File.write!(@manifest_path, "manifest #{System.unique_integer([:positive])}")
  end

  # What an Erlang module's info keeps of a BEAM file it can tell is still the same one.
  defp file_stamp(path) do
    %{ctime: ctime, inode: inode, mtime: mtime, size: size} = File.stat!(path, time: :posix)
    {ctime, inode, mtime, size}
  end

  # A module with functions in the kept error bundle and none in the kept runtime bundle, whose beam a
  # save can rewrite.
  defp find_editable_error_module do
    %{editable_modules: editable_modules, runtime: runtime} = cache_state()
    eager_modules = MapSet.new(runtime.eager_mfas, &elem(&1, 0))

    module =
      Enum.find_value(runtime.error_mfas, fn {module, _function, _arity} ->
        module in editable_modules and module not in eager_modules and module
      end)

    assert module

    module
  end

  # A module the kept runtime carries whose beam a save can rewrite, since only such a beam is
  # rechecked, so that a fake edit of it is seen. No page and no chunk is built from this one, so the
  # edit rebuilds the runtime alone.
  defp find_editable_runtime_module do
    %{editable_modules: editable_modules, module_infos: module_infos, runtime: runtime} =
      cache_state()

    module = String.Chars.Function

    assert Enum.any?(runtime.mfas, &match?({^module, _function, _arity}, &1))
    assert MapSet.member?(editable_modules, module)
    assert Map.has_key?(module_infos, module)

    module
  end

  defp generate_old_bundle(name, opts) do
    opts[:static_dir]
    |> Path.join("#{name}.js")
    |> File.write!(name)
  end

  # Telemetry handler that tracks how many compilations are inside the critical
  # section at once, recording the running maximum. Public because telemetry
  # warns when a handler is captured as a local or anonymous function.
  @spec handle_compiler_telemetry(
          :telemetry.event_name(),
          :telemetry.event_measurements(),
          :telemetry.event_metadata(),
          Agent.agent()
        ) :: :ok
  def handle_compiler_telemetry(event_name, measurements, metadata, tracker)

  def handle_compiler_telemetry([:hologram, :compiler, :start], _measurements, _metadata, tracker) do
    Agent.update(tracker, fn %{current: current, max: max_seen} ->
      new_current = current + 1
      %{current: new_current, max: max(max_seen, new_current)}
    end)
  end

  def handle_compiler_telemetry([:hologram, :compiler, :stop], _measurements, _metadata, tracker) do
    Agent.update(tracker, fn state -> %{state | current: state.current - 1} end)
  end

  # Calls the given function in a project whose build path is the given one.
  defp in_app_with_build_path(build_path, fun) do
    app_dir = Path.join(@fixtures_dir, "app_with_hologram_dep")
    post_config = [build_path: build_path, lockfile: Path.join(app_dir, "mix.lock")]

    Mix.ProjectStack.on_clean_slate(fn ->
      Mix.Project.in_project(:app_with_hologram_dep_fixture, app_dir, post_config, fn _module ->
        fun.()
      end)
    end)
  end

  # Calls the given function in a project that depends on Hologram and has the given compilers, whose app
  # isn't on the code path.
  defp in_app_with_compilers(compilers, fun) do
    app_dir = Path.join(@fixtures_dir, "app_with_hologram_dep")
    post_config = [compilers: compilers, lockfile: Path.join(app_dir, "mix.lock")]

    Mix.Project.in_project(:app_with_hologram_dep_fixture, app_dir, post_config, fn _module ->
      fun.()
    end)
  end

  # Registering a fake app changes the data model for as long as it is loaded, and the compile
  # task's validation caches what it resolves against that model - so the caches go with the app.
  # Unloading alone leaves every later test reading a grant store resolved against the fixture.
  #
  # The spec says the app depends on Hologram, as a real one that holds a model does: the entity
  # and role listings read only the applications that reach it.
  # The modules whose IR was built while the given function ran, one entry per build, in call order. A
  # build of library IR is listed as {:library_ir, module}, its key in the IR PLT, since a library
  # component gets both: library IR for the call graph and full IR for the template checks.
  # The compile builds IR in tasks, so every process is traced, and the trace messages go to a
  # collector, since a process cannot trace itself to itself.
  defp list_ir_builds(fun) do
    collector = spawn_link(fn -> collect_ir_builds([]) end)

    :erlang.trace_pattern({IR, :for_module, 2}, [{[:"$1", :_], [], [{:message, :"$1"}]}], [])

    :erlang.trace_pattern(
      {LibraryIR, :build, 3},
      [{[:"$1", :_, :_], [], [{:message, :"$1"}]}],
      []
    )

    :erlang.trace(:all, true, [:call, {:tracer, collector}])

    try do
      fun.()
    after
      :erlang.trace(:all, false, [:call])
      :erlang.trace_pattern({IR, :for_module, 2}, false, [])
      :erlang.trace_pattern({LibraryIR, :build, 3}, false, [])
    end

    send(collector, {:list, self()})

    receive do
      {:ir_builds, modules} -> modules
    end
  end

  # The paths File.rm_rf!/1 is called with while the given function runs, in call order. The function
  # runs in a task, since a process can't be its own tracer.
  defp list_removed_paths(fun) do
    task =
      Task.async(fn ->
        receive do
          :traced -> fun.()
        end
      end)

    :erlang.trace_pattern({File, :rm_rf!, 1}, true, [:global])

    try do
      :erlang.trace(task.pid, true, [:call])
      send(task.pid, :traced)
      Task.await(task, :infinity)
    after
      :erlang.trace_pattern({File, :rm_rf!, 1}, false, [:global])
    end

    # Every trace message is in this process's mailbox once this arrives.
    ref = :erlang.trace_delivered(:all)

    receive do
      {:trace_delivered, :all, ^ref} -> :ok
    end

    receive_removed_paths([])
  end

  # The kept call graph with what the compile task puts into it for each compile.
  defp kept_call_graph do
    %{call_graph: call_graph, module_info_plt: module_info_plt} = cache_state()

    %{
      call_graph
      | erlang_js_dir: Path.join(@lib_js_dir, "erlang"),
        module_info_plt: module_info_plt
    }
  end

  # The data model bundle files in the static dir, sorted.
  defp list_data_model_files(opts) do
    opts[:static_dir]
    |> File.ls!()
    |> Enum.filter(&String.starts_with?(&1, "data-model-"))
    |> Enum.sort()
  end

  defp load_entity_fixture_app(app, modules) do
    :ok = :application.load({:application, app, [applications: [:hologram], modules: modules]})

    on_exit(fn ->
      :application.unload(app)
      RoleGrant.reset_resolution_cache()
      Model.reset_caches()
      Policy.reset_model_facts_cache()
      Edges.reset_index_cache()
    end)
  end

  defp load_chunk_registry_items(opts) do
    opts[:build_dir]
    |> Path.join(Reflection.chunk_registry_plt_dump_file_name())
    |> load_plt_items()
  end

  # Loads other code for the module than its beam holds, as a VM still runs once another OS process
  # rewrote the beam. The beam's code is loaded back when the test exits.
  defp load_code_other_than_beam(module) do
    beam_path = :code.which(module)
    ignore_module_conflict? = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    [{^module, bytecode}] =
      try do
        # Under the module's own file name, which its compile info names.
        Code.compile_string(
          "defmodule #{inspect(module)} do def value, do: :memory end",
          Reflection.source_path(module)
        )
      after
        Code.put_compiler_option(:ignore_module_conflict, ignore_module_conflict?)
      end

    on_exit(fn -> reload_beam(module) end)

    # This VM compiled it, which the tracer records, but the code stands for what the beam held
    # before the other process rewrote it.
    :ets.delete(Tracer, module)

    # Loaded from the beam's path, as Mix loads a module, so that the VM compares it with the beam.
    :code.purge(module)
    {:module, ^module} = :code.load_binary(module, beam_path, bytecode)
  end

  defp load_compile_state_dump(opts) do
    dump_path = Path.join(opts[:build_dir], Reflection.compile_state_dump_file_name())
    assert File.exists?(dump_path)

    dump_path
    |> File.read!()
    |> SerializationUtils.deserialize(true)
  end

  defp load_dumped_derived(opts) do
    dump_path = Path.join(opts[:build_dir], Reflection.queries_plt_dump_file_name())
    plt = PLT.start()

    PLT.load(plt, dump_path)

    PLT.get!(plt, :derived)
  end

  defp load_module_info_items(opts) do
    opts[:build_dir]
    |> Path.join(Reflection.module_info_plt_dump_file_name())
    |> load_plt_items()
  end

  defp load_page_digest_items(opts) do
    opts[:build_dir]
    |> Path.join(Reflection.page_digest_plt_dump_file_name())
    |> load_plt_items()
  end

  # The items of the PLT dumped at the given path. The PLT they are read through is stopped, so
  # that reading a dump leaves no process behind.
  defp load_plt_items(dump_path) do
    assert File.exists?(dump_path)

    plt = PLT.start()
    PLT.load(plt, dump_path)
    items = PLT.get_all(plt)
    PLT.stop(plt)

    items
  end

  # Moves a bundle's files, its gzip copy included, to the given path of an older build, and returns
  # the bundle info naming them under the given digest.
  defp move_bundle_files(bundle_info, old_digest, old_bundle_path) do
    old_gzip_path = Compiler.gzip_path(old_bundle_path)
    old_source_map_path = old_bundle_path <> ".map"

    File.rename!(bundle_info.static_bundle_path, old_bundle_path)

    bundle_info.static_bundle_path
    |> Compiler.gzip_path()
    |> File.rename!(old_gzip_path)

    File.rename!(bundle_info.static_source_map_path, old_source_map_path)

    %{
      bundle_info
      | digest: old_digest,
        static_bundle_path: old_bundle_path,
        static_source_map_path: old_source_map_path
    }
  end

  # How many chunk bundles the last compile left.
  defp num_chunk_bundles do
    map_size(cache_state().chunks.bundle_infos)
  end

  # Puts the kept chunk bundle that carries the chunk-only implementation under another digest,
  # files and kept state alike, as it is before an edit of the implementation changes the chunk's
  # content, and returns a struct type of the chunk's signature with the bundle's old info.
  defp put_kept_chunk_bundle_under_old_digest(opts) do
    chunks = cache_state().chunks
    [signature] = signatures_carrying(chunks, @chunk_only_impl)
    bundle_info = chunks.bundle_infos[signature]

    old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
    old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

    Cache.put_chunks(%{
      chunks
      | bundle_infos: %{chunks.bundle_infos | signature => old_bundle_info}
    })

    {Enum.min(signature), old_bundle_info}
  end

  # The signatures of the kept chunks that hold a function of the given module.
  defp signatures_carrying(chunks, module) do
    for {signature, mfas} <- chunks.mfas_by_signature,
        Enum.any?(mfas, &match?({^module, _function, _arity}, &1)) do
      signature
    end
  end

  # Replaces the kept module infos with the given ones and marks them as the before picture.
  defp put_kept_module_infos(module_infos, dumped_at, editable_modules) do
    %{module_info_plt: module_info_plt} = Cache.get()

    module_info_plt
    |> PLT.reset()
    |> PLT.put(Map.to_list(module_infos))

    # The dump this VM saw, whose token the cache keeps beside the dump time.
    %{dump_token: dump_token} = Cache.get()
    Cache.put_module_infos(dumped_at && {dumped_at, dump_token}, editable_modules)
  end

  # Moves the kept runtime bundle and error bundle, their gzip copies and their source maps to the names
  # of an older build, and has the kept runtime state name them, as if an earlier compile had built that
  # runtime. Returns the info of the runtime bundle.
  defp put_kept_runtime_bundle_under_old_digest(opts) do
    runtime = cache_state().runtime
    old_bundle_path = Path.join(opts[:static_dir], "runtime-OLDRUNTM.js")
    old_bundle_info = move_bundle_files(runtime.bundle_info, "OLDRUNTM", old_bundle_path)

    old_error_bundle_path = Path.join(opts[:static_dir], "runtime-errors-OLDERROR.js")

    old_error_bundle_info =
      move_bundle_files(runtime.error_bundle_info, "OLDERROR", old_error_bundle_path)

    Cache.put_runtime(%{
      runtime
      | bundle_info: old_bundle_info,
        error_bundle_info: old_error_bundle_info
    })

    old_bundle_info
  end

  # The JS of the given kept bundle, a page's or a chunk's, whose signature is sorted.
  defp bundle_js({:page, page_module}), do: page_bundle_js(page_module)

  defp bundle_js({:chunk, sorted_signature}) do
    {_signature, bundle_info} =
      Enum.find(cache_state().chunks.bundle_infos, fn {signature, _bundle_info} ->
        Enum.sort(signature) == sorted_signature
      end)

    File.read!(bundle_info.static_bundle_path)
  end

  # The JS of the given page's kept bundle.
  defp page_bundle_js(page_module) do
    {:ok, page_state} = PLT.get(cache_state().pages_plt, page_module)
    File.read!(page_state.bundle_info.static_bundle_path)
  end

  # The path of the chunk bundle that carries the chunk-only implementation.
  defp chunk_only_impl_path do
    chunks = cache_state().chunks
    [signature] = signatures_carrying(chunks, @chunk_only_impl)

    chunks.bundle_infos[signature].static_bundle_path
  end

  # The script of the chunk with the runtime's atoms, and the path of its bundle.
  defp runtime_atoms_js, do: File.read!(runtime_atoms_path())

  defp runtime_atoms_path do
    cache_state().chunks.bundle_infos[@runtime_atoms_signature].static_bundle_path
  end

  # The manually ported functions the JS of the kept runtime and error bundles defines.
  defp list_shipped_ports do
    runtime = cache_state().runtime

    js =
      Enum.map_join(
        [runtime.bundle_info, runtime.error_bundle_info],
        "\n",
        &File.read!(&1.static_bundle_path)
      )

    Enum.filter(CallGraph.manually_ported_elixir_mfas(), fn {module, function, arity} ->
      js =~ ~s'["#{inspect(module)}","#{function}/#{arity}",'
    end)
  end

  # The files bundled into the runtime, as its source map lists them.
  defp runtime_sources do
    bundle_sources(cache_state().runtime.bundle_info)
  end

  # The pages, types and exception callbacks that load the script with the classes for open files.
  defp list_open_file_loaders(opts) do
    list_file_script_loaders(opts, :open_file)
  end

  # The pages, types and exception callbacks that load the script with the file system's class.
  defp list_file_system_loaders(opts) do
    list_file_script_loaders(opts, :file_system)
  end

  # The pages, types and exception callbacks that load the given file script, by the chunk registry. The
  # runtime bundle never has the script's class.
  defp list_file_script_loaders(opts, script) do
    refute Enum.any?(runtime_sources(), &String.ends_with?(&1, "/assets/js/#{script}.mjs"))

    items = load_chunk_registry_items(opts)
    [digest] = items[{:type, script}]

    for {key, digests} <- items,
        key not in [
          :build_digest,
          :chunks_digest,
          :ported_functions,
          :ported_functions_digest,
          {:type, script}
        ],
        digest in digests,
        do: key
  end

  # Compiles, and returns the entries of the bundles it built.
  defp run_recording_built(opts) do
    {record_built, recorded_built} = record_calls()
    run(Keyword.put(opts, :bundles_built, record_built))

    List.flatten(recorded_built.())
  end

  # Adds one to each kept chunk size, as if every chunk had been sized a byte larger, and returns the
  # sizes as they were and as they are now.
  defp bump_kept_chunk_sizes do
    %{chunks: %{sizes: sizes} = chunks} = cache_state()
    bumped_sizes = Map.new(sizes, fn {mfas, size} -> {mfas, size + 1} end)
    Cache.put_chunks(%{chunks | sizes: bumped_sizes})

    {sizes, bumped_sizes}
  end

  # Adds a module to the kept state of the page, with its IR, and to the kept call graph, as if the
  # page had reached it when it was last built.
  defp put_left_module(page_module) do
    %{
      call_graph: call_graph,
      ir_plt: ir_plt,
      page_mfas_plt: page_mfas_plt,
      pages_plt: pages_plt
    } = cache_state()

    {:ok, page_state} = PLT.get(pages_plt, page_module)

    mfas =
      case PLT.get(page_mfas_plt, page_module) do
        {:ok, mfas} -> mfas
        :error -> []
      end

    modules = MapSet.put(page_state.modules, @unreached_module)
    Cache.put_page(page_module, %{page_state | modules: modules}, mfas)

    Agent.update(call_graph.pid, fn state ->
      %{state | modules: MapSet.put(state.modules, @unreached_module)}
    end)

    PLT.put(ir_plt, @unreached_module, :ir)
  end

  # The state kept for the given page.
  # The components the compiles take in: the ones of the test project without the ignored ones.
  defp list_test_components do
    Enum.reject(Reflection.list_components(), &(&1 in @ignored_modules))
  end

  # The pages the compiles take in: the ones of the test project without the ignored ones.
  defp list_test_pages do
    Enum.reject(Reflection.list_pages(), &(&1 in @ignored_modules))
  end

  defp page_state(page_module), do: PLT.get!(cache_state().pages_plt, page_module)

  # Sets HOLOGRAM_ENV for the rest of the test.
  defp put_hologram_env(env) do
    original_env = System.get_env("HOLOGRAM_ENV")

    on_exit(fn ->
      if original_env,
        do: System.put_env("HOLOGRAM_ENV", original_env),
        else: System.delete_env("HOLOGRAM_ENV")
    end)

    System.put_env("HOLOGRAM_ENV", env)
  end

  # Keeps the bundle of a chunk of a type the app doesn't have, as a compile that dropped the chunk and
  # failed before reporting it leaves it, with its files, and returns their paths, the bundle's first.
  defp put_dropped_chunk(opts) do
    [bundle_path | _other_paths] = paths = put_stray_chunk_files(opts)

    bundle_info = %{
      bundle_name: "chunk",
      digest: "NOSUCH11",
      entry_name: "nosuch11",
      js_inputs: %{},
      static_bundle_path: bundle_path,
      static_source_map_path: bundle_path <> ".map"
    }

    chunks = cache_state().chunks
    bundle_infos = Map.put(chunks.bundle_infos, MapSet.new([NoSuchStruct]), bundle_info)
    Cache.put_chunks(%{chunks | bundle_infos: bundle_infos})

    paths
  end

  # Makes the first kept pages by name pending, so that a run rebuilds them with no edit, and
  # returns them.
  defp put_pending_kept_pages(count) do
    %{pages_plt: pages_plt} = cache_state()

    page_modules =
      pages_plt
      |> PLT.keys()
      |> Enum.sort()
      |> Enum.take(count)

    assert length(page_modules) == count

    Cache.put_pending_pages(page_modules)

    MapSet.new(page_modules)
  end

  # Keeps the state of a page the app doesn't have, as a build that had the page would have left it,
  # with its bundle files, and returns their paths.
  defp put_removed_page(opts) do
    bundle_path = Path.join(opts[:static_dir], "page-gone_page-AAAAAAAA.js")
    source_map_path = bundle_path <> ".map"
    File.write!(bundle_path, "bundle")
    File.write!(source_map_path, "map")

    Cache.put_page(
      :gone_page,
      %{
        bundle_info: %{
          bundle_name: "page",
          digest: "AAAAAAAA",
          entry_name: :gone_page,
          js_inputs: %{},
          static_bundle_path: bundle_path,
          static_source_map_path: source_map_path
        },
        modules: MapSet.new(),
        shared_bundle_infos: %{}
      },
      []
    )

    [bundle_path, source_map_path]
  end

  # Writes the files of a chunk bundle the app doesn't have, and returns their paths, the bundle's
  # first.
  defp put_stray_chunk_files(opts) do
    bundle_path = Path.join(opts[:static_dir], "chunk-NOSUCH11.js")
    paths = [bundle_path, Compiler.gzip_path(bundle_path), bundle_path <> ".map"]
    Enum.each(paths, &File.write!(&1, ""))

    paths
  end

  # A :data_model_ready option that fails.
  defp raise_hook_failed(_entity_types, _role_modules) do
    raise "hook failed"
  end

  # A function that records each value it is called with, and one that returns them in call order.
  defp record_calls do
    {:ok, agent} = Agent.start_link(fn -> [] end)

    record = fn value -> Agent.update(agent, &[value | &1]) end
    recorded = fn -> Agent.get(agent, &Enum.reverse/1) end

    {record, recorded}
  end

  defp reload_beam(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    {:module, ^module} = :code.load_file(module)
  end

  # Deletes the module's beam as another OS process does when its source file goes, the module
  # staying loaded. The beam and its code are put back when the test exits.
  defp remove_beam(module) do
    Code.ensure_loaded!(module)
    beam_path = :code.which(module)
    bytecode = File.read!(beam_path)
    %File.Stat{mtime: mtime} = File.stat!(beam_path, time: :posix)

    on_exit(fn ->
      File.write!(beam_path, bytecode)
      File.touch!(beam_path, mtime)
      reload_beam(module)
    end)

    File.rm!(beam_path)
  end

  # Compiles the module again with its source moved down a line, as an edit adding a line at its top
  # does. The beam and its code are put back when the test exits.
  defp move_down_a_line(module), do: recompile_edited(module, &("\n" <> &1))

  # Compiles the module again with the given change to its source, as an edit and a save do. The beam
  # and its code are put back when the test exits.
  defp recompile_edited(module, edit) do
    beam_path = :code.which(module)
    source_path = to_string(module.module_info(:compile)[:source])

    code =
      source_path
      |> File.read!()
      |> edit.()

    remove_beam(module)
    unload(module)

    # Code compiled inside the test run carries no debug info unless asked for.
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    try do
      [{^module, bytecode}] = Code.compile_string(code, source_path)
      File.write!(beam_path, bytecode)
    after
      Code.put_compiler_option(:debug_info, debug_info?)
    end

    reload_beam(module)
    report_compiled(module)
  end

  # Edits the function that the helpers of Module155's query builders call, so that it has the given
  # body.
  defp edit_query_bound(body) do
    recompile_edited(QueryExtractorModule157, fn code ->
      edited_code = String.replace(code, "def max, do: 3", "def max, do: #{body}")
      assert edited_code != code

      edited_code
    end)
  end

  # Has the module import a copy of its JavaScript fixture, which with_edited_fixture/2 can edit, by
  # compiling it again. A test calls it before its first run. The copies are kept out of the compile's
  # tmp dir, whose files a bundle's record leaves out, and have the mtimes of the originals, so that no
  # bundle records them as written during the bundling (see Hologram.Compiler.bundle/4).
  defp import_fixture_copy(module) do
    clean_dir(@js_fixtures_dir)

    for file_name <- ["js_fixture.mjs", "js_fixture_helper.mjs", "runtime_js_fixture.mjs"] do
      fixture_path = Path.join(@compile_fixtures_dir, file_name)
      copy_path = Path.join(@js_fixtures_dir, file_name)
      %File.Stat{mtime: mtime} = File.stat!(fixture_path, time: :posix)

      File.cp!(fixture_path, copy_path)
      File.touch!(copy_path, mtime)
    end

    recompile_edited(module, fn code ->
      edited_code = String.replace(code, "__DIR__", inspect(@js_fixtures_dir))
      assert edited_code != code

      edited_code
    end)
  end

  # The bounds of Entity69's derived fields in the kept data layer: the one whose query
  # builder calls its helper and the one whose query builder captures it.
  defp kept_query_bounds do
    definitions = cache_state().data_layer.derived.definitions

    Enum.map([:recent, :recent_through_capture], fn name ->
      {:query, query} = definitions[{Entity69, name}]
      query.take
    end)
  end

  # Writes the module info dump again with the given change to its entries, as another OS process's
  # compile does, with an mtime the given number of seconds past the one it had: 0 for a dump
  # written in the same second.
  defp rewrite_module_info_dump(opts, fun, seconds_later \\ 1) do
    dump_path = Path.join(opts[:build_dir], Reflection.module_info_plt_dump_file_name())
    %File.Stat{mtime: mtime} = File.stat!(dump_path, time: :posix)

    module_infos =
      opts
      |> load_module_info_items()
      |> fun.()

    plt = PLT.start(items: Map.to_list(module_infos))
    Compiler.dump_module_info_plt(plt, dump_path)
    PLT.stop(plt)

    File.touch!(dump_path, mtime + seconds_later)
  end

  # The calls of the given functions this process made while the function ran, in order, as
  # {module, function} pairs. Each function is given with the arguments a call must have, or :_ for
  # any. Collected by another process, since the compile can take messages off this one's mailbox.
  defp trace_calls(functions, fun) do
    {:ok, collector} = Agent.start_link(fn -> [] end)
    {:ok, tracer} = Task.start_link(fn -> collect_traced_calls(collector) end)

    patterns =
      Enum.map(functions, fn
        {module, function, :_} -> {{module, function, :_}, true}
        {module, function, args} -> {{module, function, length(args)}, [{args, [], []}]}
      end)

    try do
      Enum.each(patterns, fn {mfa, match_spec} ->
        :erlang.trace_pattern(mfa, match_spec, [:global])
      end)

      :erlang.trace(self(), true, [:call, {:tracer, tracer}])
      fun.()
    after
      :erlang.trace(self(), false, [:call])

      Enum.each(patterns, fn {mfa, _match_spec} ->
        :erlang.trace_pattern(mfa, false, [:global])
      end)
    end

    # Every trace message of this process is in the tracer's mailbox once this arrives.
    ref = :erlang.trace_delivered(self())

    receive do
      {:trace_delivered, _pid, ^ref} -> :ok
    end

    send(tracer, {:done, self()})

    receive do
      :collected -> Agent.get(collector, &Enum.reverse/1)
    end
  end

  defp collect_traced_calls(collector) do
    receive do
      {:trace, _pid, :call, {module, function, _args}} ->
        Agent.update(collector, &[{module, function} | &1])
        collect_traced_calls(collector)

      {:done, caller} ->
        send(caller, :collected)
    end
  end

  # Tells the process that says it's done whether a trace message came before that.
  defp receive_removed_paths(paths) do
    receive do
      {:trace, _pid, :call, {File, :rm_rf!, [path]}} -> receive_removed_paths([path | paths])
    after
      0 -> Enum.reverse(paths)
    end
  end

  defp report_traced_call(traced_call? \\ false) do
    receive do
      {:trace_ts, _pid, :call, _mfa, _timestamp} -> report_traced_call(true)
      {:done, caller} -> send(caller, {:traced_call?, traced_call?})
    end
  end

  defp unload(module) do
    :code.delete(module)
    :code.purge(module)
  end

  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp random_migration_module, do: Module.concat(random_module(), V20260813091522000)

  # Writes the beam of a migration with the given body where the scan finds it: every directory on
  # the code path named consolidated is scanned. Returns the beam's path.
  defp write_migration_beam(module, body) do
    beam_dir = Path.join([@tmp_dir, "migration_beams", "consolidated"])
    beam_dir_charlist = String.to_charlist(beam_dir)

    if beam_dir_charlist not in :code.get_path() do
      clean_dir(beam_dir)
      true = :code.add_patha(beam_dir_charlist)

      on_exit(fn ->
        :code.del_path(beam_dir_charlist)
        File.rm_rf!(beam_dir)
      end)
    end

    # An edit compiles the module again, without a redefinition warning: with the old beam on the
    # code path, the compiler would load it again.
    beam_path = Path.join(beam_dir, "#{module}.beam")
    File.rm_rf!(beam_path)
    unload(module)

    code = "defmodule #{inspect(module)} do use Hologram.Migration\n#{body}\nend"
    [{^module, bytecode}] = Code.compile_string(code, "app/migrations/20260813091522000.ex")

    File.write!(beam_path, bytecode)

    beam_path
  end

  # What the compiler tracer records when the module is compiled: the bytes its beam holds.
  defp report_compiled(module) do
    Tracer.trace({:on_module, File.read!(:code.which(module)), :none}, %Macro.Env{module: module})
  end

  # Puts the build dir and the static dir back as the snapshot has them: the build dir as a whole
  # (a few small files), the static dir by file name (bundles are named by their content hash, so
  # a file of the same name is the same file).
  defp restore_snapshot do
    clean_dir(@build_dir)
    File.cp_r!(@snapshot_build_dir, @build_dir)

    wanted =
      @snapshot_static_dir
      |> File.ls!()
      |> MapSet.new()

    present =
      @static_dir
      |> File.ls!()
      |> MapSet.new()

    present
    |> MapSet.difference(wanted)
    |> Enum.each(fn file_name ->
      file_path = Path.join(@static_dir, file_name)
      File.rm!(file_path)
    end)

    wanted
    |> MapSet.difference(present)
    |> Enum.each(fn file_name ->
      snapshot_file_path = Path.join(@snapshot_static_dir, file_name)
      file_path = Path.join(@static_dir, file_name)
      File.cp!(snapshot_file_path, file_path)
    end)
  end

  # Runs a compile that builds only the given ones of the pages it has to build, along with the
  # runtime and the chunks, and leaves the other pages pending.
  defp run_building(opts, page_modules) do
    next_batch = fn remaining_pages, _links ->
      case Enum.filter(page_modules, &MapSet.member?(remaining_pages, &1)) do
        [] -> :stop
        batch -> batch
      end
    end

    run(Keyword.put(opts, :next_batch, next_batch))
  end

  # Runs a compile that rebuilds the given pages with no edit, so that their MFA lists are kept: a VM
  # that did not build a page has no list of it.
  defp run_rebuilding(opts, page_modules) do
    run(opts)
    Cache.put_pending_pages(page_modules)
    run(opts)
  end

  # A build dir with nothing compiled.
  defp setup_empty_build_dir do
    build_dir = Path.join(@test_dir, "build_empty")
    clean_dir(build_dir)

    build_dir
  end

  # Forgets what the last compile kept, in the VM and on disk, and removes the bundles it built: what
  # the first compile in a fresh checkout finds. Cache.reset/0 alone is what the first compile in a
  # new VM finds, the compile state dump next to the call graph dump. The compile after it is a full
  # build, so a test that reads what a few pages hold uses run_rebuilding/2 instead.
  defp start_cold(opts) do
    Cache.reset()
    File.rm(@compile_inputs_path)
    clean_dir(opts[:static_dir])

    opts[:build_dir]
    |> Path.join(Reflection.compile_state_dump_file_name())
    |> File.rm()

    :ok
  end

  # Starts an OS process that lives until the calling process exits, which closes its stdin, and
  # returns its OS-level PID. Both programs read stdin until EOF.
  defp start_os_process do
    {executable, args} =
      case :os.type() do
        {:win32, _name} -> {"findstr", ["x"]}
        {:unix, _name} -> {"cat", []}
      end

    port =
      executable
      |> System.find_executable()
      |> then(&Port.open({:spawn_executable, &1}, [:binary, args: args]))

    {:os_pid, os_pid} = Port.info(port, :os_pid)

    os_pid
  end

  # The build digest of the bundles in the static dir.
  defp static_dir_build_digest(opts) do
    opts[:static_dir]
    |> Path.join("{chunk,data-model,page,runtime}-*.js")
    |> Path.wildcard()
    |> Enum.map(&%{static_bundle_path: &1})
    |> Compiler.build_digest()
  end

  defp test_build_artifacts(opts) do
    test_call_graph(opts)
    test_chunk_bundles(opts)
    test_chunk_registry_plt(opts)
    test_dirs(opts)
    test_module_info_plt(opts)
    test_page_bundles(opts)
    test_page_digest_plt(opts)
    test_index_needs_plt(opts)
    test_page_types_plt(opts)
    test_queries_plt(opts)
    test_runtime_bundle(opts)
  end

  # Takes the module out of the kept call graph, its reach and the IR PLT, while its beam stays: the
  # next compile that walks to it builds it again. A compile whose diff removed the module would keep
  # the calls other modules make to it, and with them its vertices in the reach, so those vertices are
  # taken out too, as if no code called it. Its BEAM file's info goes as well, since the walk takes a
  # module with one for a module already built. The walk runs with a module info PLT without the module,
  # as that compile's has none.
  defp take_out_of_graph(module) do
    %{call_graph: kept_call_graph, ir_plt: ir_plt, module_infos: module_infos} = cache_state()

    module_info_plt = PLT.start(items: Map.to_list(Map.delete(module_infos, module)))
    call_graph = %{kept_call_graph | module_info_plt: module_info_plt}
    diff = %{added_modules: [], edited_modules: [], removed_modules: [module]}

    CallGraph.patch(call_graph, diff)
    CallGraph.remove_vertices(call_graph, CallGraph.module_vertices(call_graph, module))
    assert CallGraph.build_reach(call_graph, fn _modules -> :ok end) == []
    PLT.delete(ir_plt, module)
    PLT.delete(kept_call_graph.erlang_info_plt, module)

    refute module in CallGraph.modules(call_graph)
  end

  # Keeps the build dir and the static dir of the compile just made, for restore_snapshot/0.
  defp take_snapshot do
    clean_dir(@snapshot_build_dir)
    File.cp_r!(@build_dir, @snapshot_build_dir)

    clean_dir(@snapshot_static_dir)
    File.cp_r!(@static_dir, @snapshot_static_dir)
  end

  defp test_call_graph(opts) do
    call_graph_dump_path = Path.join(opts[:build_dir], Reflection.call_graph_dump_file_name())
    assert File.exists?(call_graph_dump_path)

    erlang_info_plt = PLT.start()
    call_graph = CallGraph.start(erlang_info_plt: erlang_info_plt)

    assert CallGraph.load(call_graph, call_graph_dump_path) == :ok

    # The info of each Erlang module the walk reached is kept with the graph, its hand-ported
    # functions, found in the JavaScript sources, not among the compiled ones.
    lists_info = PLT.get!(erlang_info_plt, :lists)
    assert {:reverse, 2} in lists_info.skipped
    refute Map.has_key?(lists_info.compiled, {:reverse, 2})

    # The graph holds the modules the pages reach, and not the rest.
    assert Module1 in CallGraph.modules(call_graph)
    refute @unreached_module in CallGraph.modules(call_graph)

    assert CallGraph.has_vertex?(call_graph, Module2)

    # Erlang MFA edges are added during compilation
    assert CallGraph.has_edge?(call_graph, {:binary, :match, 2}, {:binary, :match, 3})

    # Dynamic dispatch edges are added during compilation
    assert CallGraph.has_edge?(call_graph, {Date, :new, 4}, {Calendar.ISO, :valid_date?, 3})
  end

  # The chunk bundles in the static dir are the ones the kept chunk state names, each with its
  # source map.
  defp test_chunk_bundles(opts) do
    bundle_infos = Map.values(cache_state().chunks.bundle_infos)

    chunk_bundle_paths =
      opts[:static_dir]
      |> Path.join("chunk-????????.js")
      |> Path.wildcard()
      |> Enum.sort()

    chunk_gzip_paths =
      opts[:static_dir]
      |> Path.join("chunk-????????.js.gz")
      |> Path.wildcard()
      |> Enum.sort()

    chunk_source_map_paths =
      opts[:static_dir]
      |> Path.join("chunk-????????.js.map")
      |> Path.wildcard()
      |> Enum.sort()

    assert chunk_bundle_paths != []

    assert chunk_bundle_paths ==
             bundle_infos
             |> Enum.map(& &1.static_bundle_path)
             |> Enum.sort()

    assert chunk_gzip_paths == Enum.map(chunk_bundle_paths, &Compiler.gzip_path/1)

    assert chunk_source_map_paths ==
             bundle_infos
             |> Enum.map(& &1.static_source_map_path)
             |> Enum.sort()
  end

  # The chunk registry dump names every page, and no chunk the static dir does not have. Its build
  # digest is the one of the bundles in the static dir.
  defp test_chunk_registry_plt(opts) do
    items = load_chunk_registry_items(opts)

    page_modules = for {{:page, page_module}, _digests} <- items, do: page_module

    chunk_digests =
      for {{kind, _type}, digests} <- items,
          kind in [:blame, :exception, :type],
          digest <- digests,
          uniq: true,
          do: digest

    page_digests =
      for {{:page, _page_module}, digests} <- items, digest <- digests, uniq: true, do: digest

    served_digests =
      opts[:static_dir]
      |> Path.join("chunk-????????.js")
      |> Path.wildcard()
      |> Enum.map(&Path.basename(&1, ".js"))
      |> Enum.map(&String.replace_prefix(&1, "chunk-", ""))

    assert Enum.sort(page_modules) == Enum.sort(list_test_pages())
    assert Enum.sort(chunk_digests) == Enum.sort(served_digests)
    assert page_digests -- served_digests == []
    assert items[:build_digest] == static_dir_build_digest(opts)

    test_registered_ported_functions(opts)
  end

  # The chunk registry dump names the ported functions of the runtime that is served, which has their
  # digest.
  defp test_registered_ported_functions(opts) do
    items = load_chunk_registry_items(opts)
    runtime = cache_state().runtime

    assert items[:ported_functions] ==
             Compiler.list_runtime_ported_function_names(runtime.subsystems, runtime.ported_mfas)

    assert items[:ported_functions_digest] ==
             Compiler.ported_functions_digest(items[:ported_functions])

    assert File.read!(runtime.bundle_info.static_bundle_path) =~ items[:ported_functions_digest]
  end

  defp test_dirs(opts) do
    assert File.exists?(opts[:build_dir])
    assert File.exists?(opts[:static_dir])
    assert File.exists?(opts[:tmp_dir])
  end

  defp test_module_info_plt(opts) do
    module_info_items = load_module_info_items(opts)

    assert map_size(module_info_items) > 500

    assert %{digest: digest, page?: true, component?: false} = module_info_items[Module1]
    assert is_integer(digest)
  end

  defp test_old_build_static_artifacts_cleanup(opts) do
    refute opts[:static_dir]
           |> Path.join("old_bundle_1.js")
           |> File.exists?()

    refute opts[:static_dir]
           |> Path.join("old_bundle_2.js")
           |> File.exists?()
  end

  defp test_page_bundles(opts) do
    num_page_bundles =
      opts[:static_dir]
      |> Path.join("page-*-????????.js")
      |> Path.wildcard()
      |> Enum.count()

    assert num_page_bundles == @num_pages

    num_page_gzip_copies =
      opts[:static_dir]
      |> Path.join("page-*-????????.js.gz")
      |> Path.wildcard()
      |> Enum.count()

    assert num_page_gzip_copies == @num_pages

    num_page_source_maps =
      opts[:static_dir]
      |> Path.join("page-*-????????.js.map")
      |> Path.wildcard()
      |> Enum.count()

    assert num_page_source_maps == @num_pages
  end

  defp test_page_digest_plt(opts) do
    page_digest_items = load_page_digest_items(opts)

    assert map_size(page_digest_items) == @num_pages

    assert page_digest_items[Module1] =~ ~r/^[A-Z2-7]{8}$/
  end

  defp test_page_types_plt(opts) do
    page_types_items =
      opts[:build_dir]
      |> Path.join(Reflection.page_types_plt_dump_file_name())
      |> load_plt_items()

    assert map_size(page_types_items) == @num_pages

    # The page renders a component whose derived field queries Entity2, so a session on it fills
    # that type first.
    assert Entity2 in page_types_items[PageModule18]
  end

  # The needs of what the server runs: here, a registered query's filter, an entity type's read
  # rule and a query server code writes (Hologram.Test.Fixtures.Compiler.QueryChains.Module6).
  defp test_index_needs_plt(opts) do
    dump_path = Path.join(opts[:build_dir], Reflection.index_needs_plt_dump_file_name())

    assert File.exists?(dump_path)

    plt = PLT.start()
    PLT.load(plt, dump_path)

    assert %{needs: needs} = PLT.get_all(plt)

    filter_need = %{
      table: "test_fixtures_entity_module2",
      eq: MapSet.new(["b"]),
      range: nil,
      range_sorted: false,
      order: [],
      nulls_first: MapSet.new(),
      null_checked: MapSet.new()
    }

    rule_need = %{
      table: "test_fixtures_entity_module41",
      eq: MapSet.new(["public"]),
      range: nil,
      range_sorted: false,
      order: [],
      nulls_first: MapSet.new(),
      null_checked: MapSet.new()
    }

    assert filter_need in needs
    assert rule_need in needs
    assert @query_shape_need in needs
  end

  defp load_index_needs(opts) do
    plt = PLT.start()
    PLT.load(plt, Path.join(opts[:build_dir], Reflection.index_needs_plt_dump_file_name()))

    PLT.get!(plt, :needs)
  end

  defp put_index_needs(needs, opts) do
    {plt, dump_path} = Compiler.build_index_needs_plt(needs, opts)
    PLT.dump(plt, dump_path)
  end

  defp test_queries_plt(opts) do
    queries_plt_dump_path = Path.join(opts[:build_dir], Reflection.queries_plt_dump_file_name())

    assert File.exists?(queries_plt_dump_path)

    queries_plt = PLT.start()
    PLT.load(queries_plt, queries_plt_dump_path)
    queries = PLT.get_all(queries_plt)

    query_cache_keys =
      queries
      |> Map.keys()
      |> Enum.sort()

    assert query_cache_keys == [:derived, :lazy_types, :permission_checking?, :synced_types]

    # Resolved by walking the query builder the derived field calls.
    assert queries.derived[{Entity36, :unread_count}] ==
             {:query,
              %Query{
                cardinality: :count,
                entity: Entity33,
                filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                source: {Entity36, [:channel, :messages]}
              }}

    # The fixtures hold a page whose template checks permissions.
    assert queries.permission_checking?

    # PageModule18 renders a component querying Entity2, a checking browser holds grant rows, and no
    # browser code reads Entity10.
    assert Entity2 in queries.synced_types
    assert RoleGrant in queries.synced_types
    refute Entity10 in queries.synced_types

    # Lazy types are synced types declared lazy, and stay among the synced types.
    assert Enum.sort(queries.lazy_types) ==
             queries.synced_types
             |> Enum.filter(&Reflection.lazy_entity?/1)
             |> Enum.sort()

    # A session fills a page's types out of the synced ones, so the two dumps have to agree.
    page_types_items =
      opts[:build_dir]
      |> Path.join(Reflection.page_types_plt_dump_file_name())
      |> load_plt_items()

    for {_page_module, page_types} <- page_types_items do
      assert page_types -- queries.synced_types == []
    end
  end

  # The runtime bundle and the error bundle, each with its gzip copy and its source map.
  defp test_runtime_bundle(opts) do
    for name <- ["runtime", "runtime-errors"], suffix <- [".js", ".js.gz", ".js.map"] do
      paths =
        opts[:static_dir]
        |> Path.join("#{name}-????????#{suffix}")
        |> Path.wildcard()

      assert [_path] = paths
    end
  end

  # Waits until the given process sleeps, which the compiler does only between two tries to take one of
  # its locks.
  defp wait_for_lock_wait(pid, timeout_ms, end_time \\ nil) do
    end_time = end_time || System.system_time(:millisecond) + timeout_ms

    stacktrace =
      case Process.info(pid, :current_stacktrace) do
        {:current_stacktrace, stacktrace} -> stacktrace
        nil -> flunk("Process exited without waiting for a lock")
      end

    cond do
      Enum.any?(stacktrace, &match?({:timer, :sleep, _arity, _location}, &1)) ->
        :ok

      System.system_time(:millisecond) > end_time ->
        flunk("Process did not wait for a lock within timeout")

      true ->
        Process.sleep(10)
        wait_for_lock_wait(pid, timeout_ms, end_time)
    end
  end

  # Helper function to wait for a file to appear with content and return the content. An empty one is
  # in the middle of being written.
  defp wait_for_file(path, timeout_ms, end_time \\ nil) do
    end_time = end_time || System.system_time(:millisecond) + timeout_ms

    if System.system_time(:millisecond) > end_time do
      flunk("File did not appear within timeout")
    end

    if File.exists?(path) do
      case File.read(path) do
        {:ok, content} when content != "" ->
          content

        _empty_or_error ->
          Process.sleep(10)
          wait_for_file(path, timeout_ms, end_time)
      end
    else
      Process.sleep(10)
      wait_for_file(path, timeout_ms, end_time)
    end
  end

  # Appends a comment to the copy of a JavaScript fixture (see import_fixture_copy/1) while the
  # function runs, and restores it after: the file's content moves, its meaning does not. The file
  # keeps its old mtime throughout, so that no bundle records it as written during the bundling (see
  # Hologram.Compiler.bundle/4).
  defp with_edited_fixture(file_name, fun) do
    path = Path.join(@js_fixtures_dir, file_name)
    content = File.read!(path)
    %File.Stat{mtime: mtime} = File.stat!(path, time: :posix)

    File.write!(path, content <> "\n// edited\n")
    File.touch!(path, mtime)

    try do
      fun.()
    after
      File.write!(path, content)
      File.touch!(path, mtime)
    end
  end

  # What a build from scratch makes of the current sources: nothing kept, in the VM or on disk. It
  # builds the given pages and no others, which is what keeps it cheap (see put_incremental_pages/1).
  defp build_from_scratch(opts) do
    Cache.reset()
    clean_dir(opts[:build_dir])
    clean_dir(opts[:static_dir])

    record = build_incrementally(opts)

    built_pages = for {{:page, page_module}, _digest} <- record.bundles, do: page_module
    assert Enum.sort(built_pages) == Enum.sort(opts[:page_modules])

    record
  end

  # Leaves the build dir and the static dir as a build from scratch of the unedited fake app left them,
  # with nothing in memory, and returns the record of that build. The first call makes the build and
  # keeps it for the others. The next compile starts like in a new VM: it keeps no IR and lists what a
  # page holds only for the pages it builds. A test about a running VM compiles once more before its
  # first edit, and one that ends with assert_equals_scratch/2, which checks the kept IR, starts from
  # build_from_scratch/1 instead.
  defp restore_initial_build(opts) do
    snapshot_build_dir = Path.join(@incremental_snapshot_dir, "build")
    snapshot_static_dir = Path.join(@incremental_snapshot_dir, "static")
    record_path = Path.join(@incremental_snapshot_dir, "record")

    inputs = %{
      beam_digests: incremental_beam_digests(),
      component_modules: opts[:component_modules],
      page_modules: opts[:page_modules]
    }

    if !File.exists?(record_path) do
      record = build_from_scratch(opts)

      clean_dir(@incremental_snapshot_dir)
      File.cp_r!(opts[:build_dir], snapshot_build_dir)
      File.cp_r!(opts[:static_dir], snapshot_static_dir)

      # Written last, since the file is what says that there is a snapshot.
      File.write!(record_path, :erlang.term_to_binary({inputs, record}))
    end

    {snapshot_inputs, record} =
      record_path
      |> File.read!()
      |> :erlang.binary_to_term()

    # The build is the one of the unedited sources and of the describe's own opts.
    assert inputs == snapshot_inputs

    clean_dir(opts[:build_dir])
    File.cp_r!(snapshot_build_dir, opts[:build_dir])
    clean_dir(opts[:static_dir])
    File.cp_r!(snapshot_static_dir, opts[:static_dir])

    # With it in place, the next run would return :noop in the test that made the snapshot.
    File.rm!(@compile_inputs_path)
    Cache.reset()

    record
  end

  # Has the compiles build the fake app's pages, as they are now, and three fixture pages an app-wide
  # change can move: the call gate, the held types and a module compiled from its BEAM file. They are
  # there for an edit to rebuild wrongly. A test that adds a page to the fake app calls this again.
  defp put_incremental_pages(opts) do
    incremental_pages =
      Enum.filter(
        list_test_pages(),
        &String.starts_with?(inspect(&1), "#{inspect(IncrementalBuild)}.")
      )

    fixture_pages = [@reflection_open_page, @reflection_held_types_page, Module18]

    Keyword.put(opts, :page_modules, incremental_pages ++ fixture_pages)
  end

  # Compiles on top of what the last compile left, and returns what the compile built and kept: the
  # digest of each bundle, what it built and how many bundles that was, the modules with kept IR, the
  # functions each bundle holds (of the pages, only those built in this VM), the modules the bundles
  # reach, the names of the files in the static dir and what the call graph holds.
  defp build_incrementally(opts) do
    {record_built, recorded_built} = record_calls()

    built_count =
      count_built_bundles(fn ->
        assert run(Keyword.put(opts, :bundles_built, record_built)) == :ok
      end)

    built_entries =
      recorded_built.()
      |> Enum.concat()
      |> Enum.sort()

    %{
      chunks: chunks,
      data_layer: data_layer,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      page_mfas_plt: page_mfas_plt,
      pages_plt: pages_plt,
      runtime: runtime
    } = Cache.get()

    page_digests =
      for {page_module, digest} <- load_page_digest_items(opts),
          do: {{:page, page_module}, digest}

    chunk_digests =
      for {signature, bundle_info} <- chunks.bundle_infos,
          do: {{:chunk, Enum.sort(signature)}, bundle_info.digest}

    chunk_mfas =
      chunks.mfas_by_signature
      |> Map.values()
      |> Enum.concat()

    mfas_by_chunk =
      for {signature, mfas} <- chunks.mfas_by_signature,
          do: {{:chunk, Enum.sort(signature)}, mfas}

    mfas_by_page =
      for {page_module, mfas} <- PLT.get_all(page_mfas_plt), do: {{:page, page_module}, mfas}

    modules_by_page =
      pages_plt
      |> PLT.get_all()
      |> Enum.map(fn {page_module, page_state} -> {page_module, page_state.modules} end)

    ir_modules =
      ir_plt
      |> list_ir_modules()
      |> MapSet.new()

    reached_modules =
      runtime.mfas
      |> Enum.concat(chunk_mfas)
      |> Compiler.list_kept_modules(modules_by_page, module_info_plt)
      |> MapSet.new()

    # The compile keeps the IR of the modules the derived definitions were resolved from too. One
    # whose functions were only run or captured has none built.
    kept_modules =
      data_layer.derived.read_modules
      |> MapSet.new()
      |> MapSet.intersection(ir_modules)
      |> MapSet.union(reached_modules)

    static_files =
      opts[:static_dir]
      |> File.ls!()
      |> MapSet.new()

    %{
      bundles: Map.new([{:runtime, runtime.bundle_info.digest} | page_digests ++ chunk_digests]),
      built: {built_count, built_entries},
      graph: graph_record(),
      ir_modules: ir_modules,
      kept_modules: kept_modules,
      mfas_by_bundle: Map.new([{:runtime, runtime.mfas} | mfas_by_page ++ mfas_by_chunk]),
      reached_modules: reached_modules,
      static_files: static_files
    }
  end

  # What the kept call graph holds, and what is derived from it alone, by name, a set each: its
  # vertices, edges and modules, the modules with an Erlang info, what the walk of the pages and the
  # runtime reached, and the applications it reaches.
  defp graph_record do
    %{apps: apps, call_graph: call_graph, erlang_info_plt: erlang_info_plt} = Cache.get()

    reach =
      call_graph.pid
      |> Agent.get(& &1.reach)
      # The walk of server code stops at OTP vertices, so whether it finds one of a module that client
      # code gets built depends on the round, and nothing reads it.
      |> Map.update!(:server_vertices, &MapSet.reject(&1, fn v -> CallGraph.otp_vertex?(v) end))
      |> Map.new(fn {name, items} -> {{:reach, name}, MapSet.new(items)} end)

    Map.merge(reach, %{
      apps: MapSet.new(apps),
      edges: MapSet.new(CallGraph.edges(call_graph)),
      erlang_infos: MapSet.new(PLT.keys(erlang_info_plt)),
      modules: CallGraph.modules(call_graph),
      vertices: MapSet.new(CallGraph.vertices(call_graph))
    })
  end

  # The sources of the fake app before any edit, one module each, a module after the ones it calls,
  # so that none compiles with an undefined function warning.
  defp incremental_sources do
    [
      {IncrementalBuild.DroppedHelper,
       """
       defmodule Hologram.Test.IncrementalBuild.DroppedHelper do
         def text, do: "dropped"
       end
       """},
      {IncrementalBuild.SplitHelper, split_helper_source()},
      {IncrementalBuild.AddedHelper, added_helper_source("added")},
      # Nothing names it. A step makes it a struct.
      {IncrementalBuild.Plain,
       """
       defmodule Hologram.Test.IncrementalBuild.Plain do
         def text, do: "plain"
       end
       """},
      {IncrementalBuild.Struct1,
       """
       defmodule Hologram.Test.IncrementalBuild.Struct1 do
         defstruct []
       end
       """},
      # No page names the struct, so the implementation goes into a chunk.
      {String.Chars.Hologram.Test.IncrementalBuild.Struct1, struct_impl_source("struct")},
      # The broadcast puts the component in the runtime bundle.
      {IncrementalBuild.BroadcastComponent, broadcast_component_source("broadcast")},
      {IncrementalBuild.Broadcaster, broadcaster_source()},
      {IncrementalBuild.Layout,
       """
       defmodule Hologram.Test.IncrementalBuild.Layout do
         use Hologram.Component

         def template do
           ~HOLO"<slot />"
         end
       end
       """},
      {IncrementalBuild.Shared, shared_source("shared")},
      # It calls and captures a module the steps write only later.
      {IncrementalBuild.Page1,
       page_source(
         "Page1",
         "{IncrementalBuild.DroppedHelper.text()}{IncrementalBuild.SplitHelper.text_1()}{IncrementalBuild.LateHelper.text()}{Enum.map_join([1], &IncrementalBuild.LateHelper.suffix/1)}<IncrementalBuild.Shared />"
       )},
      {IncrementalBuild.InitHelper,
       """
       defmodule Hologram.Test.IncrementalBuild.InitHelper do
         def text, do: "init"
       end
       """},
      {IncrementalBuild.InitProtocol,
       """
       defprotocol Hologram.Test.IncrementalBuild.InitProtocol do
         def text(value)
       end
       """},
      {IncrementalBuild.InitProtocol.Integer,
       """
       defimpl Hologram.Test.IncrementalBuild.InitProtocol, for: Integer do
         def text(_value), do: Hologram.Test.IncrementalBuild.InitHelper.text()
       end
       """},
      {IncrementalBuild.Page2, page_2_source()}
    ]
  end

  # The modules the incremental build tests write for the first time, which the sources before any edit
  # don't have.
  defp incremental_late_modules do
    [
      IncrementalBuild.LateCallee,
      IncrementalBuild.LateHelper,
      IncrementalBuild.OperationAsker,
      IncrementalBuild.OperationAskerCaller,
      IncrementalBuild.QuotaError,
      IncrementalBuild.UnusedComponent
    ]
  end

  # The edits of the incremental build test, in order.
  defp incremental_steps do
    [
      drop_calls: fn ->
        edit_incremental_source(
          IncrementalBuild.Page1,
          page_source(
            "Page1",
            "{IncrementalBuild.LateHelper.text()}{Enum.map_join([1], &IncrementalBuild.LateHelper.suffix/1)}<IncrementalBuild.Shared />"
          )
        )
      end,
      remove_module: fn ->
        delete_incremental_beam(IncrementalBuild.DroppedHelper)
        write_incremental_manifest()
      end,
      add_call: fn ->
        edit_incremental_source(
          IncrementalBuild.Shared,
          shared_source("shared {Hologram.Test.IncrementalBuild.AddedHelper.text()}")
        )
      end,
      # Function bodies only, in one step, since each step costs a build from scratch.
      change_bodies: fn ->
        edit_incremental_source(IncrementalBuild.AddedHelper, added_helper_source("edited"))

        edit_incremental_source(
          String.Chars.Hologram.Test.IncrementalBuild.Struct1,
          struct_impl_source("edited")
        )

        edit_incremental_source(
          IncrementalBuild.BroadcastComponent,
          broadcast_component_source("edited")
        )
      end,
      # A module only Page2 calls by then.
      remove_called_module: fn ->
        delete_incremental_beam(IncrementalBuild.SplitHelper)
        write_incremental_manifest()
      end,
      # The removed module back, and a module only Page1 has called from the start, which calls a
      # module nothing else reaches, so that each page is rebuilt for one of them.
      restore_module: fn ->
        edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source())

        edit_incremental_source(IncrementalBuild.LateCallee, """
        defmodule Hologram.Test.IncrementalBuild.LateCallee do
          def text, do: "late callee"
        end
        """)

        edit_incremental_source(IncrementalBuild.LateHelper, """
        defmodule Hologram.Test.IncrementalBuild.LateHelper do
          def text, do: Hologram.Test.IncrementalBuild.LateCallee.text()

          def suffix(_value), do: "!"
        end
        """)
      end,
      # The template calls a protocol only the page's init/3 has called, on the server, so the client
      # gets the implementation and the module only the implementation calls.
      call_init_code_from_template: fn ->
        edit_incremental_source(
          IncrementalBuild.Page2,
          page_2_source("{IncrementalBuild.InitProtocol.text(1)}")
        )
      end,
      # A new exception and a module that becomes a struct, which nothing names, so that only their
      # chunks hold them.
      add_struct_types: fn ->
        edit_incremental_source(IncrementalBuild.QuotaError, """
        defmodule Hologram.Test.IncrementalBuild.QuotaError do
          defexception [:limit]

          def message(error), do: "quota of \#{error.limit} exceeded"
        end
        """)

        edit_incremental_source(IncrementalBuild.Plain, """
        defmodule Hologram.Test.IncrementalBuild.Plain do
          defstruct [:text]
        end
        """)
      end,
      # Only init/3 calls the protocol again.
      drop_init_code_from_template: fn ->
        edit_incremental_source(IncrementalBuild.Page2, page_2_source())
      end
    ]
  end

  defp added_helper_source(text) do
    """
    defmodule Hologram.Test.IncrementalBuild.AddedHelper do
      def text, do: "#{text}"
    end
    """
  end

  defp broadcast_component_source(markup) do
    """
    defmodule Hologram.Test.IncrementalBuild.BroadcastComponent do
      use Hologram.Component

      def template do
        ~HOLO"#{markup}"
      end
    end
    """
  end

  defp broadcaster_source do
    """
    defmodule Hologram.Test.IncrementalBuild.Broadcaster do
      alias Hologram.Test.IncrementalBuild.BroadcastComponent

      def notify do
        Hologram.Realtime.broadcast_action(:channel, :show, %{component: BroadcastComponent})
      end
    end
    """
  end

  # A page whose init/3 calls a protocol, which its template calls only with the markup given.
  defp page_2_source(markup \\ "") do
    page_source(
      "Page2",
      "{IncrementalBuild.SplitHelper.text_2()}<IncrementalBuild.Shared />#{markup}",
      """
      def init(_params, component, _server) do
        put_state(component, :text, IncrementalBuild.InitProtocol.text(1))
      end
      """
    )
  end

  # A module whose ask/1 asks about the given operation.
  defp operation_asker_source(operation) do
    """
    defmodule Hologram.Test.IncrementalBuild.OperationAsker do
      def ask(entity), do: Hologram.Auth.can?(nil, #{inspect(operation)}, entity)
    end
    """
  end

  defp page_source(name, markup, init_code \\ "") do
    """
    defmodule Hologram.Test.IncrementalBuild.#{name} do
      use Hologram.Page

      alias Hologram.Test.IncrementalBuild

      @compile {:no_warn_undefined, Hologram.Test.IncrementalBuild.LateHelper}

      route "/hologram-test-incremental-build-#{String.downcase(name)}"

      layout IncrementalBuild.Layout

      #{init_code}
      def template do
        ~HOLO"#{markup}"
      end
    end
    """
  end

  defp shared_source(markup) do
    """
    defmodule Hologram.Test.IncrementalBuild.Shared do
      use Hologram.Component

      def template do
        ~HOLO"#{markup}"
      end
    end
    """
  end

  defp split_helper_source(text_1 \\ "split 1") do
    """
    defmodule Hologram.Test.IncrementalBuild.SplitHelper do
      def text_1, do: "#{text_1}"

      def text_2, do: "split 2"
    end
    """
  end

  defp struct_impl_source(text) do
    """
    defimpl String.Chars, for: Hologram.Test.IncrementalBuild.Struct1 do
      def to_string(_struct), do: "#{text}"
    end
    """
  end

  # A page whose action runs the given code. Its params and the component are in scope.
  defp waiting_page_source(name, markup, text_code) do
    """
    defmodule Hologram.Test.IncrementalBuild.#{name} do
      use Hologram.Page

      alias Hologram.Test.IncrementalBuild

      route "/hologram-test-incremental-build-#{String.downcase(name)}"

      layout IncrementalBuild.Layout

      def template do
        ~HOLO"#{markup}"
      end

      def action(:show, params, component) do
        %{component | state: %{text: #{text_code}}}
      end
    end
    """
  end

  defp waiting_protocol_source do
    """
    defprotocol Hologram.Test.IncrementalBuild.WaitingProtocol do
      def text(value, task)
    end
    """
  end

  defp waiting_protocol_impl_source(text_code) do
    """
    defimpl Hologram.Test.IncrementalBuild.WaitingProtocol,
      for: Hologram.Test.IncrementalBuild.Struct1 do
      def text(_struct, task), do: #{text_code}
    end
    """
  end

  # Puts the given code in the implementation that goes into Struct1's chunk.
  defp edit_struct_impl(text_code) do
    edit_incremental_source(String.Chars.Hologram.Test.IncrementalBuild.Struct1, """
    defimpl String.Chars, for: Hologram.Test.IncrementalBuild.Struct1 do
      def to_string(_struct), do: #{text_code}
    end
    """)
  end

  # Adds a protocol, its implementation for a struct no page names, which doesn't wait for a task,
  # and a page whose action runs the given code, to the fake app.
  defp write_waiting_sources(page_text_code) do
    on_exit(fn ->
      Enum.each(
        [IncrementalBuild.WaitingPage, @waiting_protocol_impl, IncrementalBuild.WaitingProtocol],
        &unload/1
      )
    end)

    edit_incremental_source(IncrementalBuild.WaitingProtocol, waiting_protocol_source())
    edit_waiting_protocol_impl("{:plain, task}")

    edit_incremental_source(
      IncrementalBuild.WaitingPage,
      waiting_page_source("WaitingPage", "waiting", page_text_code)
    )
  end

  # A module that is an Ecto repo, or one with a function a repo has too.
  defp repo_source(true) do
    """
    defmodule Hologram.Test.IncrementalBuild.Repo do
      use Ecto.Repo, otp_app: :hologram, adapter: Ecto.Adapters.Postgres
    end
    """
  end

  defp repo_source(false) do
    """
    defmodule Hologram.Test.IncrementalBuild.Repo do
      def all(_queryable), do: "plain rows"
    end
    """
  end

  # Builds the fake app with a module that isn't an Ecto repo and that only the client code of the given
  # bundle calls, a page's or the chunk's of Struct1. Then turns the module into a repo and back, and
  # checks that each change rebuilds the bundle and no other, and that each build has the call raise the
  # server-only error when the module is a repo, and the module's function when it isn't.
  defp test_repo_changes(bundle, opts) do
    on_exit(fn -> Enum.each([IncrementalBuild.RepoPage, IncrementalBuild.Repo], &unload/1) end)

    edit_incremental_source(IncrementalBuild.Repo, repo_source(false))

    call = "Hologram.Test.IncrementalBuild.Repo.all(:items)"

    case bundle do
      {:page, IncrementalBuild.RepoPage} ->
        edit_incremental_source(
          IncrementalBuild.RepoPage,
          page_source("RepoPage", "{#{call}}")
        )

      {:chunk, _signature} ->
        edit_struct_impl(call)
    end

    opts = put_incremental_pages(opts)

    plain_scratch_record = build_from_scratch(opts)
    assert_repo_call(bundle, false, plain_scratch_record)

    edit_incremental_source(IncrementalBuild.Repo, repo_source(true))

    repo_record = build_incrementally(opts)
    assert_repo_call(bundle, true, repo_record)
    assert repo_record.built == expected_built([bundle])

    repo_scratch_record = build_from_scratch(opts)
    assert_repo_call(bundle, true, repo_scratch_record)
    assert_equals_scratch_record(repo_record, repo_scratch_record)

    edit_incremental_source(IncrementalBuild.Repo, repo_source(false))

    plain_record = build_incrementally(opts)
    assert_repo_call(bundle, false, plain_record)
    assert plain_record.built == expected_built([bundle])

    assert_equals_scratch_record(plain_record, plain_scratch_record)
  end

  # The graph holds the module only when client code can run its function.
  defp assert_repo_call(bundle, repo?, record) do
    js = bundle_js(bundle)

    assert js =~ ~r/"all",\[[^\]]*\],"[^"]+"\)/ == repo?

    assert defined_in_minified?(js, "defineErlangFunction", IncrementalBuild.Repo, "all", 1) ==
             not repo?

    assert {IncrementalBuild.Repo, :all, 1} in record.mfas_by_bundle[bundle] == not repo?
    assert IncrementalBuild.Repo in record.graph.modules == not repo?
  end

  # The reflection functions of the Ecto schema fixture in the chunks of the given build.
  defp list_schema_chunk_functions(record) do
    for {{:chunk, _types}, mfas} <- record.mfas_by_bundle,
        {@reflection_schema, name, arity} when name in [:__changeset__, :__schema__] <- mfas,
        do: {name, arity}
  end

  defp edit_waiting_protocol_impl(text_code) do
    edit_incremental_source(@waiting_protocol_impl, waiting_protocol_impl_source(text_code))
  end

  # Adds a protocol with an implementation for Any only to the fake app, consolidated, so that its
  # dispatcher has the implementation hard-coded, and a page whose action calls it. The runtime bundle
  # holds the protocol and the implementation, so the page's own modules have neither.
  defp write_pausing_sources do
    on_exit(fn ->
      Enum.each(
        [IncrementalBuild.PausingPage, @pausing_protocol_impl, IncrementalBuild.PausingProtocol],
        &unload/1
      )
    end)

    protocol = IncrementalBuild.PausingProtocol

    edit_incremental_source(protocol, """
    defprotocol Hologram.Test.IncrementalBuild.PausingProtocol do
      @fallback_to_any true

      def text(value)
    end
    """)

    edit_pausing_protocol_impl("{value}")

    {:ok, consolidated} = Protocol.consolidate(protocol, [Any])

    protocol
    |> incremental_beam_path()
    |> File.write!(consolidated)

    unload(protocol)

    edit_incremental_source(
      IncrementalBuild.BroadcastComponent,
      broadcast_component_source("{Hologram.Test.IncrementalBuild.PausingProtocol.text(:value)}")
    )

    edit_incremental_source(
      IncrementalBuild.PausingPage,
      waiting_page_source(
        "PausingPage",
        "pausing",
        "IncrementalBuild.PausingProtocol.text(params.value)"
      )
    )
  end

  defp edit_pausing_protocol_impl(text_code) do
    edit_incremental_source(@pausing_protocol_impl, """
    defimpl Hologram.Test.IncrementalBuild.PausingProtocol, for: Any do
      def text(value), do: #{text_code}
    end
    """)
  end

  # Compiles the module's source into the fake app, as a Mix compile after an edit does. The module
  # is left unloaded, so that it is read from its beam.
  defp edit_incremental_source(module, code) do
    # With the old beam in place, the compiler would warn that the module is redefined.
    delete_incremental_beam(module)

    [{^module, bytecode}] = Code.compile_string(code, "app/#{Macro.underscore(module)}.ex")

    module
    |> incremental_beam_path()
    |> File.write!(bytecode)

    unload(module)

    write_incremental_manifest()
  end

  defp delete_incremental_beam(module) do
    module
    |> incremental_beam_path()
    |> File.rm_rf!()

    unload(module)
  end

  defp incremental_beam_path(module), do: Path.join(@incremental_ebin_dir, "#{module}.beam")

  defp incremental_beam_digests do
    @incremental_ebin_dir
    |> File.ls!()
    |> Map.new(fn file_name ->
      content =
        @incremental_ebin_dir
        |> Path.join(file_name)
        |> File.read!()

      {file_name, :erlang.md5(content)}
    end)
  end

  # Mix rewrites the manifest with every compile of the app's modules. While it stays as it was, the
  # first compile in a new VM finds nothing changed.
  defp write_incremental_manifest do
    FileUtils.write_p!(
      @incremental_manifest_path,
      "manifest #{System.unique_integer([:positive])}"
    )
  end

  # Puts the sources of the fake app back as they are before any edit, without the modules the steps
  # write for the first time.
  defp write_incremental_sources do
    Enum.each(incremental_late_modules(), &delete_incremental_beam/1)

    Enum.each(incremental_sources(), fn {module, code} ->
      edit_incremental_source(module, code)
    end)
  end

  # Whether Page1's bundle has the split helper's text_1/0.
  defp split_helper_compiled? do
    IncrementalBuild.Page1
    |> page_bundle_js()
    |> defined_in_minified?("defineErlangFunction", IncrementalBuild.SplitHelper, "text_1", 0)
  end

  # The bundles only one of the two builds has, or whose digests differ.
  defp list_changed_bundles(record_1, record_2) do
    record_1.bundles
    |> Map.merge(record_2.bundles)
    |> Map.keys()
    |> Enum.filter(&(record_1.bundles[&1] != record_2.bundles[&1]))
    |> Enum.sort()
  end

  # What a build that builds only the given bundles records as built: how many they are, and what the
  # :bundles_built option is told, which does not say which chunks. The runtime's is built with the
  # error bundle.
  defp expected_built(bundles) do
    entries =
      bundles
      |> Enum.map(fn
        :runtime -> :runtime
        {:chunk, _signature} -> :chunks
        {:page, page_module} -> page_module
      end)
      |> Enum.uniq()
      |> Enum.sort()

    error_bundle_count = Enum.count(bundles, &(&1 == :runtime))

    {length(bundles) + error_bundle_count, entries}
  end

  # What the call graph of an incremental build has too much or too little of, next to the one of the
  # build from scratch of the same sources, by name.
  defp list_graph_differences(record, scratch_record) do
    for {name, items} <- record.graph,
        scratch_items = scratch_record.graph[name],
        {kind, [_item | _items] = different_items} <- [
          leftover: list_missing(scratch_items, items),
          missing: list_missing(items, scratch_items)
        ] do
      {kind, name, different_items}
    end
  end

  # What sets an incremental build apart from the build from scratch of the same sources, by name.
  defp list_differences(vm, record, scratch_record) do
    [
      graph: list_graph_differences(record, scratch_record),
      changed_bundles: list_changed_bundles(record, scratch_record),
      # Compared, so that a wrong page state can't hide a leftover.
      reached_modules:
        record.reached_modules
        |> MapSet.symmetric_difference(scratch_record.reached_modules)
        |> Enum.sort(),
      leftover_ir: list_missing(scratch_record.kept_modules, record.ir_modules),
      # The digests above are only recorded ones, so they can name a bundle whose file is gone.
      missing_static_files: list_missing(record.static_files, scratch_record.static_files),
      leftover_static_files: list_missing(scratch_record.static_files, record.static_files),
      missing_ir: list_missing(record.ir_modules, list_needed_ir(vm, scratch_record))
    ]
  end

  # Asserts that the incremental build of the current sources has what a build from scratch of them has,
  # and nothing it doesn't.
  defp assert_equals_scratch(record, opts) do
    assert_equals_scratch_record(record, build_from_scratch(opts))
  end

  # Same, with the build from scratch of the current sources made already.
  defp assert_equals_scratch_record(record, scratch_record) do
    differences = list_differences(:running_vm, record, scratch_record)
    assert Enum.reject(differences, fn {_name, items} -> items == [] end) == []
  end

  # The wanted items the set does not hold, sorted.
  defp list_missing(set, wanted) do
    wanted
    |> MapSet.difference(set)
    |> Enum.sort()
  end

  # The modules whose IR a build has to keep: all that the bundles reach, in the VM that built them all,
  # and the modules the derived definitions were resolved from. The dumps hold no IR and the bundles
  # are compiled from the BEAM files, so a new VM has to keep none.
  defp list_needed_ir(:running_vm, scratch_record), do: scratch_record.kept_modules

  defp list_needed_ir(_new_vm, _scratch_record), do: MapSet.new()

  setup_all do
    original_hologram_start_flag = System.get_env("HOLOGRAM_START")
    System.put_env("HOLOGRAM_START", "1")

    on_exit(fn ->
      Cache.reset()

      if original_hologram_start_flag do
        System.put_env("HOLOGRAM_START", original_hologram_start_flag)
      else
        System.delete_env("HOLOGRAM_START")
      end
    end)

    clean_dir(@test_dir)
    File.mkdir!(@build_dir)

    File.mkdir_p!(@manifest_dir)
    File.write!(@manifest_path, "manifest 1")

    opts = [
      build_dir: @build_dir,
      build_lib_dir: @build_lib_dir,
      component_modules: list_test_components(),
      esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
      ignored_modules: @ignored_modules,
      js_dir: @lib_js_dir,
      legacy_bundles_dir: @legacy_bundles_dir,
      static_dir: @static_dir,
      tmp_dir: @tmp_dir
    ]

    # One finished compile, which every test starts from (see restore_snapshot/0).
    run(opts)
    assert_names_no_ignored_fixture()
    take_snapshot()

    [opts: opts]
  end

  setup do
    File.rm(@lock_path)

    clean_dir(@tmp_dir)

    # Every test starts where the compile in setup_all ended: everything built, nothing in memory.
    # The compile inputs dump goes after the restore: with it in place a run returns :noop before
    # compiling, and every test here is about a run that compiles.
    restore_snapshot()
    File.rm(@compile_inputs_path)
    Cache.reset()
  end

  # The fixture above cannot be generated, so it has to be kept by hand. These two tests fail by
  # name on anything the entity macro gains, instead of the mapping-error test failing with an
  # undefined function the day the compile task reads it first.
  test "the hand-written entity fixture exports every function the entity macro generates" do
    macro_functions = Entity1.__info__(:functions)
    fixture_functions = InvalidMappingEntityFixture.__info__(:functions)

    missing = macro_functions -- fixture_functions

    assert missing == []
  end

  test "the hand-written entity fixture carries every field the entity macro derives" do
    macro_fields =
      %Entity1{}
      |> Map.from_struct()
      |> Map.keys()
      |> MapSet.new()

    fixture_fields =
      InvalidMappingEntityFixture
      |> struct()
      |> Map.from_struct()
      |> Map.keys()
      |> MapSet.new()

    assert MapSet.difference(macro_fields, fixture_fields) == MapSet.new()
  end

  # The script finds the tests by this pattern. It would run a test the pattern misses in every
  # process, and in none the test before a line that matches but starts no test.
  test "the pattern in compile_task_tests.sh finds the line of every test and no other line" do
    script =
      Reflection.root_dir()
      |> Path.join(".github/scripts/compile_task_tests.sh")
      |> File.read!()

    [_match, pattern] = Regex.run(~r/^test_pattern='(.+)'$/m, script)
    regex = Regex.compile!(pattern)

    numbered_lines =
      __ENV__.file
      |> File.stream!()
      |> Enum.with_index(1)

    matched_lines = for {line, number} <- numbered_lines, line =~ regex, do: number

    # The tests a loop defines share a line.
    test_lines =
      __MODULE__.__ex_unit__().tests
      |> Enum.map(& &1.tags.line)
      |> Enum.uniq()
      |> Enum.sort()

    assert matched_lines == test_lines
  end

  # The one test that leaves nothing of the test project out (see @kept_fixtures).
  @tag timeout: 600_000
  test "builds every page and every struct type of the whole test project", %{opts: opts} do
    whole_opts = Keyword.drop(opts, [:component_modules, :ignored_modules, :page_modules])

    start_cold(whole_opts)
    assert run(whole_opts) == :ok

    pages = Reflection.list_pages()
    page_digests = load_page_digest_items(whole_opts)

    assert length(pages) > @num_pages
    assert MapSet.new(page_digests, &elem(&1, 0)) == MapSet.new(pages)

    static_files = File.ls!(whole_opts[:static_dir])

    missing_page_bundles =
      Enum.reject(page_digests, fn {_page_module, digest} ->
        Enum.any?(static_files, &String.ends_with?(&1, "-#{digest}.js"))
      end)

    assert missing_page_bundles == []

    struct_types =
      for {module, %{struct?: true}} <- load_module_info_items(whole_opts), do: module

    chunk_registry_items = load_chunk_registry_items(whole_opts)

    types_with_chunk =
      for type <- struct_types,
          digests = Map.get(chunk_registry_items, {:type, type}, []),
          Enum.any?(digests, &("chunk-#{&1}.js" in static_files)),
          do: type

    # A type the runtime bundle holds whole has no chunk.
    runtime_mfas = MapSet.new(cache_state().runtime.mfas)

    lost_types =
      Enum.reject(struct_types -- types_with_chunk, &({&1, :__struct__, 0} in runtime_mfas))

    assert lost_types == []
    assert length(types_with_chunk) > 500
  end

  describe "clean/0" do
    setup do
      build_path = Path.join(@test_dir, "clean_build")
      clean_dir(build_path)

      # Mix takes them over the project's build path, so the tests would clean the build they run from.
      build_env_vars = ["MIX_BUILD_PATH", "MIX_BUILD_ROOT"]
      original_env = Map.new(build_env_vars, &{&1, System.get_env(&1)})
      on_exit(fn -> System.put_env(original_env) end)
      Enum.each(build_env_vars, &System.delete_env/1)

      [build_path: build_path]
    end

    test "removes the build dir's files and dirs in every env", %{build_path: build_path} do
      build_dirs =
        for env <- ["dev", "prod", "test"] do
          build_dir = Path.join([build_path, env, "lib", "hologram", "priv"])

          file_paths = [
            Path.join(build_dir, Reflection.compile_inputs_dump_file_name()),
            Path.join(build_dir, "dummy.txt"),
            Path.join([build_dir, "static", "dummy.js"])
          ]

          Enum.each(file_paths, &FileUtils.write_p!(&1, "dummy"))

          build_dir
        end

      in_app_with_build_path(build_path, &clean/0)

      for build_dir <- build_dirs do
        assert File.ls!(build_dir) == []
      end
    end

    test "keeps what is beside the build dir and the builds of other apps", %{
      build_path: build_path
    } do
      lib_dir = Path.join([build_path, "dev", "lib"])
      build_file_path = Path.join([lib_dir, "hologram", "priv", "dummy.txt"])
      FileUtils.write_p!(build_file_path, "dummy")

      kept_paths = [
        Path.join([lib_dir, "hologram", "ebin", "dummy.beam"]),
        Path.join([lib_dir, "hologram", "esbuild", "dummy"]),
        Path.join([lib_dir, "my_app", "priv", "dummy.txt"])
      ]

      Enum.each(kept_paths, &FileUtils.write_p!(&1, "dummy"))

      in_app_with_build_path(build_path, &clean/0)

      refute File.exists?(build_file_path)
      assert Enum.filter(kept_paths, &File.exists?/1) == kept_paths
    end

    test "keeps the builds beside the path MIX_BUILD_PATH names", %{build_path: build_path} do
      [build_file_path, other_build_file_path] = write_build_files(build_path, ["app_a", "app_b"])
      System.put_env("MIX_BUILD_PATH", Path.join(build_path, "app_a"))

      in_app_with_build_path(build_path, &clean/0)

      refute File.exists?(build_file_path)
      assert File.exists?(other_build_file_path)
    end

    # As a wildcard, app[1] matches app1.
    test "takes the path MIX_BUILD_PATH names literally", %{build_path: build_path} do
      [build_file_path, other_build_file_path] = write_build_files(build_path, ["app[1]", "app1"])
      System.put_env("MIX_BUILD_PATH", Path.join(build_path, "app[1]"))

      in_app_with_build_path(build_path, &clean/0)

      refute File.exists?(build_file_path)
      assert File.exists?(other_build_file_path)
    end

    test "takes the build root literally", %{build_path: build_path} do
      [build_file_path, other_build_file_path] =
        write_build_files(build_path, ["root[1]/dev", "root1/dev"])

      build_path
      |> Path.join("root[1]")
      |> in_app_with_build_path(&clean/0)

      refute File.exists?(build_file_path)
      assert File.exists?(other_build_file_path)
    end

    test "does nothing when there's no build dir", %{build_path: build_path} do
      in_app_with_build_path(build_path, &clean/0)

      assert File.ls!(build_path) == []
    end

    # A clean that stops halfway must not leave the dumps a stopped compile wrote without its markers.
    test "removes the markers of a stopped compile last", %{build_path: build_path} do
      build_dir = Path.join([build_path, "dev", "lib", "hologram", "priv"])

      marker_paths =
        for file_name <- [
              Reflection.before_picture_pending_file_name(),
              Reflection.data_layer_pending_file_name()
            ] do
          Path.join(build_dir, file_name)
        end

      dump_paths =
        for file_name <- [
              Reflection.call_graph_dump_file_name(),
              Reflection.index_needs_plt_dump_file_name(),
              Reflection.module_info_plt_dump_file_name(),
              Reflection.page_types_plt_dump_file_name(),
              Reflection.queries_plt_dump_file_name()
            ] do
          Path.join(build_dir, file_name)
        end

      Enum.each(marker_paths ++ dump_paths, &FileUtils.write_p!(&1, "dummy"))

      removed_paths =
        in_app_with_build_path(build_path, fn ->
          list_removed_paths(&clean/0)
        end)

      assert Enum.take(removed_paths, -2) == marker_paths
      assert dump_paths -- removed_paths == []
      assert File.ls!(build_dir) == []
    end

    test "waits for a compile that holds the lock, then leaves no lock file", %{
      build_path: build_path
    } do
      build_dir = Path.join([build_path, "dev", "lib", "hologram", "priv"])
      lock_path = Path.join(build_dir, @compiler_lock_file_name)

      build_dir
      |> Path.join("dummy.txt")
      |> FileUtils.write_p!("dummy")

      FileUtils.write_p!(lock_path, "#{start_os_process()}")

      in_app_with_build_path(build_path, fn ->
        task = Task.async(&clean/0)

        wait_for_lock_wait(task.pid, 30_000)

        assert build_dir
               |> Path.join("dummy.txt")
               |> File.exists?()

        File.rm!(lock_path)
        Task.await(task, :infinity)
      end)

      assert File.ls!(build_dir) == []
    end

    # With no build dir to clean, only the reset can wait for the lock.
    test "waits for a compile in the same VM before it forgets what the last one kept", %{
      build_path: build_path,
      opts: opts
    } do
      run(opts)

      vm_lock_id = {{Mix.Tasks.Compile.Hologram, :compiler}, self()}
      assert :global.set_lock(vm_lock_id, [node()], 0)
      on_exit(fn -> :global.del_lock(vm_lock_id, [node()]) end)

      in_app_with_build_path(build_path, fn ->
        task = Task.async(&clean/0)

        wait_for_lock_wait(task.pid, 30_000)

        assert %{module_infos: %{}} = cache_state()

        :global.del_lock(vm_lock_id, [node()])
        Task.await(task, :infinity)
      end)

      assert %{module_infos: nil} = cache_state()
    end

    test "forgets what the last compile kept, but not that this VM compiled", %{
      build_path: build_path,
      opts: opts
    } do
      run(opts)
      assert %{compile_started?: true, module_infos: %{}} = cache_state()

      in_app_with_build_path(build_path, &clean/0)

      assert %{compile_started?: true, module_infos: nil} = cache_state()
    end
  end

  describe "compilers order" do
    test "refuses a build whose compilers run Hologram before Mix's own" do
      compilers = [:hologram] ++ Mix.compilers()

      in_app_with_compilers(compilers, fn ->
        assert_raise Hologram.CompileError, compilers_order_msg(Mix.compilers()), fn ->
          run([])
        end
      end)
    end

    test "refuses it when Mix runs the task with command line args" do
      compilers = [:hologram] ++ Mix.compilers()

      in_app_with_compilers(compilers, fn ->
        assert_raise Hologram.CompileError, compilers_order_msg(Mix.compilers()), fn ->
          run(["--force"])
        end
      end)
    end

    test "refuses to run outside mix compile, with the app not on the code path" do
      compilers = [:erlang, :elixir, :app, :hologram]

      expected_msg =
        "the :app_with_hologram_dep_fixture app isn't on the code path - run mix compile instead, which runs the Hologram compiler too"

      in_app_with_compilers(compilers, fn ->
        assert_raise Hologram.CompileError, expected_msg, fn -> run([]) end
      end)
    end
  end

  describe "validate_compilers_order!/1" do
    test "raises when Hologram is first" do
      assert_raise Hologram.CompileError, compilers_order_msg([:erlang, :elixir, :app]), fn ->
        validate_compilers_order!([:hologram, :erlang, :elixir, :app])
      end
    end

    test "raises when Hologram is between :erlang and :elixir" do
      assert_raise Hologram.CompileError, compilers_order_msg([:elixir, :app]), fn ->
        validate_compilers_order!([:erlang, :hologram, :elixir, :app])
      end
    end

    test "raises when Hologram is between :elixir and :app" do
      assert_raise Hologram.CompileError, compilers_order_msg([:app]), fn ->
        validate_compilers_order!([:erlang, :elixir, :hologram, :app])
      end
    end

    test "names only Mix's own compilers" do
      compilers = [:phoenix_live_view, :hologram, :my_compiler, :erlang, :elixir, :app]

      assert_raise Hologram.CompileError, compilers_order_msg([:erlang, :elixir, :app]), fn ->
        validate_compilers_order!(compilers)
      end
    end

    test "goes by the first Hologram when it's listed twice" do
      compilers = [:hologram, :erlang, :elixir, :app, :hologram]

      assert_raise Hologram.CompileError, compilers_order_msg([:erlang, :elixir, :app]), fn ->
        validate_compilers_order!(compilers)
      end
    end

    test "passes when Hologram is after Mix's compilers" do
      assert validate_compilers_order!([:erlang, :elixir, :app, :hologram]) == :ok
    end

    test "passes with other compilers before and after Hologram" do
      compilers = [:phoenix_live_view, :erlang, :elixir, :app, :hologram, :my_compiler]

      assert validate_compilers_order!(compilers) == :ok
    end

    test "goes by the first of Mix's own compilers when it's listed twice" do
      compilers = [:erlang, :elixir, :app, :hologram, :elixir]

      assert validate_compilers_order!(compilers) == :ok
    end

    test "passes without Hologram" do
      assert validate_compilers_order!([:erlang, :elixir, :app]) == :ok
    end

    test "passes without a compilers list" do
      assert validate_compilers_order!(nil) == :ok
    end
  end

  describe "migrations directory check" do
    setup %{opts: opts} do
      app_dir = Path.join(@tmp_dir, "migrations_check_app")
      migrations_dir = Path.join([app_dir, "app", "migrations"])

      File.mkdir_p!(migrations_dir)

      migrations_dir
      |> Path.join("20260813091522000.ex")
      |> File.write!("")

      [opts: Keyword.put(opts, :app_dir, app_dir)]
    end

    # The project's elixirc_paths compile no app/ directory, so the file is left out.
    test "refuses a build that leaves out the migration files app/migrations/ holds", %{
      opts: opts
    } do
      assert_raise Hologram.CompileError, ~r/app\/migrations\/ holds migration files/, fn ->
        run(opts)
      end
    end

    test "checks nothing for language server builds", %{opts: opts} do
      ls_opts = Keyword.put(opts, :build_dir, Path.join(opts[:build_dir], ".expert"))

      assert run(ls_opts) == :noop
    end
  end

  describe "build env file" do
    setup do
      on_exit(fn -> System.put_env("HOLOGRAM_START", "1") end)
    end

    test "records the build env, even when compilation is skipped", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      path = Path.join(opts[:build_dir], Reflection.build_env_file_name())
      File.rm!(path)

      assert run(opts) == :noop

      assert File.read!(path) == Atom.to_string(Mix.env())
    end

    test "replaces a build env another build recorded", %{opts: opts} do
      path = Path.join(opts[:build_dir], Reflection.build_env_file_name())
      File.write!(path, "prod")

      assert run(opts) == :ok

      assert File.read!(path) == Atom.to_string(Mix.env())
    end

    test "records nothing for language server builds", %{opts: opts} do
      ls_opts = Keyword.put(opts, :build_dir, Path.join(opts[:build_dir], ".expert"))

      assert run(ls_opts) == :noop

      refute ls_opts[:build_dir]
             |> Path.join(Reflection.build_env_file_name())
             |> File.exists?()
    end
  end

  describe "write batch limit file" do
    test "records the write batch limit the runtime bundle was built with", %{opts: opts} do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      path = Path.join(opts[:build_dir], Reflection.max_write_batch_size_file_name())
      File.rm(path)

      assert run(opts) == :ok

      assert File.read!(path) == "1000000"
    end

    test "records the limit when the runtime bundle is kept", %{opts: opts} do
      run(opts)

      path = Path.join(opts[:build_dir], Reflection.max_write_batch_size_file_name())
      File.write!(path, "1")

      # A data model change compiles again and keeps the runtime bundle.
      Cache.put_data_layer(%{
        cache_state().data_layer
        | sync_constants_js: "globalThis.Hologram.sync = {model: {}};"
      })

      {record_built, recorded_built} = record_calls()

      assert count_built_bundles(fn -> run(Keyword.put(opts, :bundles_built, record_built)) end) ==
               0

      assert recorded_built.() == [[:data_model]]
      assert File.read!(path) == "8000000"
    end

    test "records no compile inputs when it can't write the limit", %{opts: opts} do
      path = Path.join(opts[:build_dir], Reflection.max_write_batch_size_file_name())
      File.rm(path)
      # A folder in its place makes the write fail.
      File.mkdir_p!(path)
      on_exit(fn -> File.rm_rf(path) end)

      assert_raise File.RenameError, fn -> run(opts) end

      refute opts[:build_dir]
             |> Path.join(Reflection.compile_inputs_dump_file_name())
             |> File.exists?()
    end

    test "replaces a limit another build recorded", %{opts: opts} do
      path = Path.join(opts[:build_dir], Reflection.max_write_batch_size_file_name())
      File.write!(path, "1")

      assert run(opts) == :ok

      assert File.read!(path) == "8000000"
    end
  end

  describe "compiler skipping" do
    setup do
      # A validation with Hologram off fills the model caches from the beams.
      on_exit(fn ->
        System.put_env("HOLOGRAM_START", "1")
        RoleGrant.reset_resolution_cache()
        Model.reset_caches()
        Policy.reset_model_facts_cache()
        Edges.reset_index_cache()
      end)
    end

    test "a validation with compilation skipped drops the cached policy dependency index", %{
      opts: opts
    } do
      System.delete_env("HOLOGRAM_START")

      :persistent_term.put({Edges, :index}, :cached)

      assert run(opts) == :noop

      assert :persistent_term.get({Edges, :index}, nil) == nil
    end

    test "skips compilation when HOLOGRAM_START env var is not set", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      assert run(opts) == :noop
    end

    test "skips compilation for language server builds", %{opts: opts} do
      ls_opts = Keyword.put(opts, :build_dir, Path.join(opts[:build_dir], ".expert"))

      assert run(ls_opts) == :noop
    end

    test "runs compilation when HOLOGRAM_START env var is set to 1", %{opts: opts} do
      System.put_env("HOLOGRAM_START", "1")

      assert run(opts) == :ok
    end

    test "records the manifests a passing validation was made against when compilation is skipped",
         %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      assert run(opts) == :noop

      assert DataModelInputs.load(@data_model_inputs_path) == DataModelInputs.build(opts)
    end

    test "validates nothing for language server builds", %{opts: opts} do
      ls_opts = Keyword.put(opts, :build_dir, Path.join(opts[:build_dir], ".expert"))

      defmodule LanguageServerInvalidEntityFixture do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      load_entity_fixture_app(:hologram_language_server_invalid_entity_fixture_app, [
        LanguageServerInvalidEntityFixture
      ])

      assert count_calls({Reflection, :list_entities, 0}, fn ->
               assert run(ls_opts) == :noop
             end) == 0
    end

    test "validates nothing when no manifest moved since the last validation and compilation is skipped",
         %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      # The record of a validation against the manifests as they are now.
      assert run(opts) == :noop

      # An invalid entity type in an application with no manifest: a listing of the beams would
      # find it, the manifests do not see it. So a run that validates refuses it, and a run that
      # skips does not look.
      defmodule UnseenInvalidEntityFixture do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      load_entity_fixture_app(:hologram_unseen_invalid_entity_fixture_app, [
        UnseenInvalidEntityFixture
      ])

      assert count_calls({Reflection, :list_entities, 0}, fn ->
               assert run(opts) == :noop
             end) == 0
    end

    test "validates the data model even when compilation is skipped", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      line = __ENV__.line + 5

      defmodule InvalidEntityFixture do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      # Register a fake loaded OTP app whose spec lists the invalid entity type module,
      # so that data model discovery picks it up.
      load_entity_fixture_app(:hologram_invalid_entity_fixture_app, [InvalidEntityFixture])

      expected_msg =
        "invalid data model:\n  * #{Path.relative_to_cwd(__ENV__.file)}:#{line}: relationship :owner in Mix.Tasks.Compile.HologramTest.InvalidEntityFixture targets NonExistent.Module, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        run(opts)
      end
    end

    test "records nothing when the data model fails validation and compilation is skipped",
         %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      line = __ENV__.line + 5

      defmodule UnrecordedInvalidEntityFixture do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      load_entity_fixture_app(:hologram_unrecorded_invalid_entity_fixture_app, [
        UnrecordedInvalidEntityFixture
      ])

      expected_msg =
        "invalid data model:\n  * #{Path.relative_to_cwd(__ENV__.file)}:#{line}: relationship :owner in Mix.Tasks.Compile.HologramTest.UnrecordedInvalidEntityFixture targets NonExistent.Module, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        run(opts)
      end

      refute File.exists?(@data_model_inputs_path)
    end

    test "validates the data model again when a manifest moved and compilation is skipped",
         %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      # The record of a validation against the manifests as they are now.
      assert run(opts) == :noop

      line = __ENV__.line + 5

      defmodule RevalidatedInvalidEntityFixture do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      load_entity_fixture_app(:hologram_revalidated_invalid_entity_fixture_app, [
        RevalidatedInvalidEntityFixture
      ])

      fake_recompile()

      expected_msg =
        "invalid data model:\n  * #{Path.relative_to_cwd(__ENV__.file)}:#{line}: relationship :owner in Mix.Tasks.Compile.HologramTest.RevalidatedInvalidEntityFixture targets NonExistent.Module, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        run(opts)
      end
    end

    test "fails the build on index plan errors even when compilation is skipped", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      load_entity_fixture_app(:hologram_plan_collision_entity_fixture_app, [
        PlanCollisionEntityFixture,
        PlanCollisionEntityFixtureB
      ])

      error = assert_raise Hologram.CompileError, fn -> run(opts) end

      assert error.message =~ "colliding derived names"

      assert error.message =~
               "an index on Mix.Tasks.Compile.HologramTest.PlanCollisionEntityFixture by b_c_id"

      assert error.message =~
               "an index on Mix.Tasks.Compile.HologramTest.PlanCollisionEntityFixtureB by c_id"
    end

    test "fails the build on mapping errors even when compilation is skipped", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")

      # Register a fake loaded OTP app whose spec lists the entity type module with the
      # colliding declarations, so that data model discovery picks it up.
      load_entity_fixture_app(:hologram_invalid_mapping_entity_fixture_app, [
        InvalidMappingEntityFixture
      ])

      expected_msg =
        normalize_newlines("""
        colliding column names in Mix.Tasks.Compile.HologramTest.InvalidMappingEntityFixture - rename the declarations so that every derived column name is unique:
          * column "owner_id" is derived from attribute :owner_id, relationship :owner\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        run(opts)
      end
    end
  end

  describe "esbuild binary" do
    setup %{opts: opts} do
      esbuild_dir = Path.join(@test_dir, "esbuild")
      File.rm_rf!(esbuild_dir)

      # Into a build dir with nothing compiled, so that the compile bundles.
      opts =
        opts
        |> Keyword.put(:build_dir, setup_empty_build_dir())
        |> Keyword.put(:esbuild_dir, esbuild_dir)

      [esbuild_dir: esbuild_dir, opts: opts]
    end

    @tag timeout: 600_000
    test "is installed when no path is given", %{esbuild_dir: esbuild_dir, opts: opts} do
      opts
      |> Keyword.delete(:esbuild_bin_path)
      |> run()

      assert esbuild_dir
             |> Esbuild.bin_path()
             |> File.regular?()

      test_build_artifacts(opts)
    end

    test "isn't installed when a path is given", %{esbuild_dir: esbuild_dir, opts: opts} do
      run_building(opts, [])

      refute File.exists?(esbuild_dir)
    end
  end

  test "compilation artifacts", %{opts: initial_opts} do
    opts = Keyword.put(initial_opts, :build_dir, setup_empty_build_dir())

    # Test case 1: when there are no previous build artifacts
    run(opts)
    test_build_artifacts(opts)

    first_run_module_info = load_module_info_items(opts)[Module1]

    # Test case 2: when there are previous build artifacts
    generate_old_bundle("old_bundle_1", opts)
    generate_old_bundle("old_bundle_2", opts)
    run(opts)
    test_build_artifacts(opts)
    test_old_build_static_artifacts_cleanup(opts)

    # Reused or re-read, an untouched module keeps its entry across runs
    assert load_module_info_items(opts)[Module1] == first_run_module_info
  end

  test "removes the dir in the app's static dir the bundles went to before", %{opts: opts} do
    legacy_bundle_path = Path.join(@legacy_bundles_dir, "runtime-AAAAAAAA.js")

    File.mkdir_p!(@legacy_bundles_dir)
    File.write!(legacy_bundle_path, "")

    run(opts)

    refute File.exists?(@legacy_bundles_dir)
  end

  describe "data layer" do
    test "an edit of a module no page reaches writes neither data layer dump", %{opts: opts} do
      run(opts)
      fake_edit(@unreached_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
    end

    # The runtime bundle carries the data layer's statement, so a statement derived again would be
    # compared with the one the bundle was built with.
    test "an edit of a module no page reaches keeps the data layer and the runtime bundle", %{
      opts: opts
    } do
      run(opts)
      data_layer = cache_state().data_layer

      fake_edit(@unreached_module)

      assert count_built_bundles(fn -> run(opts) end) == 0
      assert cache_state().data_layer == data_layer
    end

    test "an edit of a component derives the data layer again", %{opts: opts} do
      run(opts)
      fake_edit(ComponentModule40)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # Page 23 reaches Module54, whose derived field calls a function of Module55, which is no
    # component. The call is an edge of the graph, so the edit lists the page's reach again.
    test "an edit of a module a reached component's derived field calls derives the data layer again",
         %{opts: opts} do
      run(opts)
      fake_edit(ComponentModule55)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # The data layer reads a component only through the pages reaching it.
    test "an edit of a component no page reaches keeps the data layer", %{opts: opts} do
      run(opts)

      refute ComponentModule43 in CallGraph.modules(cache_state().call_graph)

      fake_edit(ComponentModule43)

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
    end

    # The data layer is derived again, for the page's reach. The definitions resolved for the
    # comparison are the kept ones, so they aren't validated again.
    test "an edit of a component reuses the derived definitions", %{opts: opts} do
      run(opts)
      derived = load_dumped_derived(opts)
      kept_derived = cache_state().data_layer.derived

      fake_edit(ComponentModule40)

      assert count_calls({DerivedValidator, :validate_model!, 2}, fn -> run(opts) end) == 0
      assert load_dumped_derived(opts) == derived
      assert cache_state().data_layer.derived == kept_derived
    end

    test "an edit of an entity type resolves the derived definitions again", %{opts: opts} do
      run(opts)
      fake_edit(Entity2)

      assert count_resolutions(fn -> run(opts) end) == 1
    end

    test "a run resolving the derived definitions validates them", %{opts: opts} do
      run(opts)
      fake_edit(Entity2)

      assert count_calls({DerivedValidator, :validate_model!, 2}, fn -> run(opts) end) == 1
    end

    # What the functions a query builder runs call in turn isn't seen, so any module can be one that
    # a definition depends on.
    test "an edit of a module no page reaches resolves the derived definitions and keeps them", %{
      opts: opts
    } do
      run(opts)
      derived = cache_state().data_layer.derived

      fake_edit(@unreached_module)

      resolutions =
        count_resolutions(fn ->
          assert count_calls({DerivedValidator, :validate_model!, 2}, fn -> run(opts) end) == 0
        end)

      assert resolutions == 1
      assert cache_state().data_layer.derived == derived
    end

    test "a run with no module change resolves no derived definition", %{opts: opts} do
      run(opts)

      assert count_resolutions(fn -> run(opts) end) == 0
    end

    test "an edit resolves no derived definition when no derived field calls a query builder", %{
      opts: opts
    } do
      run(opts)

      data_layer = cache_state().data_layer
      derived = %{data_layer.derived | read_modules: []}
      Cache.put_data_layer(%{data_layer | derived: derived})

      fake_edit(@unreached_module)

      assert count_resolutions(fn -> run(opts) end) == 0
      assert cache_state().data_layer.derived == derived
    end

    test "an edit of a module that a query builder reaches through a function it runs changes the derived field's query",
         %{opts: opts} do
      run(opts)

      assert [3, _bound] = kept_query_bounds()
      refute QueryExtractorModule157 in cache_state().data_layer.derived.read_modules

      edit_query_bound("7")

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert [7, _bound] = kept_query_bounds()

      assert {:query, %Query{take: 7}} = load_dumped_derived(opts)[{Entity69, :recent}]
    end

    test "an edit of a module that a query builder reaches through a function it captures changes the derived field's query",
         %{opts: opts} do
      run(opts)

      assert [_bound, 3] = kept_query_bounds()

      edit_query_bound("7")
      run(opts)

      assert [_bound, 7] = kept_query_bounds()

      assert {:query, %Query{take: 7}} =
               load_dumped_derived(opts)[{Entity69, :recent_through_capture}]
    end

    test "an edit of a query builder's helper that leaves the definitions the same keeps the data layer",
         %{opts: opts} do
      run(opts)
      data_layer = cache_state().data_layer

      edit_query_bound("1 + 2")

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
      assert cache_state().data_layer == data_layer
    end

    test "a compile whose query builder raises writes no dump, and the one after the next edit resolves again",
         %{opts: opts} do
      run(opts)
      data_layer = cache_state().data_layer

      edit_query_bound(~s/raise("no bound")/)

      dumps =
        count_data_layer_dumps(fn ->
          assert_raise RuntimeError, "no bound", fn -> run(opts) end
        end)

      assert dumps == [0, 0, 0]
      assert cache_state().data_layer == data_layer

      edit_query_bound("9")

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert kept_query_bounds() == [9, 9]
    end

    # The IR of a module can spell the struct of an entity type, and no page reaches these modules,
    # so the graph doesn't tell which of them do.
    test "an edit of an entity type builds the IR the derived definitions are resolved from again",
         %{opts: opts} do
      run(opts)
      fake_edit(@unreached_module)
      run(opts)

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      refute QueryExtractorModule155 in CallGraph.modules(call_graph)

      ir = PLT.get!(ir_plt, QueryExtractorModule155)
      PLT.put(ir_plt, QueryExtractorModule155, :stale)

      fake_edit(Entity2)
      run(opts)

      assert PLT.get!(ir_plt, QueryExtractorModule155) == ir
    end

    test "an edit of an entity type derives the data layer again", %{opts: opts} do
      run(opts)
      fake_edit(Entity2)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # A finalized migration moves the client digest the data model bundle carries though the data
    # model stays (see Hologram.Compiler.build_sync_constants/3).
    test "an added migration module derives the data layer again", %{opts: opts} do
      run(opts)

      module = random_migration_module()
      write_migration_beam(module, "")

      # Listed as the running build lists the release's migrations: from the applications that
      # reach Hologram.
      app = :hologram_compile_task_migration_fixture_app

      :ok =
        :application.load(
          {:application, app,
           applications: [:hologram],
           description: ~c"fixture",
           modules: [module],
           registered: [],
           vsn: ~c"0.0.0"}
        )

      on_exit(fn -> :application.unload(app) end)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]

      client_digest = History.client_digest(Model.digest(), ["20260813091522000"])

      assert cache_state().data_layer.sync_constants_js =~ ~s/dataModelDigest: "#{client_digest}"/
    end

    # The bundle's client digest has to name the point the running build places it at, which lists
    # the release's migrations from the applications that reach Hologram, not from the module info
    # PLT.
    test "leaves a migration no application reaching Hologram lists out of the client digest", %{
      opts: opts
    } do
      run(opts)

      module = random_migration_module()
      write_migration_beam(module, "")

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]

      assert cache_state().data_layer.sync_constants_js =~
               ~s/dataModelDigest: "#{Model.digest()}"/
    end

    test "an edited migration module derives the data layer again", %{opts: opts} do
      module = random_migration_module()
      write_migration_beam(module, "")
      run(opts)

      write_migration_beam(module, "def edited?, do: true")

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # The edited module is no longer a migration, so only what it was before tells the compile that
    # the bundle's migration versions moved.
    test "a migration module edited into an ordinary one derives the data layer again", %{
      opts: opts
    } do
      run(opts)

      module = random_migration_module()
      beam_path = write_migration_beam(module, "")
      run(opts)

      File.rm_rf!(beam_path)
      unload(module)

      [{^module, bytecode}] =
        Code.compile_string(
          "defmodule #{inspect(module)} do def edited?, do: true end",
          "app/migrations/20260813091522000.ex"
        )

      File.write!(beam_path, bytecode)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # Another Hologram build can derive and render differently, so the bundle inputs moving is
    # reason enough, with no module edited.
    test "a run whose bundle inputs changed derives the data layer again", %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      run(opts)

      Application.put_env(:hologram, :client_stacktraces, not Hologram.client_stacktraces?())

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert map_size(cache_state().data_layer.pages) == @num_pages
    end

    test "a kept data layer whose dump is gone is derived again", %{opts: opts} do
      run(opts)

      opts[:build_dir]
      |> Path.join(Reflection.page_types_plt_dump_file_name())
      |> File.rm!()

      fake_edit(@unreached_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "a kept data layer whose index needs dump is gone is derived again", %{opts: opts} do
      run(opts)

      opts[:build_dir]
      |> Path.join(Reflection.index_needs_plt_dump_file_name())
      |> File.rm!()

      fake_edit(@unreached_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    # The data model bundle is built after the data layer dumps are written and before the compile
    # state reaches disk, so the failed compile leaves the dumps derived for the edit. The next
    # compile loads the module info dump of the last finished one and sees no change, as after an
    # undo of the edit.
    test "a compile after one that failed past the data layer dumps derives the data layer again",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :max_bundle_size) end)
      run(opts)
      fake_edit(ComponentModule40)

      Application.put_env(:hologram, :max_bundle_size, 1)

      assert_error RuntimeError, ~r/^Generated JavaScript bundle 'data-model' is /, fn ->
        run(opts)
      end

      Application.delete_env(:hologram, :max_bundle_size)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]

      refute opts[:build_dir]
             |> Path.join(Reflection.data_layer_pending_file_name())
             |> File.exists?()
    end

    # Stands for a compile that stopped after it wrote the data layer dumps and before its compile
    # state reached disk: the kept state on disk doesn't describe the dumps, and no diff says so.
    test "a kept data layer state the marker marks is derived in full", %{opts: opts} do
      run(opts)
      data_layer = cache_state().data_layer
      types = synced_types(opts)

      {page_module, reach} =
        Enum.find(data_layer.pages, fn {_page, page_reach} -> page_reach.query_chains != [] end)

      tampered_data_layer = %{
        data_layer
        | pages: %{data_layer.pages | page_module => %{reach | query_chains: []}}
      }

      Cache.put_data_layer(tampered_data_layer)

      opts[:build_dir]
      |> Path.join(Reflection.compile_state_dump_file_name())
      |> Cache.dump_compile_state(true)

      marker_path = Path.join(opts[:build_dir], Reflection.data_layer_pending_file_name())
      File.write!(marker_path, "")

      File.rm(@compile_inputs_path)
      Cache.reset()
      fake_recompile()

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert cache_state().data_layer == data_layer
      assert synced_types(opts) == types
      refute File.exists?(marker_path)
    end

    # A compile in another VM stopped with the marker written and its compile state on disk. This
    # VM's own state did not move, but the dump is not its own, so it is written again.
    test "a compile that finds the marker writes the compile state again", %{opts: opts} do
      run(opts)
      data_layer = cache_state().data_layer

      {version, compile_state} = load_compile_state_dump(opts)

      tampered_data_layer = %{
        data_layer
        | pages: Map.delete(data_layer.pages, Enum.min(Map.keys(data_layer.pages)))
      }

      opts[:build_dir]
      |> Path.join(Reflection.compile_state_dump_file_name())
      |> File.write!(
        SerializationUtils.serialize(
          {version, %{compile_state | data_layer: tampered_data_layer}}
        )
      )

      opts[:build_dir]
      |> Path.join(Reflection.data_layer_pending_file_name())
      |> File.write!("")

      fake_edit(@unreached_module)
      run(opts)

      assert {^version, %{data_layer: ^data_layer}} = load_compile_state_dump(opts)
    end

    # A compile in another VM stopped with the marker written and its call graph dump on disk. This
    # VM's graph did not change, but the dump is not its own, so it is written again.
    test "a compile that finds the marker writes the call graph again", %{opts: opts} do
      run(opts)

      call_graph_dump_path = Path.join(opts[:build_dir], Reflection.call_graph_dump_file_name())
      CallGraph.dump(CallGraph.start(), call_graph_dump_path)

      before_picture_marker_path =
        Path.join(opts[:build_dir], Reflection.before_picture_pending_file_name())

      File.write!(before_picture_marker_path, "")

      fake_edit(@unreached_module)
      run(opts)

      test_call_graph(opts)
      refute File.exists?(before_picture_marker_path)

      refute opts[:build_dir]
             |> Path.join(Reflection.data_layer_pending_file_name())
             |> File.exists?()
    end

    # Whose data layer dumps can describe another build than the one this VM kept.
    test "a kept data layer is derived again when another VM rewrote the module info dump", %{
      opts: opts
    } do
      run(opts)
      rewrite_module_info_dump(opts, & &1)
      fake_edit(@unreached_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "an edit that changes a module's query shapes derives the data layer again", %{
      opts: opts
    } do
      run(opts)

      %{data_layer: data_layer} = cache_state()
      assert Map.has_key?(data_layer.query_shapes, @query_shape_module)

      # As if the last derivation had seen the module write no query.
      shapes_before = Map.delete(data_layer.query_shapes, @query_shape_module)
      Cache.put_data_layer(%{data_layer | query_shapes: shapes_before})

      opts
      |> load_index_needs()
      |> List.delete(@query_shape_need)
      |> put_index_needs(opts)

      fake_edit(@query_shape_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert cache_state().data_layer.query_shapes == data_layer.query_shapes
      assert @query_shape_need in load_index_needs(opts)
    end

    test "an edit that keeps a module's query shapes keeps the data layer", %{opts: opts} do
      run(opts)
      fake_edit(@query_shape_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
    end

    test "an edit that only moves a module's queries to other lines keeps the data layer", %{
      opts: opts
    } do
      run(opts)

      %{data_layer: data_layer, module_infos: module_infos} = cache_state()
      assert Map.has_key?(data_layer.query_shapes, @query_shape_module)

      move_down_a_line(@query_shape_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]

      new_module_infos = cache_state().module_infos

      assert new_module_infos[@query_shape_module].query_stages?

      assert new_module_infos[@query_shape_module].digest !=
               module_infos[@query_shape_module].digest

      assert cache_state().data_layer.query_shapes == data_layer.query_shapes
    end

    test "the IR built to read the queries of a module no page reaches isn't kept", %{opts: opts} do
      run(opts)

      %{data_layer: data_layer, ir_plt: ir_plt} = cache_state()

      assert Map.has_key?(data_layer.query_shapes, @query_shape_module)
      refute PLT.member?(ir_plt, @query_shape_module)
    end

    test "a removed module's query shapes are forgotten", %{opts: opts} do
      run(opts)

      %{
        data_layer: data_layer,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos
      } = cache_state()

      removed_shapes = [{Hologram.Test.Fixtures.Entity.Module2, [take: [1]]}]
      query_shapes = Map.put(data_layer.query_shapes, :removed_module, removed_shapes)
      Cache.put_data_layer(%{data_layer | query_shapes: query_shapes})

      module_infos
      |> Map.put(:removed_module, %{digest: "removed", query_stages?: true})
      |> put_kept_module_infos(dumped_at, MapSet.put(editable_modules, :removed_module))

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert cache_state().data_layer.query_shapes == data_layer.query_shapes
    end

    # A compile state an older Hologram dumped, whose data layer was derived without them.
    test "a kept data layer holding no query shapes reads every module's and is derived again", %{
      opts: opts
    } do
      run(opts)

      %{data_layer: data_layer} = cache_state()

      data_layer
      |> Map.delete(:query_shapes)
      |> Cache.put_data_layer()

      fake_edit(@unreached_module)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert cache_state().data_layer.query_shapes == data_layer.query_shapes
    end

    test "a run with no changes judges no operation ask", %{opts: opts} do
      run(opts)

      assert count_calls({Compiler, :validate_operations!, 4}, fn -> run(opts) end) == 0
    end

    # The data layer is kept, and the edited module may spell an operation all the same.
    test "an edit of a module no page reaches judges the operation asks", %{opts: opts} do
      run(opts)
      fake_edit(@unreached_module)

      assert count_calls({Compiler, :validate_operations!, 4}, fn -> run(opts) end) == 1
    end

    test "an edit of a module that stops being an entity type derives the data layer again", %{
      opts: opts
    } do
      run(opts)
      fake_demotion(@unreached_module, :entity?)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "an edit of a module that stops being a role derives the data layer again", %{
      opts: opts
    } do
      run(opts)
      fake_demotion(@unreached_module, :role?)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "an edit of a module that stops being a policy derives the data layer again", %{
      opts: opts
    } do
      run(opts)
      fake_demotion(@unreached_module, :policy?)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "an edit of a module that stops being an entity type resolves the derived definitions again",
         %{opts: opts} do
      run(opts)
      fake_demotion(@unreached_module, :entity?)

      assert count_resolutions(fn -> run(opts) end) == 1
    end

    # Every module's asks, not only the edited one's: the vocabulary they are judged against moved.
    test "an edit of a module that stops being an entity type judges every module's operation asks",
         %{opts: opts} do
      run(opts)
      fake_demotion(@unreached_module, :entity?)

      assert trace_calls(
               [{Compiler, :validate_operations!, [:_, :_, :_, [modules: nil]]}],
               fn -> run(opts) end
             ) == [{Compiler, :validate_operations!}]
    end

    # What the module was is read from the module info dump the cold compile diffs against.
    test "a cold compile derives the data layer again for a module the dump holds as an entity type",
         %{opts: opts} do
      run(opts)

      rewrite_module_info_dump(opts, fn module_infos ->
        Map.update!(module_infos, @unreached_module, fn info ->
          %{info | digest: "edited", entity?: true, mtime: info.mtime - 100}
        end)
      end)

      Cache.reset()
      fake_recompile()

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
    end

    test "an edit of a module no page reaches lists no page's reach", %{opts: opts} do
      run(opts)
      fake_edit(@unreached_module)

      assert count_page_walks(fn -> run(opts) end) == 0
    end

    # Once for the data layer and once for the page's bundle.
    test "an edit of a page walks it twice", %{opts: opts} do
      run(opts)

      assert count_pages_holding(Module1) == 1

      fake_edit(Module1)

      assert count_page_walks(fn -> run(opts) end) == 2
    end

    # The page holds no type through rows, so nothing walks its implementations a second time.
    test "an edit of a page lists its implementations in the walk of its code", %{opts: opts} do
      run(opts)
      fake_edit(Module1)

      assert count_calls({CallGraph, :list_page_impl_mfas, 6}, fn -> run(opts) end) == 0
    end

    test "an edit of a component lists the reach of the pages holding it", %{opts: opts} do
      run(opts)
      num_pages = count_pages_holding(LayoutFixture)

      fake_edit(LayoutFixture)

      assert num_pages > 1
      assert count_page_walks(fn -> run(opts) end) == 2 * num_pages
    end

    test "the kept page reach after an edit is the one a cold compile lists", %{opts: opts} do
      run(opts)
      fake_edit(PageModule18)
      run(opts)

      assert_data_layer_pages_match_cold(opts)
    end

    # Once per page holding the module, for the data layer. A struct's implementation is in no page's
    # bundle, so no bundle is rebuilt for it.
    test "an edit of an implementation lists the pages that can dispatch to it", %{opts: opts} do
      run(opts)
      impl = Module.safe_concat(ImplProtocol, ImplStruct1)

      assert count_pages_holding_impl_module(impl) == 1

      fake_edit(impl)

      assert count_page_walks(fn -> run(opts) end) == 1
      assert_data_layer_pages_match_cold(opts)
    end

    test "an edit of a function only an implementation calls lists the pages reaching it", %{
      opts: opts
    } do
      run(opts)

      assert count_pages_holding_impl_module(ImplHelper) == 1

      fake_edit(ImplHelper)

      assert count_page_walks(fn -> run(opts) end) == 1
      assert_data_layer_pages_match_cold(opts)
    end

    test "a removed implementation stops naming what it named", %{opts: opts} do
      run(opts)
      impl = Module.safe_concat(ImplProtocol, ImplStruct1)

      assert ImplEntity3 in cache_state().data_layer.pages[ImplPage1].modules

      remove_beam(impl)
      run(opts)

      refute ImplEntity3 in cache_state().data_layer.pages[ImplPage1].modules
      assert_data_layer_pages_match_cold(opts)
    end

    test "an added implementation brings what it names", %{opts: opts} do
      impl = Module.safe_concat(ImplProtocol, ImplStruct1)

      assert_added_impl_names(impl, ImplPage1, ImplEntity3, opts)
    end

    test "an added implementation of a protocol only the runtime dispatches brings what it names",
         %{opts: opts} do
      impl = Module.safe_concat(String.Chars, ImplStruct4)

      assert_added_impl_names(impl, ImplPage6, ImplEntity4, opts)
    end

    test "syncs what the implementation of a type a page holds through rows names", %{opts: opts} do
      run(opts)

      assert ImplEntity8 in held_impl_names(ImplPage7)
      assert ImplEntity8 in synced_types(opts)
    end

    test "keeps the page reach from before the held types' implementations were folded in", %{
      opts: opts
    } do
      run(opts)

      refute ImplEntity8 in cache_state().data_layer.pages[ImplPage7].modules
    end

    test "walks no page again when nothing changed", %{opts: opts} do
      run(opts)

      assert count_calls({CallGraph, :list_page_impl_mfas, 6}, fn -> run(opts) end) == 0
    end

    test "every page preloads the one chunk of the held types", %{opts: opts} do
      run(opts)

      %{chunks: chunks} = cache_state()
      items = load_chunk_registry_items(opts)

      assert ImplEntity7 in chunks.held_types

      assert [signature] =
               chunks.mfas_by_signature
               |> Map.keys()
               |> Enum.reject(&MapSet.disjoint?(&1, chunks.held_types))

      digest = chunks.bundle_infos[signature].digest

      for {{:page, _page_module}, digests} <- items do
        assert digest in digests
      end

      for type <- signature do
        assert digest in items[{:type, type}]
      end
    end

    test "holds the structs of a synced row's fields", %{opts: opts} do
      run(opts)

      assert DateTime in cache_state().chunks.held_types
    end

    test "puts each function in one chunk of its kind when the held types' chunks merge", %{
      opts: opts
    } do
      run(opts)

      # The chunks of the exception callbacks can hold a function a type's chunk holds.
      {callback_chunks, type_chunks} =
        Map.split_with(cache_state().chunks.mfas_by_signature, fn {signature, _mfas} ->
          callback_signature?(signature)
        end)

      for chunks <- [callback_chunks, type_chunks] do
        mfas = Enum.flat_map(chunks, fn {_signature, chunk_mfas} -> chunk_mfas end)

        assert mfas != []
        assert mfas == Enum.uniq(mfas)
      end
    end

    test "a synced type with no implementation of a client protocol isn't held", %{opts: opts} do
      run(opts)

      assert ImplEntity6 in synced_types(opts)
      refute ImplEntity6 in cache_state().chunks.held_types
    end

    test "a type with an implementation that doesn't sync isn't held", %{opts: opts} do
      run(opts)

      refute ImplEntity12 in synced_types(opts)
      refute ImplEntity12 in cache_state().chunks.held_types
    end

    test "keeps the merged chunk when the data layer is kept", %{opts: opts} do
      run(opts)

      %{chunks: chunks} = cache_state()

      assert count_calls({Compiler, :merge_held_chunks, 2}, fn -> run(opts) end) == 0
      assert cache_state().chunks == chunks
    end

    test "groups the chunks again when the held types moved on an unchanged graph", %{opts: opts} do
      run(opts)

      %{chunks: chunks} = cache_state()
      Cache.put_chunks(%{chunks | held_types: MapSet.new(), ported_mfas: []})

      assert count_calls({Compiler, :merge_held_chunks, 2}, fn -> run(opts) end) == 1

      new_chunks = cache_state().chunks

      assert new_chunks.held_types == chunks.held_types
      assert new_chunks.mfas_by_signature == chunks.mfas_by_signature

      # The regroup's walk lists the reached ported functions again too.
      assert new_chunks.ported_mfas == chunks.ported_mfas
    end

    test "groups the chunks again when the types any page can hold moved on an unchanged graph",
         %{opts: opts} do
      run(opts)

      %{chunks: chunks} = cache_state()

      # An entity type whose only implementation is of a protocol no page calls can be among them and
      # not among the held types.
      Cache.put_chunks(%{chunks | gate_held_types: chunks.held_types})

      assert count_calls({CallGraph, :add_chunk_reflection_mfas, 6}, fn -> run(opts) end) == 1

      new_chunks = cache_state().chunks

      assert new_chunks.gate_held_types == chunks.gate_held_types
      assert new_chunks.mfas_by_signature == chunks.mfas_by_signature
    end

    test "a regroup lists the chunks on a graph holding what its walk built", %{opts: opts} do
      run(opts)

      %{call_graph: call_graph, chunks: chunks, data_layer: data_layer} =
        cache_state()

      # An implementation calling a helper, so that a copy of the graph without it loses the helper.
      impl = Module.safe_concat(ImplProtocol, ImplStruct3)

      CallGraph.patch(call_graph, %{
        added_modules: [],
        edited_modules: [],
        removed_modules: [impl]
      })

      # The walk takes a module with an info for a module already built.
      PLT.delete(call_graph.erlang_info_plt, impl)

      # A data layer to derive makes the runtime graph's copy before the regroup's walk.
      data_layer
      |> Map.delete(:held_impl_walks)
      |> Cache.put_data_layer()

      Cache.put_chunks(%{chunks | held_types: MapSet.new()})

      # The app versions are listed again too, since what that walk built can name an application.
      assert count_calls({Compiler, :build_app_versions, 1}, fn -> run(opts) end) == 1

      assert cache_state().chunks.mfas_by_signature == chunks.mfas_by_signature
    end

    test "reuses a kept page's walks when an edit doesn't touch them", %{opts: opts} do
      run(opts)

      # A walk made again wouldn't have this atom, so the walk seen below is the kept one.
      kept_walks =
        Map.new(cache_state().data_layer.held_impl_walks[ImplPage7], fn {types, walk} ->
          {types, update_in(walk.read.atoms, &MapSet.put(&1, :kept_walk_marker))}
        end)

      cache_state().data_layer
      |> put_in([:held_impl_walks, ImplPage7], kept_walks)
      |> Cache.put_data_layer()

      fake_edit(PageModule18)
      run(opts)

      assert cache_state().data_layer.held_impl_walks[ImplPage7] == kept_walks
    end

    test "a module edited into an implementation of a held type syncs what it names", %{
      opts: opts
    } do
      assert_edited_impl_syncs(
        %{implemented_protocol: nil, protocol_implementation?: false},
        opts
      )
    end

    test "an implementation edited to implement another protocol syncs what it names", %{
      opts: opts
    } do
      assert_edited_impl_syncs(%{implemented_protocol: ImplProtocol4}, opts)
    end

    test "a module edited into an implementation between two VMs syncs what it names", %{
      opts: opts
    } do
      impl = Module.safe_concat(ImplProtocol3, ImplEntity7)
      {impl_info, put_beam_back} = compile_without_beam(impl, opts)

      refute ImplEntity8 in synced_types(opts)

      plain_info = %{
        impl_info
        | digest: "plain",
          implemented_protocol: nil,
          mtime: impl_info.mtime - 100,
          protocol_implementation?: false
      }

      rewrite_module_info_dump(opts, &Map.put(&1, impl, plain_info))
      put_beam_back.()
      Cache.reset()
      fake_recompile()
      run(opts)

      assert ImplEntity8 in synced_types(opts)
    end

    test "an implementation no walk entered, edited between two VMs, walks no page again", %{
      opts: opts
    } do
      run(opts)

      fake_edit_in_dump(Module.safe_concat(ImplProtocol, ImplEntity12), opts)
      Cache.reset()
      fake_recompile()

      assert count_calls({CallGraph, :list_page_impl_mfas, 6}, fn -> run(opts) end) == 0
    end

    test "an edit of a held type's implementation no page's own reach names derives again", %{
      opts: opts
    } do
      run(opts)
      impl = Module.safe_concat(ImplProtocol3, ImplEntity7)

      refute Enum.any?(cache_state().data_layer.pages, fn {_page, reach} ->
               MapSet.member?(reach.impl_modules, impl)
             end)

      fake_edit(impl)

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      assert ImplEntity8 in held_impl_names(ImplPage7)
    end

    test "a removed implementation of a held type stops syncing what it named", %{opts: opts} do
      run(opts)
      impl = Module.safe_concat(ImplProtocol3, ImplEntity7)

      remove_beam(impl)
      run(opts)

      refute ImplEntity8 in held_impl_names(ImplPage7)
      refute ImplEntity8 in synced_types(opts)
    end

    test "an added implementation of a held type syncs what it names", %{opts: opts} do
      impl = Module.safe_concat(ImplProtocol3, ImplEntity7)
      beam_path = :code.which(impl)
      bytecode = File.read!(beam_path)

      remove_beam(impl)
      run(opts)

      refute ImplEntity8 in synced_types(opts)

      File.write!(beam_path, bytecode)
      report_compiled(impl)
      run(opts)

      assert ImplEntity8 in synced_types(opts)
    end

    test "refuses a query a held type's implementation writes", %{opts: opts} do
      run(opts)

      %{data_layer: data_layer} = cache_state()

      chain = %{
        bare?: false,
        final_sort?: false,
        line: 1,
        mfa: {PageModule18, :template, 0},
        root: Hologram.Test.Fixtures.Entity.Module1,
        start: Hologram.Test.Fixtures.Entity.Module1,
        steps: []
      }

      data_layer
      |> update_in([:held_impl_walks, ImplPage7], fn walks_by_types ->
        Map.new(walks_by_types, fn {types, walk} ->
          {types, update_in(walk.read.query_chains, &[chain | &1])}
        end)
      end)
      |> Cache.put_data_layer()

      fake_edit(PageModule18)

      assert_raise Hologram.CompileError, ~r/declares no allow lines/, fn -> run(opts) end
    end

    test "a kept data layer with no implementation seeds lists every page", %{opts: opts} do
      run(opts)

      %{data_layer: data_layer} = cache_state()

      data_layer
      |> Map.delete(:impl_seeds)
      |> Cache.put_data_layer()

      fake_edit(PageModule18)

      # Once per page for the data layer, and once for the bundle of the edited page.
      assert count_page_walks(fn -> run(opts) end) == @num_pages + 1
    end

    test "a change of what the implementation walks start with lists every page", %{opts: opts} do
      run(opts)

      %{data_layer: data_layer} = cache_state()
      seeds = %{data_layer.impl_seeds | runtime_protocol_vertices: []}
      Cache.put_data_layer(%{data_layer | impl_seeds: seeds})

      fake_edit(PageModule18)

      # Once per page for the data layer, and once for the bundle of the edited page.
      assert count_page_walks(fn -> run(opts) end) == @num_pages + 1
    end

    test "a removed page is forgotten from the kept page reach", %{opts: opts} do
      run(opts)

      %{
        data_layer: data_layer,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos
      } = cache_state()

      removed_reach = %{
        atoms: MapSet.new(),
        checks_permissions?: false,
        modules: MapSet.new(),
        query_chains: [],
        reads_session_user?: false
      }

      pages = Map.put(data_layer.pages, :removed_page, removed_reach)
      Cache.put_data_layer(%{data_layer | pages: pages})

      module_infos
      |> Map.put(:removed_page, %{digest: "removed", page?: true})
      |> put_kept_module_infos(dumped_at, MapSet.put(editable_modules, :removed_page))

      assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
      refute Map.has_key?(cache_state().data_layer.pages, :removed_page)
      assert map_size(cache_state().data_layer.pages) == @num_pages
    end

    test "a compile keeps what the data layer derived", %{opts: opts} do
      run(opts)

      data_layer = cache_state().data_layer

      assert map_size(data_layer.pages) == @num_pages

      assert File.read!(data_model_bundle(opts).static_bundle_path) =~
               data_layer.sync_constants_js
    end

    test "a new VM reuses the derived definitions from the compile state dump", %{opts: opts} do
      run(opts)
      derived = cache_state().data_layer.derived

      fake_edit_in_dump(ComponentModule40, opts)
      Cache.reset()
      fake_recompile()

      # The edited component derives the data layer, which reads the definitions kept with it: the
      # ones resolved for the comparison are the same, so they aren't validated again.
      validations =
        count_calls({DerivedValidator, :validate_model!, 2}, fn ->
          assert count_data_layer_dumps(fn -> run(opts) end) == [1, 1, 1]
        end)

      assert validations == 0
      assert cache_state().data_layer.derived == derived
    end

    test "a new VM reads the kept data layer from the compile state dump", %{opts: opts} do
      run(opts)
      data_layer = cache_state().data_layer

      Cache.reset()
      fake_recompile()

      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
      assert cache_state().data_layer == data_layer
    end

    # Every derivation checks the queries every page writes, the kept pages' too, since what a
    # query may ask for moves with the model - so a kept page's query is what refuses here.
    test "a compile that fails on a page's query writes no dump and keeps nothing new", %{
      opts: opts
    } do
      run(opts)
      data_layer = cache_state().data_layer

      dump_paths =
        Enum.map(
          [
            Reflection.index_needs_plt_dump_file_name(),
            Reflection.page_types_plt_dump_file_name(),
            Reflection.queries_plt_dump_file_name()
          ],
          &Path.join(opts[:build_dir], &1)
        )

      Enum.each(dump_paths, &File.write!(&1, "untouched"))

      {page_module, reach} = Enum.min(data_layer.pages)

      refused_chain = %{
        bare?: false,
        final_sort?: false,
        line: 1,
        mfa: {page_module, :template, 0},
        root: Entity1,
        start: Entity1,
        steps: []
      }

      refused_reach = %{reach | query_chains: [refused_chain | reach.query_chains]}

      # An edit that derives the data layer again without listing the page again: a query builder
      # an entity type's derived field calls, which no page reaches, after which the derived
      # definitions differ from the kept ones.
      assert QueryExtractorModule53 in data_layer.derived.read_modules

      kept_derived = %{
        data_layer.derived
        | read_modules: List.delete(data_layer.derived.read_modules, QueryExtractorModule53)
      }

      refused_data_layer = %{
        data_layer
        | derived: kept_derived,
          pages: %{data_layer.pages | page_module => refused_reach}
      }

      Cache.put_data_layer(refused_data_layer)

      refute Enum.any?(data_layer.pages, fn {_page, page_reach} ->
               MapSet.member?(page_reach.modules, QueryExtractorModule53)
             end)

      fake_edit(QueryExtractorModule53)

      expected_msg =
        "the query in #{inspect(page_module)}.template/0 reads " <>
          "Hologram.Test.Fixtures.Entity.Module1, which declares no allow lines - " <>
          "default deny returns no rows to any session. Add allow lines, or drop the query."

      assert_error Hologram.CompileError, ~r/: #{Regex.escape(expected_msg)}$/, fn ->
        run(opts)
      end

      assert Enum.map(dump_paths, &File.read!/1) == ["untouched", "untouched", "untouched"]
      assert Cache.get().data_layer == refused_data_layer
    end

    # A run that fails while bundling the runtime forgets the runtime state, which held the
    # statement the runtime bundle was built with. The data layer state holds it too.
    test "a compile after one that failed while bundling the runtime keeps the data layer", %{
      opts: opts
    } do
      run(opts)

      fake_edit(find_editable_runtime_module())

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      data_layer = cache_state().data_layer

      assert cache_state().runtime == nil
      assert count_data_layer_dumps(fn -> run(opts) end) == [0, 0, 0]
      assert cache_state().data_layer == data_layer
    end
  end

  describe "data model" do
    setup do
      on_exit(fn ->
        RoleGrant.reset_resolution_cache()
        Model.reset_caches()
        Policy.reset_model_facts_cache()
        Edges.reset_index_cache()
      end)
    end

    # The compile is what validates the code a hold is about.
    test "a compile reads the data model through a hold", %{opts: opts} do
      on_exit(&Model.release/0)

      Model.hold()

      assert run(opts) == :ok
    end

    # The hold outlasts the compile, which reads through it only while it runs.
    test "a compile failing on the data model leaves the hold in place", %{opts: opts} do
      on_exit(&Model.release/0)

      Model.hold()

      failing_opts = Keyword.put(opts, :data_model_ready, &raise_hook_failed/2)

      assert_error RuntimeError, "hook failed", fn -> run(failing_opts) end

      assert_error Hologram.StaleDataModelError, @stale_data_model_msg, fn ->
        Model.entity_types()
      end
    end

    test "a compile drops the cached policy dependency index", %{opts: opts} do
      :persistent_term.put({Edges, :index}, :cached)

      assert run(opts) == :ok

      assert :persistent_term.get({Edges, :index}, nil) == nil
    end

    # A migration file added in dev can leave the model digest the lens is kept under unchanged.
    test "a compile drops the kept lenses", %{opts: opts} do
      on_exit(&Lens.reset_cache/0)

      key = {Lens, :lens, Model.digest(), "20260813091522000"}
      :persistent_term.put(key, :cached)

      assert run(opts) == :ok

      assert :persistent_term.get(key, nil) == nil
    end

    # An inverse can reverse another relationship with the model digest unchanged.
    test "a compile drops what the inverses were kept as reversing", %{opts: opts} do
      on_exit(&Inverses.reset_cache/0)

      :persistent_term.put({Inverses, nil}, :cached)

      assert run(opts) == :ok

      assert :persistent_term.get({Inverses, nil}, nil) == nil
    end

    # Read from the store, since a read through the model would fill an empty cache itself.
    test "a compile fills the model cache from its module info PLT", %{opts: opts} do
      Model.reset_caches()

      assert run(opts) == :ok

      module_info_items =
        opts
        |> load_module_info_items()
        |> Map.to_list()

      module_info_plt = PLT.start(items: module_info_items)

      assert :persistent_term.get({Model, :facts}, nil) == %{
               entity_types: Reflection.list_entities(module_info_plt),
               roles: Reflection.list_roles(module_info_plt),
               user_entity: Reflection.user_entity(module_info_plt)
             }
    end

    test "a compile calls the data model hook before it asks for the first batch", %{opts: opts} do
      run(opts)
      put_pending_kept_pages(1)

      {record, recorded} = record_calls()

      data_model_ready = fn entity_types, role_modules ->
        record.({:data_model_ready, entity_types, role_modules})
      end

      next_batch = fn remaining_pages, _links ->
        record.(:next_batch)
        MapSet.to_list(remaining_pages)
      end

      run(Keyword.merge(opts, data_model_ready: data_model_ready, next_batch: next_batch))

      module_info_items =
        opts
        |> load_module_info_items()
        |> Map.to_list()

      module_info_plt = PLT.start(items: module_info_items)

      assert recorded.() == [
               {:data_model_ready, Reflection.list_entities(module_info_plt),
                Reflection.list_roles(module_info_plt)},
               :next_batch
             ]
    end

    test "a compile calls the index needs hook after the data model hook, before the first batch",
         %{opts: opts} do
      run(opts)
      put_pending_kept_pages(1)

      {record, recorded} = record_calls()

      hooks = [
        data_model_ready: fn _entity_types, _role_modules -> record.(:data_model_ready) end,
        index_needs_ready: fn -> record.(:index_needs_ready) end,
        next_batch: fn remaining_pages, _links ->
          record.(:next_batch)
          MapSet.to_list(remaining_pages)
        end
      ]

      run(Keyword.merge(opts, hooks))

      assert recorded.() == [:data_model_ready, :index_needs_ready, :next_batch]
    end

    test "a compile keeping the data layer calls the index needs hook", %{opts: opts} do
      run(opts)
      fake_edit(@unreached_module)

      {record, recorded} = record_calls()
      index_needs_ready = fn -> record.(:index_needs_ready) end

      assert count_data_layer_dumps(fn ->
               run(Keyword.put(opts, :index_needs_ready, index_needs_ready))
             end) == [0, 0, 0]

      assert recorded.() == [:index_needs_ready]
    end

    # The failed compile derived the data layer for the edit, so the next one keeps it only if the
    # failed one left the picture the edit is in.
    test "a compile after one the index needs hook failed keeps the data layer and calls it again",
         %{opts: opts} do
      run(opts)
      fake_edit(ComponentModule40)

      failing_opts = Keyword.put(opts, :index_needs_ready, fn -> raise "hook failed" end)
      assert_raise RuntimeError, "hook failed", fn -> run(failing_opts) end

      {record, recorded} = record_calls()
      index_needs_ready = fn -> record.(:index_needs_ready) end

      assert count_data_layer_dumps(fn ->
               opts
               |> Keyword.merge(force?: true, index_needs_ready: index_needs_ready)
               |> run()
             end) == [0, 0, 0]

      assert recorded.() == [:index_needs_ready]
    end

    test "a compile reads no beam to list the data model", %{opts: opts} do
      # Emptied, so that a read of the model before the compile fills its cache would list it from
      # the beams.
      RoleGrant.reset_resolution_cache()
      Model.reset_caches()
      Policy.reset_model_facts_cache()
      Edges.reset_index_cache()

      mfas = [{Reflection, :list_entities, 0}, {Reflection, :list_roles, 0}]
      Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

      counts =
        try do
          run(Keyword.put(opts, :force?, true))

          Enum.map(mfas, &:erlang.trace_info(&1, :call_count))
        after
          Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
        end

      assert counts == [call_count: 0, call_count: 0]
    end

    test "a compile reports a failure of the data model hook", %{opts: opts} do
      test_pid = self()

      data_model_failed = fn kind, reason ->
        send(test_pid, {:data_model_failed, kind, reason})
      end

      failing_opts =
        Keyword.merge(opts,
          data_model_failed: data_model_failed,
          data_model_ready: &raise_hook_failed/2
        )

      assert_error RuntimeError, "hook failed", fn -> run(failing_opts) end

      assert_received {:data_model_failed, :error, %RuntimeError{message: "hook failed"}}
    end

    test "a compile reports an exit in the data model step", %{opts: opts} do
      test_pid = self()

      data_model_failed = fn kind, reason ->
        send(test_pid, {:data_model_failed, kind, reason})
      end

      data_model_ready = fn _entity_types, _role_modules -> exit(:hook_failed) end

      failing_opts =
        Keyword.merge(opts,
          data_model_failed: data_model_failed,
          data_model_ready: data_model_ready
        )

      assert catch_exit(run(failing_opts)) == :hook_failed

      assert_received {:data_model_failed, :exit, :hook_failed}
    end

    test "a compile validates the data model once", %{opts: opts} do
      assert count_calls({Hologram.Entity.Validator, :validate_model!, 1}, fn ->
               assert run(opts) == :ok
             end) == 1
    end

    test "a compile whose data model is valid reports no failure", %{opts: opts} do
      test_pid = self()

      data_model_failed = fn kind, reason ->
        send(test_pid, {:data_model_failed, kind, reason})
      end

      assert run(Keyword.put(opts, :data_model_failed, data_model_failed)) == :ok

      refute_received {:data_model_failed, _kind, _reason}
    end

    test "a compile builds nothing when the data model hook raises", %{opts: opts} do
      run(opts)
      put_pending_kept_pages(1)

      data_model_ready = fn _entity_types, _role_modules -> raise "hook failed" end

      assert count_built_bundles(fn ->
               assert_error RuntimeError, "hook failed", fn ->
                 run(Keyword.put(opts, :data_model_ready, data_model_ready))
               end
             end) == 0
    end
  end

  describe "outdated Unicode warning" do
    setup %{opts: opts} do
      original_shell = Mix.shell()
      Mix.shell(Mix.Shell.Process)

      on_exit(fn -> Mix.shell(original_shell) end)

      versions = %{otp: {99, 0}, elixir: {99, 0, 0}, regex_newer?: true}

      [
        opts: Keyword.put(opts, :unicode_versions, fn -> versions end),
        warning: UnicodeDifferences.outdated_warning(versions)
      ]
    end

    test "only the first compile in a VM warns when the server's Unicode is newer than the list",
         %{opts: opts, warning: warning} do
      assert run(opts) == :ok
      assert_received {:mix_shell, :info, [^warning]}

      assert run(opts) == :ok
      refute_received {:mix_shell, :info, [^warning]}
    end

    test "a run with nothing to compile doesn't warn", %{opts: opts, warning: warning} do
      # Leaves the record of the compile inputs that the next VM's first run finds nothing changed by.
      run(opts)
      assert_received {:mix_shell, :info, [^warning]}
      Cache.reset()

      assert run(opts) == :noop
      refute_received {:mix_shell, :info, [^warning]}
    end

    test "a compile on the running server doesn't warn", %{opts: opts} do
      opts = Keyword.delete(opts, :unicode_versions)

      assert run(opts) == :ok
      refute_received {:mix_shell, :info, ["warning: this version of Hologram" <> _rest]}
    end
  end

  describe "uncovered data model warning" do
    setup do
      original_shell = Mix.shell()
      Mix.shell(Mix.Shell.Process)

      on_exit(fn ->
        Mix.shell(original_shell)
        System.put_env("HOLOGRAM_START", "1")
        RoleGrant.reset_resolution_cache()
        Model.reset_caches()
        Policy.reset_model_facts_cache()
        Edges.reset_index_cache()
      end)
    end

    # The project has no migrations, so they don't cover the fixtures' data model.
    test "a dev compile warns when the migrations don't cover the data model", %{opts: opts} do
      assert run(Keyword.put(opts, :env, :dev)) == :ok

      assert_received {:mix_shell, :info, [@uncovered_data_model_msg]}
    end

    test "a dev validation with compilation skipped warns when the migrations don't cover the data model",
         %{opts: opts} do
      System.delete_env("HOLOGRAM_START")
      File.rm(@data_model_inputs_path)

      assert run(Keyword.put(opts, :env, :dev)) == :noop

      assert_received {:mix_shell, :info, [@uncovered_data_model_msg]}
    end

    test "a compile outside dev doesn't warn", %{opts: opts} do
      assert run(opts) == :ok

      refute_received {:mix_shell, :info, [@uncovered_data_model_msg]}
    end

    test "a validation outside dev with compilation skipped doesn't warn", %{opts: opts} do
      System.delete_env("HOLOGRAM_START")
      File.rm(@data_model_inputs_path)

      assert run(opts) == :noop

      refute_received {:mix_shell, :info, [@uncovered_data_model_msg]}
    end
  end

  describe "uncovered_data_model_warning/3" do
    test "nil when the migrations and the draft produce the data model" do
      [finalized, draft] =
        Loader.from_modules!([
          compile_migration("20260813091522000", "create_entity_type MyApp.Memo"),
          compile_migration("draft", """
          update_entity_type MyApp.Memo do
            add_attribute :title, :string, optional: true
          end
          """)
        ])

      entry = %{
        attributes: [{:title, :string, [optional: true]}],
        relationships: [],
        roles: [],
        uniques: []
      }

      model = %{Model.empty() | entity_types: %{MyApp.Memo => entry}}

      assert uncovered_data_model_warning([finalized], draft, model) == nil
      assert uncovered_data_model_warning([finalized], nil, model) == @uncovered_data_model_msg
    end

    test "nil when the migrations produce the data model and there is no draft" do
      assert uncovered_data_model_warning([], nil, Model.empty()) == nil
    end

    test "the uncovered variant when the migrations and the draft don't produce the data model" do
      draft = %{ops: [], path: "app/migrations/draft.ex", version: :draft}
      model = Model.from_modules([Entity1])

      assert uncovered_data_model_warning([], draft, model) == @uncovered_data_model_msg
    end

    test "the uncovered variant when the fold raises" do
      migration = %{
        ops: [%{op: :resolve!, kind: :removed_or_renamed, line: 3}],
        path: "app/migrations/20260813091522000.ex",
        version: 20_260_813_091_522_000
      }

      assert uncovered_data_model_warning([migration], nil, Model.empty()) ==
               @uncovered_data_model_msg
    end

    test "the question variant, at the draft's first question" do
      draft = %{
        ops: [
          %{op: :resolve!, kind: :removed_or_renamed, line: 7},
          %{op: :resolve!, kind: :removed_or_renamed, line: 12}
        ],
        path: "app/migrations/draft.ex",
        version: :draft
      }

      assert uncovered_data_model_warning([], draft, Model.empty()) ==
               "warning: the migration draft has questions at app/migrations/draft.ex:7 - " <>
                 "answer them and run mix holo.db.migrate"
    end
  end

  describe "data model bundle" do
    setup do
      on_exit(&Cache.reset/0)
    end

    test "a build with entity types writes the data model bundle, and the runtime sets none of it",
         %{opts: opts} do
      run(opts)

      bundle = data_model_bundle(opts)

      assert File.read!(bundle.static_bundle_path) == bundle.js

      gzip_copy =
        bundle.static_bundle_path
        |> Compiler.gzip_path()
        |> File.read!()

      assert :zlib.gunzip(gzip_copy) == bundle.js
      assert list_data_model_files(opts) == data_model_file_names(bundle)

      # The runtime's own code reads the constants, but a build with the data layer never sets them
      # there, not even to null.
      runtime_js = File.read!(cache_state().runtime.bundle_info.static_bundle_path)
      assert runtime_js =~ "globalThis.Hologram.sync"

      # An assignment, not a comparison.
      refute runtime_js =~ ~r/Hologram\.sync=(?!=)/
    end

    # A data model edit only renders the statement anew, so a kept data layer with another statement
    # stands in for one.
    test "a data model change writes a new data model bundle and keeps the runtime bundle", %{
      opts: opts
    } do
      run(opts)

      old_build_digest = load_chunk_registry_items(opts)[:build_digest]
      old_bundle = data_model_bundle(opts)
      runtime_bundle_path = cache_state().runtime.bundle_info.static_bundle_path

      Cache.put_data_layer(%{
        cache_state().data_layer
        | sync_constants_js: "globalThis.Hologram.sync = {model: {}};"
      })

      {record_built, recorded_built} = record_calls()

      assert count_built_bundles(fn -> run(Keyword.put(opts, :bundles_built, record_built)) end) ==
               0

      new_bundle = data_model_bundle(opts)

      assert new_bundle.static_bundle_path != old_bundle.static_bundle_path
      assert File.read!(new_bundle.static_bundle_path) == new_bundle.js
      assert list_data_model_files(opts) == data_model_file_names(new_bundle)
      assert cache_state().runtime.bundle_info.static_bundle_path == runtime_bundle_path
      assert recorded_built.() == [[:data_model]]

      build_digest = load_chunk_registry_items(opts)[:build_digest]
      assert build_digest != old_build_digest
      assert build_digest == static_dir_build_digest(opts)
    end

    test "replaces a data model bundle of an older build", %{opts: opts} do
      run(opts)

      bundle = data_model_bundle(opts)
      old_bundle_path = Path.join(opts[:static_dir], "data-model-OLDMODEL.js")
      gzip_path = Compiler.gzip_path(bundle.static_bundle_path)

      File.rename!(bundle.static_bundle_path, old_bundle_path)
      File.rename!(gzip_path, Compiler.gzip_path(old_bundle_path))

      {record_built, recorded_built} = record_calls()
      run(Keyword.put(opts, :bundles_built, record_built))

      assert File.read!(bundle.static_bundle_path) == bundle.js
      assert list_data_model_files(opts) == data_model_file_names(bundle)
      assert recorded_built.() == [[:data_model]]
    end

    test "a compile with nothing changed keeps the data model bundle and reports none", %{
      opts: opts
    } do
      run(opts)

      bundle = data_model_bundle(opts)

      # The static dir outlives the test, so the bundle gets its content back.
      on_exit(fn -> File.write!(bundle.static_bundle_path, bundle.js) end)
      File.write!(bundle.static_bundle_path, "kept")

      {record_built, recorded_built} = record_calls()
      run(Keyword.put(opts, :bundles_built, record_built))

      assert File.read!(bundle.static_bundle_path) == "kept"
      assert recorded_built.() == []
    end

    # The bundling comes first, so the bundle the asset path registry names stays on disk.
    test "a compile failing while bundling leaves the data model bundle as it was", %{opts: opts} do
      run(opts)

      old_file_names = list_data_model_files(opts)

      # A page to build, so that the compile reaches esbuild.
      put_pending_kept_pages(1)

      Cache.put_data_layer(%{
        cache_state().data_layer
        | sync_constants_js: "globalThis.Hologram.sync = {model: {}};"
      })

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert list_data_model_files(opts) == old_file_names
    end

    # The asset path registry still names the old runtime when a compile fails here.
    test "a data model write that fails leaves the runtime bundle it would replace", %{opts: opts} do
      run(opts)

      old_bundle_info = put_kept_runtime_bundle_under_old_digest(opts)
      fake_edit(find_editable_runtime_module())

      bundle = data_model_bundle(opts)
      File.rm!(bundle.static_bundle_path)

      # A dir where the write puts its temporary file makes the write fail.
      blocking_dir = Compiler.gzip_path(bundle.static_bundle_path) <> ".tmp"
      File.mkdir!(blocking_dir)
      on_exit(fn -> File.rmdir(blocking_dir) end)

      assert_raise File.Error, fn -> run(opts) end

      assert File.exists?(old_bundle_info.static_bundle_path)
    end

    # The asset path registry names the old bundles until a batch is reported. The retry finds them
    # there, so it still removes them and reloads every tab.
    test "a compile failing after the bundling keeps the old bundles for the next one to replace",
         %{opts: opts} do
      run(opts)

      old_runtime_info = put_kept_runtime_bundle_under_old_digest(opts)
      fake_edit(find_editable_runtime_module())

      # A page to build, so that the compile asks for a batch.
      put_pending_kept_pages(1)

      bundle = data_model_bundle(opts)
      old_model_path = Path.join(opts[:static_dir], "data-model-OLDMODEL.js")
      gzip_path = Compiler.gzip_path(bundle.static_bundle_path)

      File.rename!(bundle.static_bundle_path, old_model_path)
      File.rename!(gzip_path, Compiler.gzip_path(old_model_path))

      # A dir where the batch's page digest dump puts its temporary file makes that dump fail. It
      # goes in once the batches start, since the compile writes the same dump before them.
      blocking_dir =
        Path.join(opts[:build_dir], Reflection.page_digest_plt_dump_file_name()) <> ".tmp"

      on_exit(fn -> File.rmdir(blocking_dir) end)

      next_batch = fn _remaining_pages, _links ->
        File.mkdir!(blocking_dir)
        :stop
      end

      assert_raise File.Error, fn -> run(Keyword.put(opts, :next_batch, next_batch)) end

      assert File.exists?(old_runtime_info.static_bundle_path)
      assert File.exists?(old_model_path)

      File.rmdir!(blocking_dir)

      {record_built, recorded_built} = record_calls()
      run(Keyword.put(opts, :bundles_built, record_built))

      assert [[:runtime, :data_model | _rest] | _batches] = recorded_built.()
      refute File.exists?(old_runtime_info.static_bundle_path)
      assert list_data_model_files(opts) == data_model_file_names(bundle)
      test_runtime_bundle(opts)
    end

    test "writes the data model bundle again when it is gone", %{opts: opts} do
      run(opts)

      bundle = data_model_bundle(opts)
      File.rm!(bundle.static_bundle_path)

      {record_built, recorded_built} = record_calls()
      run(Keyword.put(opts, :bundles_built, record_built))

      assert File.read!(bundle.static_bundle_path) == bundle.js
      assert recorded_built.() == [[:data_model]]
    end
  end

  describe "kept compile state" do
    setup do
      # Reset on the way out too: a test here can leave faked entries in the cache that nothing
      # rereads, such as a library module's, which no compile checks against its beam.
      on_exit(&Cache.reset/0)
    end

    test "the second run keeps what the first run built", %{opts: opts} do
      run(opts)
      %{call_graph: call_graph, ir_plt: ir_plt, module_infos: module_infos} = cache_state()

      assert module_infos == load_module_info_items(opts)

      run(opts)

      assert %{call_graph: ^call_graph, ir_plt: ^ir_plt, module_infos: module_infos} =
               cache_state()

      assert module_infos == load_module_info_items(opts)
    end

    test "keeps the modules whose beams a save can rewrite", %{opts: opts} do
      run(opts)

      editable_modules = cache_state().editable_modules

      assert editable_modules ==
               Reflection.list_editable_beams()
               |> MapSet.new(fn {module, _beam_path} -> module end)
               |> MapSet.difference(@ignored_modules)

      assert MapSet.member?(editable_modules, Module1)
    end

    test "holds the IR of the pages and the modules they reach, and not of the rest", %{
      opts: opts
    } do
      start_cold(opts)
      run(opts)

      ir_modules = list_ir_modules(cache_state().ir_plt)

      assert Module1 in ir_modules
      assert Module2 in ir_modules
      refute @unreached_module in ir_modules
    end

    test "an edited module gets its IR rebuilt", %{opts: opts} do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      PLT.put(ir_plt, Module1, :stale)

      # An edit is compiled, so the compiler reports the module and its beam is read.
      report_compiled(Module1)
      edited_info = %{module_infos[Module1] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | Module1 => edited_info},
        dumped_at,
        editable_modules
      )

      run(opts)

      assert {:ok, %IR.ModuleDefinition{module: %IR.AtomType{value: Module1}}} =
               PLT.get(ir_plt, Module1)
    end

    test "a run with no changes builds no IR and loads no call graph", %{opts: opts} do
      run(opts)

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)

      counted_mfas = [{IR, :for_module, 2}, {LibraryIR, :build, 3}, {CallGraph, :load, 2}]

      # Call counts are kept per function for every process, so the run's tasks are counted too.
      Enum.each(counted_mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

      try do
        run(opts)

        Enum.each(counted_mfas, fn mfa ->
          assert :erlang.trace_info(mfa, :call_count) == {:call_count, 0}
        end)
      after
        Enum.each(counted_mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
      end
    end

    test "a run with no changes reads no module against the whole code path", %{opts: opts} do
      run(opts)

      full_scan_mfa = {Compiler, :build_module_info_plt!, 3}
      warm_scan_mfa = {Compiler, :patch_module_info_plt!, 5}

      Enum.each([full_scan_mfa, warm_scan_mfa], &:erlang.trace_pattern(&1, true, [:call_count]))

      try do
        run(opts)

        assert :erlang.trace_info(full_scan_mfa, :call_count) == {:call_count, 0}
        assert :erlang.trace_info(warm_scan_mfa, :call_count) == {:call_count, 1}
      after
        Enum.each(
          [full_scan_mfa, warm_scan_mfa],
          &:erlang.trace_pattern(&1, false, [:call_count])
        )
      end
    end

    test "a removed module loses its IR entry and its call graph vertices", %{
      opts: opts
    } do
      run(opts)

      %{
        call_graph: call_graph,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      removed_vertex = {:removed_module, :fun, 0}

      PLT.put(ir_plt, :removed_module, :ir)
      CallGraph.add_vertex(call_graph, removed_vertex)
      assert CallGraph.has_vertex?(call_graph, removed_vertex)

      module_infos
      |> Map.put(:removed_module, %{digest: "removed"})
      |> put_kept_module_infos(dumped_at, MapSet.put(editable_modules, :removed_module))

      run(opts)

      assert PLT.get(ir_plt, :removed_module) == :error
      refute CallGraph.has_vertex?(call_graph, removed_vertex)
    end

    test "copies the kept entries of the modules outside the editable applications", %{
      opts: opts
    } do
      run(opts)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      # A library's beam is not rewritten while the VM runs, so its kept entry is taken as it is:
      # the mtime faked here would make a check of the beam read it, and no page is rebuilt for it.
      kept_info = %{module_infos[Enum] | digest: "kept", mtime: 0}
      put_kept_module_infos(%{module_infos | Enum => kept_info}, dumped_at, editable_modules)

      assert count_built_bundles(fn -> run(opts) end) == 0

      assert cache_state().module_infos[Enum] == kept_info
    end

    test "picks up a module added to an editable application", %{opts: opts} do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      # The state of a compile that ran before the module existed.
      PLT.delete(ir_plt, Module1)

      module_infos
      |> Map.delete(Module1)
      |> put_kept_module_infos(dumped_at, editable_modules)

      run(opts)

      assert cache_state().module_infos[Module1] == module_infos[Module1]
      assert {:ok, %IR.ModuleDefinition{}} = PLT.get(ir_plt, Module1)
    end

    test "reads an editable module another process compiled", %{opts: opts} do
      run(opts)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      pages_reaching_module_2 = count_pages_reaching(Module2)

      # Another OS process compiled it: this VM's compiler reported nothing, but the beam no longer
      # matches the kept entry's mtime.
      stale_info = %{module_infos[Module2] | digest: "stale", mtime: 0}
      put_kept_module_infos(%{module_infos | Module2 => stale_info}, dumped_at, editable_modules)

      assert count_built_bundles(fn -> run(opts) end) == pages_reaching_module_2

      assert pages_reaching_module_2 > 0
      assert cache_state().module_infos[Module2] == module_infos[Module2]
    end

    test "unloads the old code of a module another process compiled", %{opts: opts} do
      run(opts)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      load_code_other_than_beam(Module11)
      assert :code.module_status(Module11) == :modified

      stale_info = %{module_infos[Module11] | digest: "stale", mtime: 0}
      put_kept_module_infos(%{module_infos | Module11 => stale_info}, dumped_at, editable_modules)

      # Unloaded before the compile asks the pages for their routes, as the first call into the
      # changed modules.
      calls =
        trace_calls([{:code, :delete, [Module11]}, {Compiler, :validate_page_modules, :_}], fn ->
          run(opts)
        end)

      assert calls == [{:code, :delete}, {Compiler, :validate_page_modules}]
      assert Module11.value() == :beam
    end

    test "unloads the old code of a module another process compiled after a failed compile", %{
      opts: opts
    } do
      run(opts)

      # What a failed compile leaves, so the next compile is cold. Then another process's compile
      # writes its dumps, its record of the compile inputs among them, which says nothing changed.
      Cache.clear_module_infos()
      fake_edit_in_dump(Module11, opts)
      load_code_other_than_beam(Module11)

      run(opts)

      assert Module11.value() == :beam
    end

    test "unloads the old code of a module another process compiled after a run that found nothing changed",
         %{opts: opts} do
      run(opts)

      # A new VM whose first run finds nothing changed and compiles nothing. Then another process
      # compiles the module, and writes a module info dump that matches its beam. Then a live
      # reload pass compiles.
      Cache.reset()
      assert run(opts) == :noop

      load_code_other_than_beam(Module11)
      rewrite_module_info_dump(opts, & &1)

      run(Keyword.put(opts, :force?, true))

      assert Module11.value() == :beam
    end

    test "unloads the old code of a module another process compiled after a failed compile, against that process's module info dump",
         %{opts: opts} do
      run(opts)

      # What a failed compile leaves. Then another process compiles the module, and writes a module
      # info dump that matches its beam, so the diff against it misses the module.
      Cache.clear_module_infos()
      load_code_other_than_beam(Module11)
      rewrite_module_info_dump(opts, & &1)

      run(opts)

      assert Module11.value() == :beam
    end

    test "unloads a module whose beam another process deleted after a failed compile, against that process's module info dump",
         %{opts: opts} do
      run(opts)

      # What a failed compile leaves. Then another process deletes the module, and writes a module
      # info dump without it.
      Cache.clear_module_infos()
      remove_beam(Module11)
      rewrite_module_info_dump(opts, &Map.delete(&1, Module11))

      run(opts)

      refute :code.is_loaded(Module11)
    end

    test "checks only the diff's modules after a run that found nothing changed when the module info dump is the one it saw",
         %{opts: opts} do
      run(opts)

      Cache.reset()
      assert run(opts) == :noop

      load_code_other_than_beam(Module11)
      run(Keyword.put(opts, :force?, true))

      assert :code.module_status(Module11) == :modified
    end

    test "unloads the old code of a module another process compiled after a failed compile, against that process's module info dump written in the same second",
         %{opts: opts} do
      run(opts)

      Cache.clear_module_infos()
      load_code_other_than_beam(Module11)
      rewrite_module_info_dump(opts, & &1, 0)

      run(opts)

      assert Module11.value() == :beam
    end

    test "checks only the diff's modules after a failed compile when the module info dump is the one it saw",
         %{opts: opts} do
      run(opts)

      Cache.clear_module_infos()
      load_code_other_than_beam(Module11)

      run(opts)

      assert :code.module_status(Module11) == :modified
    end

    test "unloads a module whose beam another process deleted", %{opts: opts} do
      run(opts)

      remove_beam(Module11)
      run(opts)

      refute :code.is_loaded(Module11)
    end

    test "keeps loaded the old code of Hologram's own module another process compiled", %{
      opts: opts
    } do
      run(opts)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      # A Hologram module the compile doesn't call.
      module = Hologram.Benchmarks
      load_code_other_than_beam(module)

      stale_info = %{module_infos[module] | digest: "stale", mtime: 0}
      put_kept_module_infos(%{module_infos | module => stale_info}, dumped_at, editable_modules)

      run(opts)

      assert :code.module_status(module) == :modified
    end

    test "keeps loaded a module another process compiled when its code is the beam's", %{
      opts: opts
    } do
      run(opts)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      Code.ensure_loaded!(Module11)

      stale_info = %{module_infos[Module11] | digest: "stale", mtime: 0}
      put_kept_module_infos(%{module_infos | Module11 => stale_info}, dumped_at, editable_modules)

      run(opts)

      assert :code.is_loaded(Module11)
    end

    test "a run with no changes checks every editable beam and builds no bundle", %{opts: opts} do
      run(opts)

      %{editable_modules: editable_modules} = cache_state()

      # The function a beam is checked against its entry through, which is private, so its local
      # calls are counted.
      mfa = {Compiler, :reusable_module_info, 4}
      :erlang.trace_pattern(mfa, true, [:local, :call_count])

      try do
        assert count_built_bundles(fn -> run(opts) end) == 0

        assert :erlang.trace_info(mfa, :call_count) ==
                 {:call_count, MapSet.size(editable_modules)}
      after
        :erlang.trace_pattern(mfa, false, [:local, :call_count])
      end
    end

    test "a run into a fresh build dir dumps the call graph of what the pages reach", %{
      opts: opts
    } do
      run(opts)

      fresh_build_dir_opts = Keyword.put(opts, :build_dir, setup_empty_build_dir())
      run(fresh_build_dir_opts)

      test_call_graph(fresh_build_dir_opts)
    end

    test "the first run in a new VM reads no Erlang module the call graph dump has an entry for",
         %{opts: opts} do
      run(opts)

      # An edited page makes the run walk the graph.
      Cache.reset()
      fake_edit_in_dump(Module1, opts)
      fake_recompile()

      Code.ensure_loaded!(CompiledErlang)

      # The edited page's own info is the one built.
      assert count_calls({CompiledErlang, :info, 3}, fn -> run(opts) end) == 1
      assert PLT.member?(cache_state().call_graph.erlang_info_plt, :lists)
    end

    test "a run with nothing changed reads only the BEAM files whose stamp isn't kept", %{
      opts: opts
    } do
      run(opts)

      infos = PLT.get_all(cache_state().call_graph.erlang_info_plt)

      # A file another test has just written has no stamp yet, or an old one.
      num_not_kept =
        Enum.count(infos, fn {_module, info} ->
          not match?({:missing, _hand_ported}, info.digest) and
            info.beam_stamp != file_stamp(info.beam_path)
        end)

      Code.ensure_loaded!(CompiledErlang)

      assert count_calls({CompiledErlang, :read_beam, 2}, fn -> run(opts) end) ==
               num_not_kept

      # Windows keeps no stamps.
      if not match?({:win32, _name}, :os.type()) do
        assert num_not_kept < map_size(infos)
      end
    end

    test "a run into an empty build dir holds only the reached modules in the graph", %{
      opts: opts
    } do
      Cache.reset()
      run(Keyword.put(opts, :build_dir, setup_empty_build_dir()))

      %{call_graph: call_graph, module_infos: module_infos} = cache_state()
      graph_modules = CallGraph.modules(call_graph)

      assert Module1 in graph_modules
      assert Module2 in graph_modules
      refute @unreached_module in graph_modules
      refute CallGraph.has_vertex?(call_graph, {@unreached_module, :my_fun_1, 0})
      assert MapSet.size(graph_modules) < map_size(module_infos)
    end

    test "a run into an empty build dir holds the chunks' code in the graph and its IR", %{
      opts: opts
    } do
      Cache.reset()
      run(Keyword.put(opts, :build_dir, setup_empty_build_dir()))

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      assert @chunk_only_impl in CallGraph.modules(call_graph)
      assert CallGraph.has_vertex?(call_graph, {@chunk_only_impl, :to_string, 1})
      assert PLT.member?(ir_plt, @chunk_only_impl)
    end

    test "a run with no changes does not walk the graph", %{opts: opts} do
      run(opts)

      Code.ensure_loaded!(CallGraph)

      assert count_calls({CallGraph, :build_reach, 2}, fn -> run(opts) end) == 0
    end

    test "a run with no changes does not walk the graph for the chunks", %{opts: opts} do
      run(opts)

      Code.ensure_loaded!(CallGraph)

      assert count_calls({CallGraph, :build_chunk_reach, 4}, fn -> run(opts) end) == 0
    end

    # The first compile in the VM after an edit builds the IR the derived definitions are resolved
    # from, which the dumps don't hold, and keeps it for the next one.
    test "an edit of a module the graph does not hold builds only the IR the derived definitions are resolved from, once",
         %{opts: opts} do
      run(opts)

      assert @unreached_module in cache_state().editable_modules

      fake_edit(@unreached_module)

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)

      built_modules = list_ir_builds(fn -> run(opts) end)
      read_modules = cache_state().data_layer.derived.read_modules

      # The edit was seen: the digest read from the beam replaced the faked one.
      assert cache_state().module_infos[@unreached_module].digest != "edited"

      assert QueryExtractorModule155 in built_modules
      assert built_modules -- read_modules == []
      assert Enum.all?(built_modules, &PLT.member?(cache_state().ir_plt, &1))

      fake_edit(@unreached_module)

      assert list_ir_builds(fn -> run(opts) end) == []

      refute PLT.member?(cache_state().ir_plt, @unreached_module)
      refute @unreached_module in CallGraph.modules(cache_state().call_graph)
    end

    # Page 23 reaches Module54, so the page's rebuild reads the component's IR, and the data layer
    # reads the same IR. The first run loads the dumps, which hold no IR, so the rebuild builds
    # what the page reads too.
    test "an edit of a component builds its IR once", %{opts: opts} do
      run(opts)
      fake_edit(ComponentModule54)

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)
      built_modules = list_ir_builds(fn -> run(opts) end)

      assert ComponentModule54 in built_modules
      assert built_modules == Enum.uniq(built_modules)
    end

    # The derived definitions are resolved again, and the modules whose IR the last compile dropped
    # are built for it.
    test "an edit of an entity type builds each module's IR once", %{opts: opts} do
      run(opts)
      fake_edit(Entity2)

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)
      built_modules = list_ir_builds(fn -> run(opts) end)

      assert built_modules != []
      assert built_modules == Enum.uniq(built_modules)
    end

    # The IR with the default spelled, as it was before the edit made the attribute server-only.
    test "an edit of an entity type rebuilds a module that builds its struct", %{opts: opts} do
      run(opts)

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      ir_before = IR.for_module(Module13)

      PLT.put(ir_plt, Module13, ir_before)

      CallGraph.add_edge(call_graph, {Module13, :marker, 0}, {Module13, :marker, 1})

      fake_edit(Module12)
      run(opts)

      ir_after = PLT.get!(ir_plt, Module13)

      assert ir_after == Compiler.hide_server_only_defaults(ir_before)
      refute ir_after == ir_before

      assert CallGraph.has_edge?(call_graph, {Module13, :action, 3}, Module12)

      refute CallGraph.has_vertex?(call_graph, {Module13, :marker, 1})
    end

    test "an edit of an entity type rebuilds its derived Inspect implementation", %{opts: opts} do
      run(opts)

      %{ir_plt: ir_plt} = cache_state()

      impl = Module.safe_concat(Inspect, Module12)
      ir_before = IR.for_module(impl)

      PLT.put(ir_plt, impl, ir_before)

      fake_edit(Module12)
      run(opts)

      ir_after = PLT.get!(ir_plt, impl)

      assert ir_after == Compiler.hide_server_only_defaults(ir_before)
      refute ir_after == ir_before
    end

    test "an edit of an entity type rebuilds a page reaching its Inspect implementation", %{
      opts: opts
    } do
      run(opts)

      %{call_graph: call_graph, pages_plt: pages_plt} = cache_state()

      impl = Module.safe_concat(Inspect, Module12)
      CallGraph.add_edge(call_graph, {Module1, :action, 3}, {impl, :inspect, 2})

      # Kept with the page until the page is rebuilt.
      {:ok, page_state} = PLT.get(pages_plt, Module1)
      marked_modules = MapSet.put(page_state.modules, :marker)
      PLT.put(pages_plt, Module1, %{page_state | modules: marked_modules})

      fake_edit(Module12)
      run(opts)

      {:ok, rebuilt_page_state} = PLT.get(cache_state().pages_plt, Module1)
      refute MapSet.member?(rebuilt_page_state.modules, :marker)
    end

    # In the kept state the type does not exist yet, and a module already holds a map of its struct.
    test "an added entity type rebuilds a module that holds its struct", %{opts: opts} do
      run(opts)

      take_out_of_graph(Module12)

      %{
        call_graph: call_graph,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      ir = IR.for_module(Module13)

      map_ir = %IR.MapType{
        data: [{%IR.AtomType{value: :__struct__}, %IR.AtomType{value: Module12}}]
      }

      body_before = %{ir.body | expressions: [map_ir | ir.body.expressions]}
      PLT.put(ir_plt, Module13, %{ir | body: body_before})
      CallGraph.add_edge(call_graph, {Module13, :action, 3}, Module12)

      report_compiled(Module12)
      put_kept_module_infos(Map.delete(module_infos, Module12), dumped_at, editable_modules)
      run(opts)

      ir_after = PLT.get!(ir_plt, Module13)

      assert ir_after == Compiler.hide_server_only_defaults(ir)
      refute ir_after == ir

      assert CallGraph.has_edge?(call_graph, {Module13, :action, 3}, Module12)

      assert Module12 in CallGraph.modules(call_graph)
    end

    test "an added entity type rebuilds a page that holds its struct", %{opts: opts} do
      run(opts)

      take_out_of_graph(Module12)

      %{
        call_graph: call_graph,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos,
        pages_plt: pages_plt
      } = cache_state()

      CallGraph.add_edge(call_graph, {Module13, :action, 3}, Module12)

      # Kept with the page until the page is rebuilt.
      {:ok, page_state} = PLT.get(pages_plt, Module13)
      marked_modules = MapSet.put(page_state.modules, :marker)
      PLT.put(pages_plt, Module13, %{page_state | modules: marked_modules})

      report_compiled(Module12)
      put_kept_module_infos(Map.delete(module_infos, Module12), dumped_at, editable_modules)
      run(opts)

      {:ok, rebuilt_page_state} = PLT.get(cache_state().pages_plt, Module13)
      refute MapSet.member?(rebuilt_page_state.modules, :marker)
    end

    # In the kept state there is an entity type with no beam now.
    test "a removed entity type rebuilds a module that holds its struct", %{opts: opts} do
      run(opts)

      %{
        call_graph: call_graph,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      removed_type = __MODULE__.RemovedEntity
      ir = IR.for_module(Module13)

      map_ir = %IR.MapType{
        data: [{%IR.AtomType{value: :__struct__}, %IR.AtomType{value: removed_type}}]
      }

      body_before = %{ir.body | expressions: [map_ir | ir.body.expressions]}
      PLT.put(ir_plt, Module13, %{ir | body: body_before})
      CallGraph.add_edge(call_graph, {Module13, :action, 3}, removed_type)

      put_kept_module_infos(
        Map.put(module_infos, removed_type, module_infos[Module12]),
        dumped_at,
        MapSet.put(editable_modules, removed_type)
      )

      run(opts)

      refute map_ir in PLT.get!(ir_plt, Module13).body.expressions
    end

    # In the kept state the module is an entity type.
    test "an edit of a module that stops being an entity type rebuilds a module that builds its struct",
         %{opts: opts} do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        ir_plt: ir_plt,
        module_infos: module_infos
      } = cache_state()

      ir = IR.for_module(Module13)

      map_ir = %IR.MapType{
        data: [{%IR.AtomType{value: :__struct__}, %IR.AtomType{value: Module2}}]
      }

      body_before = %{ir.body | expressions: [map_ir | ir.body.expressions]}
      PLT.put(ir_plt, Module13, %{ir | body: body_before})

      report_compiled(Module2)
      info_before = %{module_infos[Module2] | digest: "edited", entity?: true}

      put_kept_module_infos(
        %{module_infos | Module2 => info_before},
        dumped_at,
        editable_modules
      )

      run(opts)

      refute map_ir in PLT.get!(ir_plt, Module13).body.expressions
    end

    test "an edit of an entity type no module builds keeps the other modules", %{opts: opts} do
      run(opts)

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      # With none of these, the edit is brought in line as the edit of any module.
      assert CallGraph.list_struct_dependents(call_graph, ir_plt, [Entity10], [Entity10]) == %{
               callers: [],
               inspect_impls: []
             }

      ir = IR.for_module(Module13)
      impl = Module.safe_concat(Inspect, Module12)
      impl_ir = IR.for_module(impl)

      PLT.put(ir_plt, Module13, ir)
      PLT.put(ir_plt, impl, impl_ir)

      fake_edit(Entity10)
      run(opts)

      assert PLT.get(ir_plt, Module13) == {:ok, ir}
      assert PLT.get(ir_plt, impl) == {:ok, impl_ir}
    end

    test "an edit that starts reaching a module builds it", %{opts: opts} do
      run(opts)

      take_out_of_graph(Module2)
      fake_edit(Module1)

      run(opts)

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      assert Module2 in CallGraph.modules(call_graph)
      assert CallGraph.has_vertex?(call_graph, {Module2, :template, 0})
      assert PLT.member?(ir_plt, Module2)
    end

    test "a module a page calls, removed and restored, is in the page's bundle again", %{
      opts: opts
    } do
      # Loaded, so that its beam can be found and put back.
      Code.ensure_loaded!(Module4)
      run(opts)
      first_js = page_bundle_js(Module3)

      {_module_info, put_beam_back} = compile_without_beam(Module4, opts)
      removed_js = page_bundle_js(Module3)
      put_beam_back.()

      refute removed_js == first_js
      assert count_built_bundles(fn -> run(opts) end) == 1
      assert page_bundle_js(Module3) == first_js
      assert_data_layer_pages_match_cold(opts)
    end

    test "a module a page calls, compiled for the first time, is in the page's bundle", %{
      opts: opts
    } do
      Code.ensure_loaded!(Module4)
      beam_path = :code.which(Module4)
      bytecode = File.read!(beam_path)

      # No compile kept has ever built the module.
      start_cold(opts)
      remove_beam(Module4)
      run(opts)
      refute Map.has_key?(cache_state().module_infos, Module4)

      File.write!(beam_path, bytecode)
      report_compiled(Module4)

      assert count_built_bundles(fn -> run(opts) end) == 1
      added_js = page_bundle_js(Module3)
      assert_data_layer_pages_match_cold(opts)

      run_rebuilding(opts, [Module3])
      assert page_bundle_js(Module3) == added_js
    end

    # While the module is missing, its info says so, and the page's call of its function can pause for an
    # error handler that waits for a message.
    test "a module a page calls, created and deleted again, leaves the page as cold compiles build it",
         %{opts: opts} do
      Code.ensure_loaded!(Module4)
      beam_path = :code.which(Module4)
      bytecode = File.read!(beam_path)

      # With no dumps left, since a dumped info of the module would become one of a missing module.
      opts = Keyword.put(opts, :build_dir, setup_empty_build_dir())

      build_cold = fn ->
        setup_empty_build_dir()
        start_cold(opts)
        run(opts)
        page_bundle_js(Module3)
      end

      calls_as = fn js, define ->
        defined_in_minified?(js, define, Module3, "-template/0-fun-0-", 1)
      end

      missing? = fn ->
        cache_state().call_graph.erlang_info_plt
        |> PLT.get_all()
        |> Enum.any?(fn {module, info} -> module == Module4 and CompiledErlang.missing?(info) end)
      end

      remove_beam(Module4)
      missing_js = build_cold.()
      assert missing?.()
      assert calls_as.(missing_js, "definePausableFunction")

      File.write!(beam_path, bytecode)
      report_compiled(Module4)
      run(opts)
      created_js = page_bundle_js(Module3)
      refute missing?.()
      assert calls_as.(created_js, "defineErlangFunction")

      File.rm!(beam_path)
      run(opts)
      assert page_bundle_js(Module3) == missing_js

      File.write!(beam_path, bytecode)
      assert build_cold.() == created_js
    end

    test "an implementation for a built-in type, removed and restored, is in the bundle of a page calling its protocol again",
         %{opts: opts} do
      # The test env consolidates protocols, but a compile without the beam of an implementation
      # doesn't consolidate the protocol again, so its beam stays as it was, as an unconsolidated
      # protocol's does.
      impl = Module.safe_concat(Module14, Integer)
      Code.ensure_loaded!(impl)
      run(opts)
      first_js = page_bundle_js(Module15)

      {_module_info, put_beam_back} = compile_without_beam(impl, opts)
      removed_js = page_bundle_js(Module15)
      put_beam_back.()

      refute removed_js == first_js
      assert count_built_bundles(fn -> run(opts) end) == 1
      assert page_bundle_js(Module15) == first_js
    end

    test "a new implementation for a struct type rebuilds no page", %{opts: opts} do
      impl = Module.safe_concat(Module14, Module16)
      Code.ensure_loaded!(impl)

      {_module_info, put_beam_back} = compile_without_beam(impl, opts)
      refute Map.has_key?(cache_state().module_infos, impl)
      put_beam_back.()

      {record_built, recorded_built} = record_calls()
      run(Keyword.put(opts, :bundles_built, record_built))

      assert Map.has_key?(cache_state().module_infos, impl)

      built_pages =
        recorded_built.()
        |> List.flatten()
        |> Enum.reject(&(&1 in [:runtime, :data_model, :chunks]))

      assert built_pages == []
    end

    test "a run with no changes rebuilds no page", %{opts: opts} do
      run(opts)

      assert count_built_bundles(fn -> run(opts) end) == 0

      test_page_bundles(opts)
    end

    test "a page an earlier run left pending is rebuilt with no edit", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([Module1])

      assert count_built_bundles(fn -> run(opts) end) == 1

      assert cache_state().pending_pages == MapSet.new()
      test_page_bundles(opts)
    end

    test "an edit that changes no encoding input folds with the kept chunk sizes", %{opts: opts} do
      run(opts)

      {_sizes, bumped_sizes} = bump_kept_chunk_sizes()
      fake_edit(Module1)
      run(opts)

      assert bumped_sizes != %{}
      assert cache_state().chunks.sizes == bumped_sizes
    end

    test "an edit rebuilds only the bundles it reaches", %{
      opts: opts
    } do
      run(opts)

      fake_edit(Module1)

      assert count_built_bundles(fn -> run(opts) end) == 1
    end

    test "a changed client stacktraces setting drops the kept chunk sizes", %{opts: opts} do
      run(opts)

      {sizes, bumped_sizes} = bump_kept_chunk_sizes()

      %{encoding_inputs: encoding_inputs} = cache_state()
      stacktraces? = not encoding_inputs.client_stacktraces?
      Cache.put_encoding_inputs(%{encoding_inputs | client_stacktraces?: stacktraces?})

      # The chunks are folded again only when the graph changes, so a page is edited.
      fake_edit(Module1)
      run(opts)

      assert sizes != bumped_sizes
      assert cache_state().chunks.sizes == sizes
    end

    test "keeps what the JavaScript of the bundles was made with", %{opts: opts} do
      run(opts)

      assert cache_state().encoding_inputs == %{
               client_stacktraces?: Hologram.client_stacktraces?()
             }
    end

    test "drops the IR of a module no page reaches, and keeps the others", %{opts: opts} do
      run_rebuilding(opts, [Module1])

      %{ir_plt: ir_plt} = cache_state()

      # As an earlier compile would have left it, had a page reached the module then.
      PLT.put(ir_plt, @unreached_module, :ir)

      run(opts)

      assert PLT.get(ir_plt, @unreached_module) == :error
      assert PLT.member?(ir_plt, Module1)
    end

    test "drops the IR of a module a rebuilt page stopped reaching", %{opts: opts} do
      run(opts)

      put_left_module(Module1)
      Cache.put_pending_pages([Module1])

      run(opts)

      %{ir_plt: ir_plt} = cache_state()

      assert PLT.get(ir_plt, @unreached_module) == :error
      assert PLT.member?(ir_plt, Module1)
    end

    test "keeps what a rebuilt page stopped reaching and a page the batches did not get to names",
         %{opts: opts} do
      run_rebuilding(opts, [Module1, Module3])

      put_left_module(Module1)
      put_left_module(Module3)
      Cache.put_pending_pages([Module1, Module3])

      next_batch = fn remaining_pages, _links ->
        if MapSet.member?(remaining_pages, Module1), do: [Module1], else: :stop
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      %{ir_plt: ir_plt, pending_pages: pending_pages} = cache_state()

      assert pending_pages == MapSet.new([Module3])

      assert PLT.get(ir_plt, @unreached_module) == {:ok, :ir}
    end

    test "keeps the IR of a module another page still reaches", %{opts: opts} do
      run(opts)

      put_left_module(Module1)
      put_left_module(Module3)
      Cache.put_pending_pages([Module1])

      run(opts)

      %{ir_plt: ir_plt} = cache_state()

      assert PLT.get(ir_plt, @unreached_module) == {:ok, :ir}
    end

    test "a pending page that no longer exists is forgotten", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([@unreached_module])

      assert count_built_bundles(fn -> run(opts) end) == 0

      assert cache_state().pending_pages == MapSet.new()
    end

    test "asks for the pages to build in batches", %{opts: opts} do
      run(opts)

      affected_pages = put_pending_kept_pages(3)
      num_affected_pages = MapSet.size(affected_pages)

      {record_remaining, recorded_remaining} = record_calls()
      {record_built, recorded_built} = record_calls()

      next_batch = fn remaining_pages, _links ->
        record_remaining.(remaining_pages)
        [Enum.min(remaining_pages)]
      end

      # The page digest dump is read as each batch is reported, to see that it names every page.
      bundles_built = fn built ->
        record_built.({built, map_size(load_page_digest_items(opts))})
      end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      remaining = recorded_remaining.()

      assert hd(remaining) == affected_pages
      assert Enum.map(remaining, &MapSet.size/1) == Enum.to_list(num_affected_pages..1//-1)

      built = recorded_built.()

      assert MapSet.new(built, fn {[page_module], _num_digests} -> page_module end) ==
               affected_pages

      assert Enum.all?(built, fn {_built, num_digests} -> num_digests == @num_pages end)

      assert cache_state().pending_pages == MapSet.new()
      test_page_bundles(opts)
    end

    test "stopping leaves the pages not built pending, with the bundles they had", %{opts: opts} do
      run(opts)

      old_digests = load_page_digest_items(opts)

      %{pages_plt: pages_plt} = cache_state()
      old_pages = PLT.get_all(pages_plt)

      affected_pages = put_pending_kept_pages(3)

      built_page = Enum.min(affected_pages)
      not_built_pages = MapSet.delete(affected_pages, built_page)

      next_batch = fn remaining_pages, _links ->
        if remaining_pages == affected_pages, do: [built_page], else: :stop
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert cache_state().pending_pages == not_built_pages

      assert Enum.all?(not_built_pages, fn page_module ->
               File.exists?(old_pages[page_module].bundle_info.static_bundle_path)
             end)

      new_digests = load_page_digest_items(opts)

      assert map_size(new_digests) == @num_pages

      assert Map.take(new_digests, Enum.to_list(not_built_pages)) ==
               Map.take(old_digests, Enum.to_list(not_built_pages))

      test_page_bundles(opts)

      assert count_built_bundles(fn -> run(opts) end) == MapSet.size(not_built_pages)

      assert cache_state().pending_pages == MapSet.new()
    end

    test "the runtime is built with the first batch", %{opts: opts} do
      run(opts)

      runtime_module = find_editable_runtime_module()
      fake_edit(runtime_module)
      Cache.put_pending_pages([Module1])

      {record_built, recorded_built} = record_calls()

      next_batch = fn remaining_pages, _links -> [Enum.min(remaining_pages)] end

      # Whether the runtime is kept and its bundle on disk when a batch is reported.
      bundles_built = fn built ->
        runtime = cache_state().runtime

        record_built.(
          {built, runtime != nil and File.exists?(runtime.bundle_info.static_bundle_path)}
        )
      end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [{[:runtime, _first_page], true} | rest] = recorded_built.()
      refute Enum.any?(rest, fn {built, _runtime_on_disk?} -> :runtime in built end)

      test_runtime_bundle(opts)
    end

    test "removes the runtime bundle a rebuild replaced as soon as its batch is built", %{
      opts: opts
    } do
      run(opts)

      old_bundle_info = put_kept_runtime_bundle_under_old_digest(opts)
      fake_edit(find_editable_runtime_module())

      {record_built, recorded_built} = record_calls()

      old_paths =
        for bundle_info <- [old_bundle_info, cache_state().runtime.error_bundle_info],
            path <- [
              bundle_info.static_bundle_path,
              Compiler.gzip_path(bundle_info.static_bundle_path),
              bundle_info.static_source_map_path
            ] do
          path
        end

      assert Enum.all?(old_paths, &File.exists?/1)

      # Which of the old runtime's files are still on disk when a batch is reported, before the
      # cleanup at the end of the compile.
      bundles_built = fn built ->
        record_built.({built, Enum.filter(old_paths, &File.exists?/1)})
      end

      run(Keyword.put(opts, :bundles_built, bundles_built))

      assert [{[:runtime | _pages], []}] = recorded_built.()
      test_runtime_bundle(opts)
    end

    test "the runtime is built alone when the first answer is to stop", %{opts: opts} do
      run(opts)

      runtime_module = find_editable_runtime_module()
      fake_edit(runtime_module)
      Cache.put_pending_pages([Module1])

      {record_built, recorded_built} = record_calls()

      run(
        Keyword.merge(opts,
          bundles_built: record_built,
          next_batch: fn _remaining_pages, _links -> :stop end
        )
      )

      assert recorded_built.() == [[:runtime]]
      assert MapSet.member?(cache_state().pending_pages, Module1)
      test_runtime_bundle(opts)
    end

    test "the page links name the pages each page links to", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([Module1])

      {record_links, recorded_links} = record_calls()

      next_batch = fn remaining_pages, links ->
        record_links.(links)
        MapSet.to_list(remaining_pages)
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert [links] = recorded_links.()
      assert map_size(links) == @num_pages
      assert MapSet.member?(links[@linking_page], @linked_page)
      refute MapSet.member?(links[@linking_page], @linking_page)
    end

    test "a page to rebuild links to the pages its kept state names", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([@linking_page])

      {record_links, recorded_links} = record_calls()

      next_batch = fn remaining_pages, links ->
        record_links.(links)
        MapSet.to_list(remaining_pages)
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert [links] = recorded_links.()
      assert MapSet.member?(links[@linking_page], @linked_page)
    end

    test "a page no compile has built links to the pages its listing names", %{opts: opts} do
      run(opts)

      start_cold(opts)

      {record_links, recorded_links} = record_calls()

      next_batch = fn _remaining_pages, links ->
        record_links.(links)
        :stop
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert [links] = recorded_links.()
      assert map_size(links) == @num_pages
      assert MapSet.member?(links[@linking_page], @linked_page)
    end

    test "a run into an empty build dir builds each module's IR once", %{opts: opts} do
      Cache.reset()
      fresh_build_dir_opts = Keyword.put(opts, :build_dir, setup_empty_build_dir())

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)
      built_modules = list_ir_builds(fn -> run(fresh_build_dir_opts) end)

      assert built_modules == Enum.uniq(built_modules)

      # Fewer than the modules it knows: the IR of the modules nothing reaches is never built.
      assert length(built_modules) < map_size(load_module_info_items(fresh_build_dir_opts))
      test_page_bundles(fresh_build_dir_opts)
    end

    test "lists what a page reaches when its batch is built", %{opts: opts} do
      run(opts)
      put_pending_kept_pages(3)

      mfa = {CallGraph, :list_page_reach, 5}
      {record_count, recorded_counts} = record_calls()

      # The pages listed so far, read as each batch is asked for.
      next_batch = fn remaining_pages, _links ->
        {:call_count, count} = :erlang.trace_info(mfa, :call_count)
        record_count.(count)
        [Enum.min(remaining_pages)]
      end

      :erlang.trace_pattern(mfa, true, [:call_count])

      try do
        run(Keyword.put(opts, :next_batch, next_batch))
      after
        :erlang.trace_pattern(mfa, false, [:call_count])
      end

      assert recorded_counts.() == [0, 1, 2]
      test_page_bundles(opts)
    end

    # The page with no state is listed before the batches, the other one with its batch.
    test "a batch of a page with no state and one with a state lists each page once", %{
      opts: opts
    } do
      run(opts)
      page_digests = load_page_digest_items(opts)

      [unrecorded_page, _recorded_page] =
        2
        |> put_pending_kept_pages()
        |> Enum.sort()

      PLT.delete(cache_state().pages_plt, unrecorded_page)

      {record_count, recorded_counts} = record_calls()

      # The pages listed before the batch, read as it is asked for.
      next_batch = fn remaining_pages, _links ->
        {:call_count, count} = :erlang.trace_info({CallGraph, :list_page_reach, 5}, :call_count)
        record_count.(count)
        MapSet.to_list(remaining_pages)
      end

      count =
        count_page_walks(fn -> run(Keyword.put(opts, :next_batch, next_batch)) end)

      assert recorded_counts.() == [1]
      assert count == 2
      assert load_page_digest_items(opts) == page_digests
      test_page_bundles(opts)
    end

    test "stopping lists no MFAs of the pages left pending", %{opts: opts} do
      run(opts)
      affected_pages = put_pending_kept_pages(3)

      next_batch = fn remaining_pages, _links ->
        if remaining_pages == affected_pages, do: [Enum.min(remaining_pages)], else: :stop
      end

      count =
        count_page_walks(fn -> run(Keyword.put(opts, :next_batch, next_batch)) end)

      assert count == 1
    end

    test "shares the graph with the batches once", %{opts: opts} do
      run(opts)
      put_pending_kept_pages(3)

      next_batch = fn remaining_pages, _links -> [Enum.min(remaining_pages)] end

      count =
        count_calls({CallGraph, :with_shared_graph, 3}, fn ->
          run(Keyword.put(opts, :next_batch, next_batch))
        end)

      assert count == 1
    end

    test "a run with nothing to rebuild shares no graph", %{opts: opts} do
      run(opts)

      assert count_calls({CallGraph, :with_shared_graph, 3}, fn -> run(opts) end) == 0
    end

    # Four steps before the batches share a graph once each: the data layer's reach of the pages, its
    # held implementations, the chunks' MFAs and the bundle reach of the pages. Sharing it with the
    # batches would make it five.
    test "a run with no page states shares no graph with the batches", %{opts: opts} do
      run(opts)
      start_cold(opts)

      assert count_calls({CallGraph, :with_shared_graph, 3}, fn -> run(opts) end) == 4
      test_page_bundles(opts)
    end

    # Beside the data layer's walk of every page, whose reach no compile has kept.
    test "a run with no page states walks each page once for its bundle", %{opts: opts} do
      run(opts)
      start_cold(opts)

      assert count_page_walks(fn -> run(opts) end) == 2 * @num_pages
      test_page_bundles(opts)
    end

    test "an empty batch is refused", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([Module1])

      assert_raise ArgumentError, ~r/non-empty list of pages or :stop/, fn ->
        run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> [] end))
      end
    end

    test "a batch holding a page not left to build is refused", %{opts: opts} do
      run(opts)

      Cache.put_pending_pages([Module1])

      assert_raise ArgumentError, ~r/not left to build/, fn ->
        run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> [@linked_page] end))
      end
    end

    test "a pending page whose kept bundle is gone is not named in the page digest dump", %{
      opts: opts
    } do
      run(opts)

      [page_module] =
        1
        |> put_pending_kept_pages()
        |> MapSet.to_list()

      %{pages_plt: pages_plt} = cache_state()
      {:ok, page_state} = PLT.get(pages_plt, page_module)
      File.rm!(page_state.bundle_info.static_bundle_path)

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      page_digests = load_page_digest_items(opts)

      refute Map.has_key?(page_digests, page_module)
    end

    test "a pending page whose kept source map is gone is not named in the page digest dump", %{
      opts: opts
    } do
      run(opts)

      [page_module] =
        1
        |> put_pending_kept_pages()
        |> MapSet.to_list()

      %{pages_plt: pages_plt} = cache_state()
      {:ok, page_state} = PLT.get(pages_plt, page_module)
      File.rm!(page_state.bundle_info.static_source_map_path)

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      page_digests = load_page_digest_items(opts)

      refute Map.has_key?(page_digests, page_module)
    end

    test "a batch callback that exits leaves no lock behind", %{opts: opts} do
      run(opts)

      put_pending_kept_pages(1)

      # What a live reload pass whose scheduler went away gets from its next_batch callback.
      next_batch = fn _remaining_pages, _links -> exit(:noproc) end

      assert catch_exit(run(Keyword.put(opts, :next_batch, next_batch))) == :noproc
      refute File.exists?(@lock_path)
    end

    test "rebuilds the pages reaching an edited module, with a full compile's result", %{
      opts: opts
    } do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos,
        pages_plt: pages_plt
      } = cache_state()

      pages_reaching_module_2 =
        pages_plt
        |> PLT.get_all()
        |> Enum.count(fn {_page_module, page_state} ->
          MapSet.member?(page_state.modules, Module2)
        end)

      # An edit is compiled, so the compiler reports the module and its beam is read.
      report_compiled(Module2)
      edited_info = %{module_infos[Module2] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | Module2 => edited_info},
        dumped_at,
        editable_modules
      )

      assert count_built_bundles(fn -> run(opts) end) == pages_reaching_module_2

      assert pages_reaching_module_2 < @num_pages
      partial_digests = load_page_digest_items(opts)

      start_cold(opts)
      run(opts)

      assert load_page_digest_items(opts) == partial_digests
      test_page_bundles(opts)
    end

    test "rebuilds only the page whose middleware calls an edited module", %{opts: opts} do
      run(opts)
      fake_edit(Module27)

      {record_built, recorded_built} = record_calls()
      edit_opts = Keyword.put(opts, :bundles_built, record_built)

      assert count_built_bundles(fn -> run(edit_opts) end) == 1
      assert recorded_built.() == [[Module25]]
      test_page_bundles(opts)
    end

    test "keeps the bundle inputs", %{opts: opts} do
      run(opts)

      %{bundle_inputs: bundle_inputs, module_info_plt: module_info_plt} = cache_state()

      assert bundle_inputs == Compiler.build_bundle_inputs(module_info_plt, opts)
    end

    test "a run with unchanged bundle inputs builds no bundle", %{opts: opts} do
      run(opts)

      assert count_built_bundles(fn -> run(opts) end) == 0
      test_page_bundles(opts)
    end

    test "rebuilds every page, the runtime and the chunks when the client stack traces setting changed",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      run(opts)

      Application.put_env(:hologram, :client_stacktraces, not Hologram.client_stacktraces?())

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      assert cache_state().bundle_inputs.client_stacktraces? == Hologram.client_stacktraces?()
      test_page_bundles(opts)
      test_runtime_bundle(opts)
    end

    test "rebuilds every page, the runtime and the chunks when the page code sharing setting changed",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :share_page_code) end)
      run(opts)

      Application.put_env(:hologram, :share_page_code, not Hologram.share_page_code?())

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      assert cache_state().bundle_inputs.share_page_code? == Hologram.share_page_code?()
    end

    test "dumps the compile state with the bundles it built", %{opts: opts} do
      run(opts)

      {21, compile_state} = load_compile_state_dump(opts)
      state = cache_state()

      assert compile_state.pages == PLT.get_all(state.pages_plt)
      assert map_size(compile_state.pages) == @num_pages
      assert compile_state.runtime == state.runtime
      assert compile_state.runtime != nil
      assert compile_state.pending_pages == MapSet.new()
      assert compile_state.apps == state.apps
      assert compile_state.bundle_inputs == state.bundle_inputs
      assert compile_state.encoding_inputs == state.encoding_inputs
      assert compile_state.module_metadata == state.module_metadata
      assert compile_state.template_modules == state.template_modules
      assert compile_state.template_refs == state.template_refs
      assert compile_state.template_refs != nil
    end

    test "dumps the pages a stopped run left pending", %{opts: opts} do
      run(opts)
      pending_pages = put_pending_kept_pages(2)

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      {21, compile_state} = load_compile_state_dump(opts)
      assert compile_state.pending_pages == pending_pages
    end

    test "a run that builds every page writes the compile inputs", %{opts: opts} do
      run(opts)

      assert %{js_inputs: js_inputs, manifests: [{:hologram, _digest}]} =
               CompileInputs.load(@compile_inputs_path)

      recorded_paths = MapSet.new(js_inputs, fn {path, _fingerprint} -> path end)

      assert recorded_paths == cache_state().js_input_paths
      assert MapSet.size(recorded_paths) > 0
    end

    test "a run that leaves pages pending writes no compile inputs", %{opts: opts} do
      run(opts)
      put_pending_kept_pages(2)

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      refute File.exists?(@compile_inputs_path)
    end

    test "a run that changes nothing writes no compile state", %{opts: opts} do
      run(opts)

      assert count_compile_state_writes(fn -> run(opts) end) == 0
    end

    test "a run that rebuilds a page writes the compile state before and after its batches", %{
      opts: opts
    } do
      run(opts)
      fake_edit(Module2)

      assert count_compile_state_writes(fn -> run(opts) end) == 2
    end

    test "a new VM after a recompile that changed no module bundles nothing", %{opts: opts} do
      run(opts)
      page_digests = load_page_digest_items(opts)
      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) == 0
      assert load_page_digest_items(opts) == page_digests
      test_page_bundles(opts)
      test_runtime_bundle(opts)
    end

    test "a new VM after a recompile that changed no module builds no IR", %{opts: opts} do
      run(opts)
      Cache.reset()
      fake_recompile()

      Code.ensure_loaded!(IR)
      Code.ensure_loaded!(LibraryIR)

      assert count_calls([{IR, :for_module, 2}, {LibraryIR, :build, 3}], fn -> run(opts) end) == 0
    end

    test "a new VM after a recompile that changed no module writes no dump", %{opts: opts} do
      run(opts)
      Cache.reset()
      fake_recompile()

      assert count_compile_state_writes(fn ->
               assert count_dumps(fn -> run(opts) end) == [0, 0]
             end) == 0
    end

    test "a new VM whose call graph dump is gone writes both dumps", %{opts: opts} do
      run(opts)

      opts[:build_dir]
      |> Path.join(Reflection.call_graph_dump_file_name())
      |> File.rm!()

      Cache.reset()
      fake_recompile()

      assert count_dumps(fn -> run(opts) end) == [1, 1]
    end

    test "a new VM whose module infos changed writes the module info dump", %{opts: opts} do
      run(opts)
      fake_edit_in_dump(Module2, opts)
      Cache.reset()
      fake_recompile()

      assert count_dumps(fn -> run(opts) end) == [1, 1]
      assert load_module_info_items(opts)[Module2].digest != "edited"
    end

    test "a new VM after a recompile that changed no module compiles nothing to JS", %{opts: opts} do
      run(opts)
      Cache.reset()
      fake_recompile()

      assert count_calls({Bytecode, :compile, 3}, fn -> run(opts) end) == 0
    end

    test "a new VM after a recompile that changed no module lists no page and clones no graph", %{
      opts: opts
    } do
      run(opts)
      Cache.reset()
      fake_recompile()

      mfas = [
        {CallGraph, :clone, 2},
        {CallGraph, :list_page_mfas, 5},
        {CallGraph, :list_page_reach, 5},
        {CallGraph, :runtime_analysis, 1}
      ]

      Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

      try do
        run(opts)

        assert Enum.map(mfas, &:erlang.trace_info(&1, :call_count)) == [
                 {:call_count, 0},
                 {:call_count, 0},
                 {:call_count, 0},
                 {:call_count, 0}
               ]
      after
        Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
      end
    end

    test "a new VM after a recompile that changed no module validates no template", %{opts: opts} do
      run(opts)
      Cache.reset()
      fake_recompile()

      assert count_validated_templates(fn -> run(opts) end) == 0
    end

    test "a new VM after a recompile that changed no module keeps the runtime state and every page state it loaded",
         %{opts: opts} do
      run(opts)
      %{runtime: runtime} = cache_state()
      Cache.reset()
      fake_recompile()

      mfas = [{Cache, :put_page, 3}, {Cache, :put_runtime, 1}]
      Enum.each(mfas, &:erlang.trace_pattern(&1, true, [:call_count]))

      try do
        run(opts)

        assert Enum.map(mfas, &:erlang.trace_info(&1, :call_count)) == [
                 {:call_count, 0},
                 {:call_count, 0}
               ]
      after
        Enum.each(mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
      end

      %{pages_plt: pages_plt, runtime: kept_runtime} = cache_state()

      assert kept_runtime == runtime
      assert length(PLT.keys(pages_plt)) == @num_pages
    end

    test "a new VM rebuilds the pages reaching a module edited since the dumps", %{opts: opts} do
      run(opts)
      pages_reaching_module_2 = count_pages_reaching(Module2)
      fake_edit_in_dump(Module2, opts)
      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) == pages_reaching_module_2
      assert pages_reaching_module_2 < @num_pages
      test_page_bundles(opts)
    end

    test "a new VM rebuilds the pages an earlier run left pending", %{opts: opts} do
      run(opts)
      pages_reaching_module_2 = count_pages_reaching(Module2)
      fake_edit_in_dump(Module2, opts)
      Cache.reset()
      fake_recompile()
      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))
      Cache.reset()

      assert count_built_bundles(fn -> run(opts) end) == pages_reaching_module_2
      test_page_bundles(opts)
    end

    test "a new VM whose bundle inputs differ rebuilds every page, the runtime and the chunks", %{
      opts: opts
    } do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      run(opts)
      Cache.reset()

      Application.put_env(:hologram, :client_stacktraces, not Hologram.client_stacktraces?())

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      test_page_bundles(opts)
    end

    test "a compile state dump of another version is not loaded", %{opts: opts} do
      run(opts)
      dump_path = Path.join(opts[:build_dir], Reflection.compile_state_dump_file_name())
      File.write!(dump_path, SerializationUtils.serialize({0, %{}}))
      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      assert {21, _compile_state} = load_compile_state_dump(opts)
    end

    # Stands for a compile killed between the call graph dump and the module info dump: the graph
    # can be from an edit the infos are from before, so neither dump is loaded.
    test "a new VM loads no before picture the marker marks", %{opts: opts} do
      run(opts)

      marker_path = Path.join(opts[:build_dir], Reflection.before_picture_pending_file_name())
      File.write!(marker_path, "")

      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      refute File.exists?(marker_path)
    end

    test "a compile state dump without a call graph dump is not loaded", %{opts: opts} do
      run(opts)

      opts[:build_dir]
      |> Path.join(Reflection.call_graph_dump_file_name())
      |> File.rm!()

      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      test_page_bundles(opts)
    end

    test "rebuilds the page reaching a module whose imported JavaScript changed", %{opts: opts} do
      import_fixture_copy(Module4)
      run(opts)
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("js_fixture.mjs", fn ->
        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[Module3]]
      test_page_bundles(opts)
    end

    test "a new VM rebuilds the page reaching a module whose imported JavaScript changed", %{
      opts: opts
    } do
      import_fixture_copy(Module4)
      run(opts)
      Cache.reset()
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("js_fixture.mjs", fn ->
        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[Module3]]
      test_page_bundles(opts)
    end

    test "rebuilds the page again once an edit of its imported JavaScript is undone", %{
      opts: opts
    } do
      import_fixture_copy(Module4)
      run(opts)
      with_edited_fixture("js_fixture.mjs", fn -> run(opts) end)
      {record_built, recorded_built} = record_calls()

      run(Keyword.put(opts, :bundles_built, record_built))

      assert recorded_built.() == [[Module3]]
    end

    test "rebuilds only the runtime when imported JavaScript it registers changed",
         %{opts: opts} do
      import_fixture_copy(Module5)
      run(opts)
      assert MapSet.member?(cache_state().runtime.js_binding_modules, Module5)
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("runtime_js_fixture.mjs", fn ->
        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[:runtime]]
      test_runtime_bundle(opts)
    end

    test "a new VM rebuilds only the runtime when imported JavaScript it registers changed",
         %{opts: opts} do
      import_fixture_copy(Module5)
      run(opts)
      Cache.reset()
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("runtime_js_fixture.mjs", fn ->
        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[:runtime]]
      test_runtime_bundle(opts)
    end

    test "keeps the files every kept bundle read", %{opts: opts} do
      run(opts)

      %{js_input_paths: js_input_paths, pages_plt: pages_plt, runtime: runtime} = cache_state()
      {:ok, page_state} = PLT.get(pages_plt, Module3)
      {21, compile_state} = load_compile_state_dump(opts)

      fixture_paths =
        Enum.map(
          ["js_fixture.mjs", "js_fixture_helper.mjs", "runtime_js_fixture.mjs"],
          &Path.join(@compile_fixtures_dir, &1)
        )

      [page_fixture_path, helper_fixture_path, runtime_fixture_path] = fixture_paths

      assert Enum.all?(fixture_paths, &MapSet.member?(js_input_paths, &1))
      assert {:digest, _digest} = page_state.bundle_info.js_inputs[page_fixture_path]
      assert {:digest, _digest} = page_state.bundle_info.js_inputs[helper_fixture_path]
      assert Map.keys(runtime.bundle_info.js_inputs) == [runtime_fixture_path]
      assert compile_state.js_input_paths == js_input_paths
    end

    test "rebuilds the page whose imported JavaScript imports an edited file", %{opts: opts} do
      import_fixture_copy(Module4)
      run(opts)
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("js_fixture_helper.mjs", fn ->
        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[Module3]]
      test_page_bundles(opts)
    end

    test "rebuilds a page that read an older content of a file than another kept bundle", %{
      opts: opts
    } do
      import_fixture_copy(Module4)
      run(opts)
      path = Path.join(@js_fixtures_dir, "js_fixture.mjs")
      {record_built, recorded_built} = record_calls()

      with_edited_fixture("js_fixture.mjs", fn ->
        # Another bundle read the edited file, so its record holds the fingerprint now, while the page
        # still holds the fingerprint of the content its bundle was built from.
        %{runtime: runtime} = cache_state()
        fingerprints = Compiler.fingerprint_js_inputs([path], nil)

        runtime
        |> update_in([:bundle_info, :js_inputs], &Map.merge(&1, fingerprints))
        |> Cache.put_runtime()

        # A check against the newest record alone would find nothing changed.
        %{pages_plt: pages_plt, runtime: kept_runtime} = cache_state()
        {:ok, page_state} = PLT.get(pages_plt, Module3)
        assert kept_runtime.bundle_info.js_inputs[path] == fingerprints[path]
        assert page_state.bundle_info.js_inputs[path] != fingerprints[path]

        run(Keyword.put(opts, :bundles_built, record_built))
      end)

      assert recorded_built.() == [[Module3]]
    end

    test "rebuilds only the runtime when the client config it sets changed",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_error_overlay) end)
      run(opts)

      Application.put_env(:hologram, :client_error_overlay, not Hologram.client_error_overlay?())
      {record_built, recorded_built} = record_calls()

      run(Keyword.put(opts, :bundles_built, record_built))

      assert recorded_built.() == [[:runtime]]
      test_runtime_bundle(opts)
    end

    test "a new VM rebuilds only the runtime when the client config it sets changed",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_error_overlay) end)
      run(opts)
      Cache.reset()

      Application.put_env(:hologram, :client_error_overlay, not Hologram.client_error_overlay?())
      {record_built, recorded_built} = record_calls()

      run(Keyword.put(opts, :bundles_built, record_built))

      assert recorded_built.() == [[:runtime]]
      test_runtime_bundle(opts)
    end

    test "keeps the client config the runtime bundle was built with", %{opts: opts} do
      run(opts)

      assert cache_state().runtime.client_config == Compiler.client_config()
    end

    test "puts the functions that only error reporting needs in the error bundle", %{opts: opts} do
      run(opts)

      %{bundle_info: bundle_info, error_bundle_info: error_bundle_info} = cache_state().runtime

      assert Path.basename(error_bundle_info.static_bundle_path) =~
               ~r/^runtime-errors-[A-Z2-7]{8}\.js$/

      runtime_js = File.read!(bundle_info.static_bundle_path)
      error_js = File.read!(error_bundle_info.static_bundle_path)

      # A sentence of erl_erts_errors, which only the message of an error that ERTS raised has.
      message = "not an iolist term"

      refute runtime_js =~ message
      assert error_js =~ message

      refute runtime_js =~ ~r/pendingErrorCode=[^=]/
      assert error_js =~ "globalThis.Hologram.pendingErrorCode="

      hand_ports = [
        "elixir/erlang_error.mjs",
        "elixir/function_clause_error.mjs",
        "elixir/protocol/undefined_error.mjs"
      ]

      error_sources = bundle_sources(error_bundle_info)

      for path <- hand_ports do
        refute Enum.any?(runtime_sources(), &String.ends_with?(&1, "/assets/js/#{path}"))
        assert Enum.any?(error_sources, &String.ends_with?(&1, "/assets/js/#{path}"))
      end

      # The runtime's classes come from the runtime, not from a second copy.
      refute Enum.any?(error_sources, &String.ends_with?(&1, "/assets/js/interpreter.mjs"))
    end

    test "keeps the error bundle with the runtime bundle when an edit reaches neither", %{
      opts: opts
    } do
      run(opts)
      runtime = cache_state().runtime

      fake_edit(Module7)

      refute :runtime in run_recording_built(opts)

      assert Map.take(cache_state().runtime, [:bundle_info, :error_bundle_info]) ==
               Map.take(runtime, [:bundle_info, :error_bundle_info])

      test_runtime_bundle(opts)
    end

    test "rebuilds both bundles when a function moves from one to the other", %{opts: opts} do
      run(opts)

      old_bundle_info = put_kept_runtime_bundle_under_old_digest(opts)
      runtime = cache_state().runtime
      [eager_mfa | other_eager_mfas] = runtime.eager_mfas

      Cache.put_runtime(%{
        runtime
        | eager_mfas: other_eager_mfas,
          error_mfas: Enum.sort([eager_mfa | runtime.error_mfas])
      })

      fake_edit(Module7)

      assert :runtime in run_recording_built(opts)

      new_runtime = cache_state().runtime

      assert eager_mfa in new_runtime.eager_mfas
      assert new_runtime.bundle_info != old_bundle_info
      assert new_runtime.error_bundle_info != runtime.error_bundle_info

      test_runtime_bundle(opts)
    end

    test "rebuilds both bundles when a module with functions in the error bundle alone was edited",
         %{opts: opts} do
      run(opts)

      old_bundle_info = put_kept_runtime_bundle_under_old_digest(opts)
      old_error_bundle_info = cache_state().runtime.error_bundle_info

      fake_edit(find_editable_error_module())

      assert :runtime in run_recording_built(opts)
      assert cache_state().runtime.bundle_info != old_bundle_info
      assert cache_state().runtime.error_bundle_info != old_error_bundle_info

      test_runtime_bundle(opts)
    end

    test "rebuilds both bundles when a file of the error bundle is gone", %{opts: opts} do
      run(opts)

      for path_fun <- [
            & &1.static_bundle_path,
            &Compiler.gzip_path(&1.static_bundle_path),
            & &1.static_source_map_path
          ] do
        cache_state().runtime.error_bundle_info
        |> path_fun.()
        |> File.rm!()

        assert run_recording_built(opts) == [:runtime]
        test_runtime_bundle(opts)
      end
    end

    test "rebuilds both bundles when a file the error bundle read changed", %{opts: opts} do
      run(opts)

      path = Path.join(@compile_fixtures_dir, "runtime_js_fixture.mjs")

      runtime = cache_state().runtime
      error_bundle_info = %{runtime.error_bundle_info | js_inputs: %{path => {:digest, "old"}}}
      Cache.put_runtime(%{runtime | error_bundle_info: error_bundle_info})

      assert run_recording_built(opts) == [:runtime]
      assert cache_state().runtime.error_bundle_info == runtime.error_bundle_info
    end

    test "rebuilds both bundles when a hand port of the error bundle was edited", %{opts: opts} do
      run(opts)

      old_bundle_info = put_kept_runtime_bundle_under_old_digest(opts)
      old_error_bundle_info = cache_state().runtime.error_bundle_info

      # The edit is faked in the kept state: the inputs hold another size of the files.
      %{bundle_inputs: bundle_inputs} = cache_state()

      {hand_ports, other_js_sources} =
        Enum.split_with(bundle_inputs.js_sources, fn {path, _mtime, _size} ->
          path in [
            "elixir/erlang_error.mjs",
            "elixir/function_clause_error.mjs",
            "elixir/protocol/undefined_error.mjs"
          ]
        end)

      assert length(hand_ports) == 3

      edited_hand_ports =
        Enum.map(hand_ports, fn {path, mtime, size} -> {path, mtime, size + 1} end)

      js_sources = Enum.sort(edited_hand_ports ++ other_js_sources)
      Cache.put_bundle_inputs(%{bundle_inputs | js_sources: js_sources})

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      assert cache_state().runtime.bundle_info != old_bundle_info
      assert cache_state().runtime.error_bundle_info != old_error_bundle_info

      test_runtime_bundle(opts)
    end

    test "keeps the optional subsystems the runtime bundle was built with", %{opts: opts} do
      run(opts)

      assert cache_state().runtime.subsystems == [:data_layer, :dev_tools]
    end

    # The test build declares entity types, so its runtime carries the data layer: the bundle's
    # source map lists every file bundled into it.
    test "bundles the data layer into the runtime of a build with entity types", %{opts: opts} do
      run(opts)

      sources = runtime_sources()

      assert Enum.any?(sources, &String.ends_with?(&1, "/assets/js/data_layer.mjs"))
    end

    test "bundles the dev tools into the runtime in the test env", %{opts: opts} do
      run(opts)

      assert :dev_tools in cache_state().runtime.subsystems
      assert bundled_dev_tools_files() == @dev_tools_files
    end

    test "bundles no dev tools into the runtime of a production build", %{opts: opts} do
      put_hologram_env("prod")

      run(opts)

      assert cache_state().runtime.subsystems == [:data_layer]
      assert bundled_dev_tools_files() == []

      # What every build reads of live reload stays.
      assert Enum.any?(runtime_sources(), &String.ends_with?(&1, "/assets/js/live_reload.mjs"))
    end

    test "bundles the dev tools into the runtime of a production build with the error overlay on",
         %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_error_overlay) end)
      Application.put_env(:hologram, :client_error_overlay, true)
      put_hologram_env("prod")

      run(opts)

      assert cache_state().runtime.subsystems == [:data_layer, :dev_tools]
      assert bundled_dev_tools_files() == @dev_tools_files
    end

    test "bundles the scheduler into the runtime", %{opts: opts} do
      run(opts)

      sources = runtime_sources()

      assert Enum.any?(sources, &String.ends_with?(&1, "/assets/js/erts/scheduler.mjs"))
    end

    test "bundles no worker pool into the runtime by default", %{opts: opts} do
      run(opts)

      assert cache_state().runtime.subsystems == [:data_layer, :dev_tools]
      assert bundled_worker_pool_files() == []
    end

    test "rebuilds only the runtime, with the worker pool, once its setting is on", %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :worker_pool) end)

      run(opts)

      Application.put_env(:hologram, :worker_pool, true)
      {record_built, recorded_built} = record_calls()

      run(Keyword.put(opts, :bundles_built, record_built))

      assert recorded_built.() == [[:runtime]]

      assert cache_state().runtime.subsystems ==
               [:data_layer, :dev_tools, :threads, :worker_pool]

      assert bundled_worker_pool_files() == @worker_pool_files
      test_runtime_bundle(opts)
    end

    test "bundles no code of OTP's servers when nothing asks for it", %{opts: opts} do
      run(opts)
      run_rebuilding(opts, PLT.keys(cache_state().pages_plt))

      %{page_mfas_plt: page_mfas_plt, runtime: runtime} = cache_state()
      mfas_by_page = PLT.get_all(page_mfas_plt)
      assert map_size(mfas_by_page) == @num_pages

      # A private function, so it's there only as compiled code, never as a hand port.
      assert {:maps, :fold_1, 4} in runtime.mfas

      server_modules = [
        :gen,
        :gen_event,
        :gen_server,
        :hologram_global_name_server,
        :hologram_kernel,
        :hologram_logger,
        :logger,
        :supervisor
      ]

      # Module23 is the page that starts a server.
      other_mfas_by_page = Map.delete(mfas_by_page, Module23)

      for {bundle, mfas} <- [{:runtime, runtime.mfas} | Map.to_list(other_mfas_by_page)] do
        server_mfas =
          Enum.filter(mfas, fn {module, _function, _arity} -> module in server_modules end)

        assert {bundle, server_mfas} == {bundle, []}

        # Not in the list, since the module's other functions need no server.
        refute {:elixir_config, :handle_call, 3} in mfas
      end
    end

    test "bundles a GenServer into the page that starts it on the client only", %{opts: opts} do
      run_rebuilding(opts, [Module23, Module24])

      # What the page's bundle holds of the GenServer Module20 and of what only its callbacks use, with
      # an anonymous function given as the function it was written in.
      server_mfas = fn page_module ->
        cache_state().page_mfas_plt
        |> PLT.get!(page_module)
        |> Enum.filter(fn {module, _function, _arity} -> module in [Module20, Module22] end)
        |> Enum.map(&CallGraph.enclosing_function/1)
        |> Enum.uniq()
        |> Enum.sort()
      end

      # A supervisor can add args to the ones in the child spec. Only start_link/1 exists, so the bundle
      # gets no code for the others.
      start_functions = for arity <- 1..8, do: {Module20, :start_link, arity}

      expected_mfas =
        Enum.sort(
          start_functions ++
            [
              {Module20, :child_spec, 1},
              {Module20, :handle_call, 3},
              {Module20, :handle_cast, 2},
              {Module20, :handle_info, 2},
              {Module20, :init, 1},
              {Module20, :terminate, 2},
              {Module22, :next, 1}
            ]
        )

      assert server_mfas.(Module23) == expected_mfas

      assert server_mfas.(Module24) == []

      # A struct type's functions ship in a chunk of their own.
      page_mfas = PLT.get!(cache_state().page_mfas_plt, Module23)
      refute {Module21, :__struct__, 0} in page_mfas
      refute {Module21, :__struct__, 1} in page_mfas

      pages_plt = cache_state().pages_plt
      assert Module21 in PLT.get!(pages_plt, Module23).chunk_types
      refute Module21 in PLT.get!(pages_plt, Module24).chunk_types
    end

    test "rebuilds only the runtime when the subsystems it was built with differ",
         %{opts: opts} do
      run(opts)

      cache_state().runtime
      |> Map.put(:subsystems, [])
      |> Cache.put_runtime()

      {record_built, recorded_built} = record_calls()

      run(Keyword.put(opts, :bundles_built, record_built))

      assert recorded_built.() == [[:runtime]]
      assert cache_state().runtime.subsystems == [:data_layer, :dev_tools]
      test_runtime_bundle(opts)
    end

    test "rebuilds only the runtime when the ported functions it was built with differ",
         %{opts: opts} do
      run(opts)

      runtime = cache_state().runtime
      assert runtime.ported_mfas == cache_state().chunks.ported_mfas

      runtime
      |> Map.update!(:ported_mfas, &tl/1)
      |> Cache.put_runtime()

      assert run_recording_built(opts) == [:runtime]
      assert cache_state().runtime == runtime
      test_runtime_bundle(opts)
    end

    # An edit that makes the app reach one more ported function leaves the kept runtime without it.
    test "the chunk registry names the kept runtime's ported functions until the first batch replaces it",
         %{opts: opts} do
      run(opts)

      test_chunk_registry_plt(opts)
      new_items = load_chunk_registry_items(opts)

      runtime = cache_state().runtime
      [added_mfa | _rest] = Compiler.list_runtime_ported_mfas([], runtime.ported_mfas)
      old_mfas = List.delete(runtime.ported_mfas, added_mfa)

      old_names = Compiler.list_runtime_ported_function_names(runtime.subsystems, old_mfas)
      old_digest = Compiler.ported_functions_digest(old_names)

      Cache.put_runtime(%{runtime | ported_mfas: old_mfas})
      Cache.put_pending_pages([Module1])

      {record_items, recorded_items} = record_calls()

      next_batch = fn remaining_pages, _links ->
        items = load_chunk_registry_items(opts)
        record_items.({items[:ported_functions], items[:ported_functions_digest]})
        MapSet.to_list(remaining_pages)
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert hd(recorded_items.()) == {old_names, old_digest}

      assert length(new_items[:ported_functions]) == length(old_names) + 1
      assert load_chunk_registry_items(opts) == new_items
      test_chunk_registry_plt(opts)
    end

    # No runtime is kept after a compile that failed while rebuilding it.
    test "the chunk registry names no ported functions until the first batch when no runtime state is kept",
         %{opts: opts} do
      run(opts)

      Cache.put_runtime(nil)
      Cache.put_pending_pages([Module1])

      {record_names, recorded_names} = record_calls()

      next_batch = fn remaining_pages, _links ->
        record_names.(load_chunk_registry_items(opts)[:ported_functions])
        MapSet.to_list(remaining_pages)
      end

      run(Keyword.put(opts, :next_batch, next_batch))

      assert hd(recorded_names.()) == []
      test_chunk_registry_plt(opts)
    end

    test "renders the same runtime from the kept chunks when no runtime state is kept",
         %{opts: opts} do
      run(opts)

      runtime = cache_state().runtime
      Cache.put_runtime(nil)

      assert count_calls({CallGraph, :list_reached_ported_mfas, 2}, fn ->
               assert :runtime in run_recording_built(opts)
             end) == 0

      assert cache_state().runtime == runtime
      test_runtime_bundle(opts)
    end

    test "ships every ported function that a function of a bundle calls", %{opts: opts} do
      run_rebuilding(opts, list_test_pages())

      %{
        call_graph: call_graph,
        chunks: chunks,
        page_mfas_plt: page_mfas_plt,
        runtime: runtime
      } = cache_state()

      mfas_by_page = PLT.get_all(page_mfas_plt)

      listed_pages =
        mfas_by_page
        |> Map.keys()
        |> Enum.sort()

      assert listed_pages == Enum.sort(list_test_pages())

      bundled_mfas =
        [runtime.mfas | Map.values(chunks.mfas_by_signature) ++ Map.values(mfas_by_page)]
        |> Enum.concat()
        |> MapSet.new()

      ported_mfas = MapSet.new(CallGraph.manually_ported_elixir_mfas())

      called_ports =
        for {from_vertex, to_vertex} <- CallGraph.edges(call_graph),
            to_vertex in ported_mfas,
            caller = CallGraph.calling_vertex(from_vertex),
            caller in bundled_mfas,
            uniq: true,
            do: to_vertex

      assert {Hologram.Auth, :can?, 3} in called_ports
      assert called_ports -- list_shipped_ports() == []
    end

    test "keeps the bundles of the pages it doesn't rebuild", %{opts: opts} do
      run(opts)

      kept_bundle_paths =
        cache_state().pages_plt
        |> PLT.get_all()
        |> Enum.reject(fn {_page_module, page_state} ->
          MapSet.member?(page_state.modules, Module2)
        end)
        |> Enum.map(fn {_page_module, page_state} ->
          page_state.bundle_info.static_bundle_path
        end)

      %{dumped_at: dumped_at, editable_modules: editable_modules, module_infos: module_infos} =
        cache_state()

      report_compiled(Module2)
      edited_info = %{module_infos[Module2] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | Module2 => edited_info},
        dumped_at,
        editable_modules
      )

      run(opts)

      assert kept_bundle_paths != []
      assert Enum.all?(kept_bundle_paths, &File.exists?/1)
      test_page_bundles(opts)
    end

    test "rebuilds a page whose kept bundle is gone", %{opts: opts} do
      run(opts)

      {:ok, page_state} = PLT.get(cache_state().pages_plt, Module1)
      File.rm!(page_state.bundle_info.static_bundle_path)

      assert count_built_bundles(fn -> run(opts) end) == 1

      assert File.exists?(page_state.bundle_info.static_bundle_path)
      test_page_bundles(opts)
    end

    test "forgets the state and the bundle of a page that no longer exists", %{opts: opts} do
      run(opts)
      paths = put_removed_page(opts)

      run(opts)

      assert PLT.get(cache_state().pages_plt, :gone_page) == :error
      refute Enum.any?(paths, &File.exists?/1)
    end

    test "reports a page that no longer exists when there is no page to build", %{opts: opts} do
      run(opts)
      put_removed_page(opts)

      assert run_recording_built(opts) == [:gone_page]
    end

    test "reports a page that no longer exists with the first batch, after the page built", %{
      opts: opts
    } do
      run(opts)
      put_removed_page(opts)

      [page_1, page_2] =
        2
        |> put_pending_kept_pages()
        |> Enum.sort()

      {record_built, recorded_built} = record_calls()
      next_batch = fn remaining_pages, _links -> [Enum.min(remaining_pages)] end

      run(Keyword.merge(opts, bundles_built: record_built, next_batch: next_batch))

      assert recorded_built.() == [[page_1, :gone_page], [page_2]]
    end

    test "reports a page that no longer exists when the first answer is to stop", %{opts: opts} do
      run(opts)
      put_removed_page(opts)
      put_pending_kept_pages(1)

      next_batch = fn _remaining_pages, _links -> :stop end

      assert run_recording_built(Keyword.put(opts, :next_batch, next_batch)) == [:gone_page]
    end

    test "reports a page that no longer exists once, after a compile that failed while bundling",
         %{opts: opts} do
      run(opts)
      put_removed_page(opts)

      # A page to build, so that the compile reaches esbuild.
      [page_module] =
        1
        |> put_pending_kept_pages()
        |> MapSet.to_list()

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert run_recording_built(opts) == [page_module, :gone_page]
      assert run_recording_built(opts) == []
    end

    test "reports a page that no longer exists though no compile has built it", %{opts: opts} do
      run(opts)
      kept_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(kept_pages)
      Cache.put_pending_pages([page_module, :gone_page])

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert run_recording_built(opts) == [page_module, :gone_page]
      assert cache_state().pending_pages == MapSet.new()
    end

    test "a new VM reports a page that no longer exists after a compile that failed while bundling",
         %{opts: opts} do
      run(opts)
      kept_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(kept_pages)
      Cache.put_pending_pages([page_module, :gone_page])

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      Cache.reset()

      assert run_recording_built(opts) == [page_module, :gone_page]
    end

    test "rebuilds a page restored after a compile that failed before reporting its removal", %{
      opts: opts
    } do
      run(opts)

      # A page to build, so that the compile reaches esbuild.
      kept_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(kept_pages)

      beam_path = :code.which(Module7)
      bytecode = File.read!(beam_path)
      remove_beam(Module7)
      fake_recompile()

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end
      assert MapSet.member?(cache_state().pending_pages, Module7)

      File.write!(beam_path, bytecode)
      fake_recompile()

      built_entries = run_recording_built(opts)

      assert page_module in built_entries
      assert Module7 in built_entries
    end

    test "rebundles the runtime when a module it carries was edited", %{opts: opts} do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos,
        runtime: runtime
      } = cache_state()

      # Only a beam a save can rewrite is rechecked, so the fake edit must be of such a module.
      runtime_module =
        Enum.find_value(runtime.mfas, fn {module, _function, _arity} ->
          if MapSet.member?(editable_modules, module) and Map.has_key?(module_infos, module),
            do: module
        end)

      report_compiled(runtime_module)
      edited_info = %{module_infos[runtime_module] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | runtime_module => edited_info},
        dumped_at,
        editable_modules
      )

      # The edit is faked in the kept infos, so the beam and with it the rebuilt bundle are
      # byte-identical and keep their digest; what the test asserts is that the bundle was built.
      mfa = {Compiler, :create_runtime_entry_file, 5}
      :erlang.trace_pattern(mfa, true, [:call_count])

      try do
        run(opts)

        assert :erlang.trace_info(mfa, :call_count) == {:call_count, 1}
      after
        :erlang.trace_pattern(mfa, false, [:call_count])
      end

      assert cache_state().runtime.mfas == runtime.mfas
      test_runtime_bundle(opts)
    end

    test "rebundles the runtime when its bundle is gone", %{opts: opts} do
      run(opts)

      runtime = cache_state().runtime
      File.rm!(runtime.bundle_info.static_bundle_path)

      assert run_recording_built(opts) == [:runtime]

      assert File.exists?(cache_state().runtime.bundle_info.static_bundle_path)
      test_runtime_bundle(opts)
    end

    test "rebundles the runtime when its source map is gone", %{opts: opts} do
      run(opts)

      runtime = cache_state().runtime
      File.rm!(runtime.bundle_info.static_source_map_path)

      assert run_recording_built(opts) == [:runtime]

      test_runtime_bundle(opts)
    end

    test "builds the implementation for a struct type no page names into a chunk bundle", %{
      opts: opts
    } do
      run(opts)

      %{chunks: chunks, pages_plt: pages_plt, runtime: runtime} = cache_state()

      chunk_bundle_paths =
        chunks.bundle_infos
        |> Map.values()
        |> Enum.map(& &1.static_bundle_path)

      page_bundle_paths =
        pages_plt
        |> PLT.get_all()
        |> Map.values()
        |> Enum.map(& &1.bundle_info.static_bundle_path)

      assert [_chunk_bundle_path] = Enum.filter(chunk_bundle_paths, &defines_chunk_only_impl?/1)
      refute defines_chunk_only_impl?(runtime.bundle_info.static_bundle_path)
      refute Enum.any?(page_bundle_paths, &defines_chunk_only_impl?/1)
    end

    test "a run with no changes keeps the chunk bundles", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      {record_built, recorded_built} = record_calls()

      assert count_calls({Compiler, :create_chunk_entry_files, 4}, fn ->
               run(Keyword.put(opts, :bundles_built, record_built))
             end) == 0

      assert recorded_built.() == []
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "a new VM keeps the chunk bundles", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      Cache.reset()
      fake_recompile()

      assert count_calls({Compiler, :create_chunk_entry_files, 4}, fn -> run(opts) end) == 0
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "a run with no chunk state kept derives the chunks again", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      Cache.put_chunks(nil)

      Code.ensure_loaded!(CallGraph)

      assert count_calls({CallGraph, :build_chunk_reach, 4}, fn -> run(opts) end) == 1
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "rebundles the chunks alone when a module only they carry was edited", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      fake_edit(@chunk_only_impl)
      {record_built, recorded_built} = record_calls()

      # The edit is faked in the kept infos, so the beam and with it the rebuilt bundles are
      # byte-identical and keep their digests; what the test asserts is that they were built.
      assert count_calls({Compiler, :create_chunk_entry_files, 4}, fn ->
               run(Keyword.put(opts, :bundles_built, record_built))
             end) == 1

      assert recorded_built.() == [[:chunks]]
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "rebundles only the chunks that carry an edited module", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      carrying = signatures_carrying(chunks, @chunk_only_impl)
      assert length(carrying) < map_size(chunks.bundle_infos)

      fake_edit(@chunk_only_impl)

      assert count_built_bundles(fn -> run(opts) end) == length(carrying)
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "rebundles the chunk of a struct type whose field order alone changed", %{opts: opts} do
      type = @unnamed_struct_type
      beam_path = :code.which(type)
      remove_beam(type)

      run_with_fields = fn fields ->
        write_struct_beam(type, beam_path, fields)
        run(opts)

        assert [digest] = load_chunk_registry_items(opts)[{:type, type}]

        opts[:static_dir]
        |> Path.join("chunk-#{digest}.js")
        |> File.read!()
      end

      registration = &~s/registerStructFields({"#{Reflection.module_name(type)}":#{&1}})/

      assert run_with_fields.([:my_field, :a]) =~ registration.(~s/["my_field","a"]/)
      assert run_with_fields.([:a, :my_field]) =~ registration.(~s/["a","my_field"]/)
    end

    test "rebundles the runtime when the field order alone of a struct type it defines changed",
         %{opts: opts} do
      run(opts)
      assert {Action, :__struct__, 0} in cache_state().runtime.mfas

      beam_path = :code.which(Action)
      remove_beam(Action)

      run_with_fields = fn fields ->
        write_struct_beam(Action, beam_path, fields)
        run(opts)

        File.read!(cache_state().runtime.bundle_info.static_bundle_path)
      end

      registration = &~s/"Hologram.Component.Action":#{&1}/

      assert run_with_fields.(target: nil, params: %{}, name: nil, delay: 0) =~
               registration.(~s/["target","params","name","delay"]/)

      assert run_with_fields.(name: nil, target: nil, delay: 0, params: %{}) =~
               registration.(~s/["name","target","delay","params"]/)
    end

    # A new VM has no compiled JS. Every chunk's size is kept, so the chunks are folded
    # again with none of them rendered, and a kept chunk is not rendered either.
    test "a page edit in a new VM renders no chunk", %{opts: opts} do
      start_cold(opts)
      assert compiles_to_js?(@chunk_only_impl, fn -> run(opts) end)

      chunks = cache_state().chunks
      Cache.reset()
      fake_recompile()
      fake_edit_in_dump(Module1, opts)

      refute compiles_to_js?(@chunk_only_impl, fn -> run(opts) end)
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "rebundles the chunks when one's bundle is gone", %{opts: opts} do
      run(opts)

      [bundle_info | _rest] = Map.values(cache_state().chunks.bundle_infos)
      File.rm!(bundle_info.static_bundle_path)

      assert count_built_bundles(fn -> run(opts) end) == 1
      test_chunk_bundles(opts)
    end

    test "drops the chunk of a signature the app no longer has", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks

      # A chunk of a type the app does not have, as a build that had the type would have left it.
      [bundle_path | _other_paths] = put_dropped_chunk(opts)

      Cache.put_chunks(%{
        cache_state().chunks
        | mfas_by_signature:
            Map.put(chunks.mfas_by_signature, MapSet.new([NoSuchStruct]), [
              {NoSuchStruct, :__struct__, 0}
            ])
      })

      fake_edit(@chunk_only_impl)
      run(opts)

      items = load_chunk_registry_items(opts)

      refute File.exists?(bundle_path)
      refute File.exists?(bundle_path <> ".map")
      refute Map.has_key?(items, {:type, NoSuchStruct})
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "deletes a chunk file that no state names, and reports nothing", %{opts: opts} do
      run(opts)
      paths = put_stray_chunk_files(opts)

      assert run_recording_built(opts) == []
      refute Enum.any?(paths, &File.exists?/1)
      test_chunk_bundles(opts)
    end

    test "reports a chunk the app no longer has once, with nothing to build", %{opts: opts} do
      run(opts)
      chunks = cache_state().chunks
      paths = put_dropped_chunk(opts)

      assert run_recording_built(opts) == [:chunks]
      refute Enum.any?(paths, &File.exists?/1)
      assert cache_state().chunks == chunks

      assert run_recording_built(opts) == []
    end

    test "reports a chunk the app no longer has once, after a compile that failed while bundling",
         %{opts: opts} do
      run(opts)
      chunks = cache_state().chunks

      # As a compile in another OS process, which got to the build dir first, leaves it.
      opts
      |> put_dropped_chunk()
      |> Enum.each(&File.rm!/1)

      # A page to build, so that the compile reaches esbuild.
      kept_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(kept_pages)

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert run_recording_built(opts) == [:chunks, page_module]
      assert run_recording_built(opts) == []
      assert cache_state().chunks == chunks
    end

    test "a new VM reports a chunk the app no longer has after a compile that failed while bundling",
         %{opts: opts} do
      run(opts)
      put_dropped_chunk(opts)
      kept_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(kept_pages)

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      Cache.reset()

      assert run_recording_built(opts) == [:chunks, page_module]
      assert run_recording_built(opts) == []
    end

    test "reports a chunk that goes before compiles that failed have rebuilt it", %{opts: opts} do
      run(opts)

      [signature] = signatures_carrying(cache_state().chunks, @chunk_only_impl)
      bundle_path = cache_state().chunks.bundle_infos[signature].static_bundle_path
      fake_edit(@chunk_only_impl)

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      # Twice, so that the second one has to carry the mark over.
      for _run <- 1..2 do
        assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end
      end

      remove_beam(@chunk_only_impl)
      remove_beam(@chunk_only_type)

      assert run_recording_built(opts) == [:chunks]
      refute Map.has_key?(cache_state().chunks.mfas_by_signature, signature)
      refute File.exists?(bundle_path)

      assert run_recording_built(opts) == []
    end

    test "the chunk registry names no chunk whose file is gone while chunks are rebuilt", %{
      opts: opts
    } do
      run(opts)

      opts
      |> put_dropped_chunk()
      |> Enum.each(&File.rm!/1)

      items = load_chunk_registry_items(opts)
      fake_edit(@chunk_only_impl)

      # The registry stays as written before the first batch.
      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert load_chunk_registry_items(opts) == items
    end

    test "reports a dropped chunk and a removed page once when a later batch fails", %{
      opts: opts
    } do
      run(opts)
      put_removed_page(opts)
      put_dropped_chunk(opts)

      [page_1, page_2] =
        2
        |> put_pending_kept_pages()
        |> Enum.sort()

      {record_built, recorded_built} = record_calls()

      next_batch = fn remaining_pages, _links ->
        if MapSet.size(remaining_pages) == 2, do: [page_1], else: raise("batch failed")
      end

      failing_opts = Keyword.merge(opts, bundles_built: record_built, next_batch: next_batch)

      assert_raise RuntimeError, "batch failed", fn -> run(failing_opts) end
      assert recorded_built.() == [[:chunks, page_1, :gone_page]]

      assert run_recording_built(opts) == [page_2]
    end

    test "rebundles the chunks when one's source map is gone", %{opts: opts} do
      run(opts)

      [bundle_info | _rest] = Map.values(cache_state().chunks.bundle_infos)
      File.rm!(bundle_info.static_source_map_path)

      assert count_calls({Compiler, :create_chunk_entry_files, 4}, fn -> run(opts) end) == 1
      test_chunk_bundles(opts)
    end

    test "removes the chunk bundles a rebuild replaced", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      {_type, old_bundle_info} = put_kept_chunk_bundle_under_old_digest(opts)

      fake_edit(@chunk_only_impl)
      run(opts)

      refute File.exists?(old_bundle_info.static_bundle_path)

      refute old_bundle_info.static_bundle_path
             |> Compiler.gzip_path()
             |> File.exists?()

      refute File.exists?(old_bundle_info.static_source_map_path)
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "the chunk registry names the chunks of a struct type no page names", %{opts: opts} do
      run(opts)

      assert [digest] = load_chunk_registry_items(opts)[{:type, @chunk_only_type}]

      assert opts[:static_dir]
             |> Path.join("chunk-#{digest}.js")
             |> defines_chunk_only_impl?()

      test_chunk_registry_plt(opts)
    end

    test "the chunk registry names the chunks of an exception's callbacks apart from its type's",
         %{
           opts: opts
         } do
      run(opts)

      items = load_chunk_registry_items(opts)

      # Both callbacks call code that can wait, so they can pause.
      for {callback, type, arity} <- [{:blame, KeyError, 2}, {:exception, URI.Error, 1}] do
        assert Enum.any?(items[{callback, type}], fn digest ->
                 opts[:static_dir]
                 |> Path.join("chunk-#{digest}.js")
                 |> File.read!()
                 |> defined_in_minified?(
                   "definePausableFunction",
                   type,
                   Atom.to_string(callback),
                   arity
                 )
               end)
      end

      test_chunk_registry_plt(opts)
    end

    test "the chunk registry names no chunk for an exception's callback the runtime holds", %{
      opts: opts
    } do
      run(opts)

      assert {KeyError, :exception, 1} in cache_state().runtime.mfas

      items = load_chunk_registry_items(opts)
      refute Map.has_key?(items, {:exception, KeyError})
    end

    test "no chunk mixes struct types with exception callbacks", %{opts: opts} do
      run(opts)

      signatures = Map.keys(cache_state().chunks.mfas_by_signature)

      assert Enum.any?(signatures, &callback_signature?/1)

      for signature <- signatures do
        assert callback_signature?(signature) or Enum.all?(signature, &is_atom/1)
      end
    end

    test "no page preloads a chunk of exception callbacks", %{opts: opts} do
      run(opts)

      callback_digests =
        for {signature, bundle_info} <- cache_state().chunks.bundle_infos,
            callback_signature?(signature),
            do: bundle_info.digest

      assert callback_digests != []

      for {{:page, _page_module}, digests} <- load_chunk_registry_items(opts) do
        assert digests -- callback_digests == digests
      end
    end

    test "a second compile keeps the chunks of the exception callbacks", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      items = load_chunk_registry_items(opts)

      assert Enum.any?(chunks.bundle_infos, fn {signature, _bundle_info} ->
               callback_signature?(signature)
             end)

      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) == 0
      assert cache_state().chunks == chunks
      assert load_chunk_registry_items(opts) == items
      test_chunk_bundles(opts)
    end

    # The page declares one ref, its layout another, and a component it renders a keyed one.
    test "a page bundle carries the refs its page renders with its layout", %{opts: opts} do
      run(opts)

      %{bundle_info: %{static_bundle_path: bundle_path}} =
        PLT.get!(cache_state().pages_plt, Module8)

      # The bundle is minified, so the call is matched from the method name on.
      assert bundle_path
             |> File.read!()
             |> String.contains?(
               ~s'putPageRefNames("Elixir.Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module8",[["item",1],["menu",0],["search",0]])'
             )
    end

    # The runtime's own code names the struct, so the runtime bundle holds its struct functions and
    # no chunk is left to load for it.
    test "the chunk registry names no chunk for a struct type the runtime's code names", %{
      opts: opts
    } do
      run(opts)

      runtime_bundle_path = cache_state().runtime.bundle_info.static_bundle_path
      items = load_chunk_registry_items(opts)

      assert defines_struct_function?(runtime_bundle_path, Hologram.Component, 0)
      refute Map.has_key?(items, {:type, Hologram.Component})
    end

    test "the chunk registry names the chunk of a struct type's struct functions, for a type with no implementation that no page names",
         %{opts: opts} do
      run(opts)

      assert [digest] = load_chunk_registry_items(opts)[{:type, @unnamed_struct_type}]

      chunk_bundle_path = Path.join(opts[:static_dir], "chunk-#{digest}.js")

      assert defines_struct_function?(chunk_bundle_path, @unnamed_struct_type, 0)
      assert defines_struct_function?(chunk_bundle_path, @unnamed_struct_type, 1)
    end

    test "the chunk registry names the kept chunks until the first batch replaces them", %{
      opts: opts
    } do
      run(opts)

      {type, old_bundle_info} = put_kept_chunk_bundle_under_old_digest(opts)

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      {record_digests, recorded_digests} = record_calls()

      # The chunk registry dump is read as the first batch is asked for, and as it is reported.
      next_batch = fn remaining_pages, _links ->
        items = load_chunk_registry_items(opts)
        record_digests.({items[{:type, type}], items[:build_digest]})
        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built ->
        items = load_chunk_registry_items(opts)
        record_digests.({items[{:type, type}], items[:build_digest]})
      end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [{digests_before, build_digest_before}, {digests_after, build_digest_after}] =
               recorded_digests.()

      assert old_bundle_info.digest in digests_before
      refute old_bundle_info.digest in digests_after
      assert build_digest_before != build_digest_after
      test_chunk_registry_plt(opts)
    end

    test "the chunk registry names the file system's chunk for a type while the kept chunk served for it reads files",
         %{opts: opts} do
      run(opts)

      {type, _old_bundle_info} = put_kept_chunk_bundle_under_old_digest(opts)
      chunks = cache_state().chunks
      [signature] = signatures_carrying(chunks, @chunk_only_impl)

      mfas_by_signature =
        Map.update!(chunks.mfas_by_signature, signature, &[{:file, :read_file, 1} | &1])

      Cache.put_chunks(%{chunks | mfas_by_signature: mfas_by_signature})

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      {record_loaders, recorded_loaders} = record_calls()

      next_batch = fn remaining_pages, _links ->
        opts
        |> list_file_system_loaders()
        |> record_loaders.()

        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built ->
        opts
        |> list_file_system_loaders()
        |> record_loaders.()
      end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [loaders_before, loaders_after] = recorded_loaders.()
      assert {:type, type} in loaders_before
      refute {:type, type} in loaders_after
    end

    test "the chunk registry names the open files' chunk for a type while the kept chunk served for it opens files",
         %{opts: opts} do
      run(opts)

      {type, _old_bundle_info} = put_kept_chunk_bundle_under_old_digest(opts)
      chunks = cache_state().chunks
      [signature] = signatures_carrying(chunks, @chunk_only_impl)

      mfas_by_signature =
        Map.update!(chunks.mfas_by_signature, signature, &[{:prim_file, :open_nif, 2} | &1])

      Cache.put_chunks(%{chunks | mfas_by_signature: mfas_by_signature})

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      {record_loaders, recorded_loaders} = record_calls()

      next_batch = fn remaining_pages, _links ->
        opts
        |> list_open_file_loaders()
        |> record_loaders.()

        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built ->
        opts
        |> list_open_file_loaders()
        |> record_loaders.()
      end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [loaders_before, loaders_after] = recorded_loaders.()
      assert {:type, type} in loaders_before
      refute {:type, type} in loaders_after
    end

    test "the chunk registry names the chunks of both file scripts for a type while the kept chunk served for it since compiles that failed opens files",
         %{opts: opts} do
      run(opts)

      {type, _old_bundle_info} = put_kept_chunk_bundle_under_old_digest(opts)
      chunks = cache_state().chunks
      [signature] = signatures_carrying(chunks, @chunk_only_impl)

      mfas_by_signature =
        Map.update!(chunks.mfas_by_signature, signature, &[{:prim_file, :open_nif, 2} | &1])

      Cache.put_chunks(%{chunks | mfas_by_signature: mfas_by_signature})

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      # Twice, so that the second one has to carry over what the first one kept.
      for _run <- 1..2 do
        assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end
      end

      {record_loaders, recorded_loaders} = record_calls()

      record_script_loaders = fn ->
        record_loaders.({list_file_system_loaders(opts), list_open_file_loaders(opts)})
      end

      next_batch = fn remaining_pages, _links ->
        record_script_loaders.()
        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built -> record_script_loaders.() end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [{file_system_before, open_file_before}, {file_system_after, open_file_after}] =
               recorded_loaders.()

      assert {:type, type} in file_system_before
      assert {:type, type} in open_file_before
      refute {:type, type} in file_system_after
      refute {:type, type} in open_file_after
    end

    test "the chunk registry names the file system's chunk for every page while the kept runtime served reads files",
         %{opts: opts} do
      run(opts)

      page_modules =
        cache_state().pages_plt
        |> PLT.keys()
        |> Enum.sort()

      runtime = cache_state().runtime
      Cache.put_runtime(%{runtime | mfas: Enum.sort([{:file, :read_file, 1} | runtime.mfas])})

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      {record_pages, recorded_pages} = record_calls()

      # The kept state has no runtime while the batches run, so this reads the registry alone.
      record_loading_pages = fn ->
        items = load_chunk_registry_items(opts)
        [digest] = items[{:type, :file_system}]
        pages = for {{:page, page_module}, digests} <- items, digest in digests, do: page_module
        sorted_pages = Enum.sort(pages)

        record_pages.(sorted_pages)
      end

      next_batch = fn remaining_pages, _links ->
        record_loading_pages.()
        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built -> record_loading_pages.() end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [pages_before, pages_after] = recorded_pages.()
      assert pages_before == page_modules
      assert pages_after == []
    end

    test "the chunk registry names the chunks of both file scripts for every page while the runtime served since compiles that failed opens files",
         %{opts: opts} do
      run(opts)

      page_modules =
        cache_state().pages_plt
        |> PLT.keys()
        |> Enum.sort()

      runtime = cache_state().runtime
      file_mfa = {:prim_file, :open_nif, 2}

      # The eager MFAs too, so that the runtime is rebuilt, which the compiles that fail never get to.
      Cache.put_runtime(%{
        runtime
        | eager_mfas: Enum.sort([file_mfa | runtime.eager_mfas]),
          mfas: Enum.sort([file_mfa | runtime.mfas])
      })

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      # Twice, so that the second one has to carry over what the first one kept.
      for _run <- 1..2 do
        assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end
      end

      assert cache_state().runtime == nil

      {record_pages, recorded_pages} = record_calls()

      # The kept state has no runtime while the batches run, so this reads the registry alone.
      record_loading_pages = fn ->
        items = load_chunk_registry_items(opts)

        pages_by_script =
          Map.new([:file_system, :open_file], fn script ->
            [digest] = items[{:type, script}]

            pages =
              for {{:page, page_module}, digests} <- items, digest in digests, do: page_module

            {script, Enum.sort(pages)}
          end)

        record_pages.(pages_by_script)
      end

      next_batch = fn remaining_pages, _links ->
        record_loading_pages.()
        MapSet.to_list(remaining_pages)
      end

      bundles_built = fn _built -> record_loading_pages.() end

      run(Keyword.merge(opts, bundles_built: bundles_built, next_batch: next_batch))

      assert [pages_before, pages_after] = recorded_pages.()
      assert pages_before == %{file_system: page_modules, open_file: page_modules}
      assert pages_after == %{file_system: [], open_file: []}
    end

    test "the build digest in the chunk registry changes when a page is removed", %{opts: opts} do
      run(opts)

      old_build_digest = load_chunk_registry_items(opts)[:build_digest]
      page_modules = List.delete(list_test_pages(), Module1)

      run(Keyword.put(opts, :page_modules, page_modules))

      items = load_chunk_registry_items(opts)

      refute Map.has_key?(items, {:page, Module1})
      assert items[:build_digest] != old_build_digest
      assert items[:build_digest] == static_dir_build_digest(opts)
    end

    test "a page preloads the chunks of the struct types its client code names", %{opts: opts} do
      run(opts)

      {:ok, page_state} = PLT.get(cache_state().pages_plt, Module7)
      items = load_chunk_registry_items(opts)

      assert page_state.chunk_types == [@page_named_type]
      assert [digest] = items[{:type, @page_named_type}]
      assert digest in items[{:page, Module7}]
      refute digest in items[{:page, Module1}]
    end

    test "a page preloads the chunks of a type only the runtime's error code names, when it has an implementation",
         %{opts: opts} do
      run(opts)

      items = load_chunk_registry_items(opts)

      assert ArithmeticError in cache_state().runtime.error_types
      assert [_digest | _rest] = digests = items[{:type, ArithmeticError}]
      assert digests -- items[{:page, Module1}] == []
    end

    test "a page preloads no chunk of a type only the runtime's error code names, when it has no implementation",
         %{opts: opts} do
      run(opts)

      items = load_chunk_registry_items(opts)

      assert BadMapError in cache_state().runtime.error_types
      assert [digest] = items[{:type, BadMapError}]
      refute digest in items[{:page, Module1}]
    end

    test "a new VM keeps the chunks each page preloads", %{opts: opts} do
      run(opts)

      items = load_chunk_registry_items(opts)
      Cache.reset()
      fake_recompile()
      run(opts)

      assert load_chunk_registry_items(opts) == items
    end

    test "a page whose code makes a regex pattern needs the regex engine", %{opts: opts} do
      run(opts)

      %{chunk_types: chunk_types} = PLT.get!(cache_state().pages_plt, Module17)
      %{chunk_types: other_chunk_types} = PLT.get!(cache_state().pages_plt, Module1)

      assert :regex_engine in chunk_types
      refute :regex_compiler in chunk_types
      refute :regex_engine in other_chunk_types
    end

    test "a page whose code compiles a string needs the regex compiler too", %{opts: opts} do
      run(opts)

      %{chunk_types: chunk_types} = PLT.get!(cache_state().pages_plt, Module19)

      assert :regex_compiler in chunk_types
      assert :regex_engine in chunk_types
    end

    # LazyHTML's Inspect implementation makes a regex pattern. Entity types of the test app have a
    # format, so every page preloads the engine.
    test "the chunk registry names the regex engine's chunk for who needs it", %{opts: opts} do
      run(opts)

      items = load_chunk_registry_items(opts)

      assert [engine_digest] = items[{:type, :regex_engine}]
      assert engine_digest in items[{:type, LazyHTML}]
      assert engine_digest in items[{:type, Regex}]
      refute engine_digest in items[{:type, @page_named_type}]
      assert engine_digest in items[{:page, Module1}]
    end

    test "the chunk registry names the regex compiler's chunk only for who compiles a string", %{
      opts: opts
    } do
      run(opts)

      items = load_chunk_registry_items(opts)

      assert [compiler_digest] = items[{:type, :regex_compiler}]
      refute compiler_digest in items[{:type, LazyHTML}]
      refute compiler_digest in items[{:type, Regex}]
      refute compiler_digest in items[{:page, Module1}]
      refute compiler_digest in items[{:page, Module17}]
      assert compiler_digest in items[{:page, Module19}]
    end

    test "the chunk registry names the regex Unicode data's chunks for who needs them", %{
      opts: opts
    } do
      run(opts)

      items = load_chunk_registry_items(opts)

      assert [unicode_digest] = items[{:type, :regex_unicode}]
      assert [used_unicode_digest] = items[{:type, :regex_used_unicode}]

      assert unicode_digest in items[{:type, Regex}]
      assert unicode_digest in items[{:page, Module19}]
      refute unicode_digest in items[{:page, Module17}]

      assert used_unicode_digest in items[{:page, Module17}]
      refute used_unicode_digest in items[{:type, Regex}]
      refute used_unicode_digest in items[{:page, Module19}]
    end

    # Module17's regex uses Lu, which needs LC too.
    test "rebuilds the used regex Unicode data's chunk when an edit changed the used properties",
         %{
           opts: opts
         } do
      run(opts)

      %{chunks: chunks} = cache_state()
      bundle_info = chunks.bundle_infos[@used_unicode_signature]
      used_properties = chunks.used_regex_properties

      assert "LC" in used_properties
      assert "Lu" in used_properties

      # As if Module17's regex had not used Lu before the edit.
      old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
      old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

      Cache.put_chunks(%{
        chunks
        | bundle_infos: Map.put(chunks.bundle_infos, @used_unicode_signature, old_bundle_info),
          used_regex_properties: used_properties -- ["LC", "Lu"]
      })

      fake_edit(Module17)
      assert :chunks in run_recording_built(opts)

      assert cache_state().chunks == chunks
      refute File.exists?(old_bundle_path)
    end

    test "keeps the used regex Unicode data's chunk when an edit leaves the used properties", %{
      opts: opts
    } do
      run(opts)

      %{chunks: chunks} = cache_state()
      fake_edit(Module17)

      refute :chunks in run_recording_built(opts)
      assert cache_state().chunks == chunks
    end

    # Every page preloads the chunks of the types the runtime's eager code names, and of the ones only
    # its error code names that have an implementation, so one of them needing the engine through its
    # chunk would bring the engine to every page.
    test "no type of the runtime's code that every page preloads needs the regex engine through its chunk",
         %{
           opts: opts
         } do
      run(opts)

      %{call_graph: call_graph, chunks: chunks, runtime: runtime} = cache_state()
      pattern_makers = CallGraph.list_pattern_makers(call_graph)

      pattern_making_types =
        chunks.mfas_by_signature
        |> Compiler.list_pattern_making_types(pattern_makers)
        |> MapSet.new(fn {type, _scripts} -> type end)

      assert LazyHTML in pattern_making_types
      assert MapSet.disjoint?(pattern_making_types, runtime.types)

      error_impl_types = MapSet.intersection(runtime.error_types, chunks.impl_types)
      assert ArithmeticError in error_impl_types
      assert MapSet.disjoint?(pattern_making_types, error_impl_types)

      assert Compiler.list_regex_scripts(runtime.mfas, pattern_makers) == []
    end

    test "the regex scripts every page needs are listed for the runtime's error code too", %{
      opts: opts
    } do
      run(opts)

      %{eager_mfas: eager_mfas, mfas: mfas} = cache_state().runtime
      fake_edit(Module1)

      assert mfas != eager_mfas
      assert calls?({Compiler, :list_shared_regex_scripts, [mfas, :_, :_]}, fn -> run(opts) end)
    end

    test "a page kept by a new VM still needs the regex engine", %{opts: opts} do
      run(opts)

      page_state = PLT.get!(cache_state().pages_plt, Module17)
      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) == 0

      assert PLT.get!(cache_state().pages_plt, Module17) == page_state
      assert :regex_engine in page_state.chunk_types
    end

    test "a page kept by a new VM still loads the code table", %{opts: opts} do
      run(opts)

      signature = MapSet.new([:code_table])
      %{digest: digest} = cache_state().chunks.bundle_infos[signature]

      Cache.reset()
      fake_recompile()

      assert count_built_bundles(fn -> run(opts) end) == 0

      page_digests =
        opts
        |> load_chunk_registry_items()
        |> Map.fetch!({:page, @page_deleting_module})

      assert digest in page_digests
    end

    test "keeps the regex engine's bundle when the chunks are grouped again", %{opts: opts} do
      run(opts)

      signature = MapSet.new([:regex_engine])
      bundle_info = cache_state().chunks.bundle_infos[signature]

      # A page edit in a new VM groups the chunks again.
      Cache.reset()
      fake_recompile()
      fake_edit_in_dump(Module1, opts)

      assert count_calls({Compiler, :create_chunk_entry_files, 4}, fn -> run(opts) end) == 0
      assert cache_state().chunks.bundle_infos[signature] == bundle_info
      assert File.exists?(bundle_info.static_bundle_path)
    end

    test "rebuilds the regex engine's bundle when one of its files was edited", %{opts: opts} do
      run(opts)

      %{bundle_inputs: bundle_inputs, chunks: chunks} = cache_state()
      signature = MapSet.new([:regex_engine])
      bundle_info = chunks.bundle_infos[signature]

      # The edit is faked in the kept state: the engine's bundle is under another digest, and the
      # inputs it was built with hold another size of the file.
      old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
      old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

      bundle_infos = Map.put(chunks.bundle_infos, signature, old_bundle_info)
      Cache.put_chunks(%{chunks | bundle_infos: bundle_infos})

      {[{path, mtime, size}], other_js_sources} =
        Enum.split_with(bundle_inputs.js_sources, fn {path, _mtime, _size} ->
          Path.basename(path) == "regex_interpreter.mjs"
        end)

      js_sources = Enum.sort([{path, mtime, size + 1} | other_js_sources])
      Cache.put_bundle_inputs(%{bundle_inputs | js_sources: js_sources})

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      assert cache_state().chunks.bundle_infos[signature].digest == bundle_info.digest
      refute File.exists?(old_bundle_path)
    end

    test "rebuilds the open files' bundle when one of its files was edited", %{opts: opts} do
      run(opts)

      %{bundle_inputs: bundle_inputs, chunks: chunks} = cache_state()
      signature = MapSet.new([:open_file])
      bundle_info = chunks.bundle_infos[signature]

      # The edit is faked in the kept state: the bundle is under another digest, and the inputs it was
      # built with hold another size of the file.
      old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
      old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

      bundle_infos = Map.put(chunks.bundle_infos, signature, old_bundle_info)
      Cache.put_chunks(%{chunks | bundle_infos: bundle_infos})

      {[{path, mtime, size}], other_js_sources} =
        Enum.split_with(bundle_inputs.js_sources, fn {path, _mtime, _size} ->
          Path.basename(path) == "dropped_file_reader.mjs"
        end)

      js_sources = Enum.sort([{path, mtime, size + 1} | other_js_sources])
      Cache.put_bundle_inputs(%{bundle_inputs | js_sources: js_sources})

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      assert cache_state().chunks.bundle_infos[signature].digest == bundle_info.digest
      refute File.exists?(old_bundle_path)
    end

    test "rebuilds the file system's bundle when its file was edited", %{opts: opts} do
      run(opts)

      %{bundle_inputs: bundle_inputs, chunks: chunks} = cache_state()
      signature = MapSet.new([:file_system])
      bundle_info = chunks.bundle_infos[signature]

      # The edit is faked in the kept state: the file system's bundle is under another digest, and
      # the inputs it was built with hold another size of the file.
      old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
      old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

      bundle_infos = Map.put(chunks.bundle_infos, signature, old_bundle_info)
      Cache.put_chunks(%{chunks | bundle_infos: bundle_infos})

      {[{path, mtime, size}], other_js_sources} =
        Enum.split_with(bundle_inputs.js_sources, fn {path, _mtime, _size} ->
          Path.basename(path) == "file_system.mjs"
        end)

      js_sources = Enum.sort([{path, mtime, size + 1} | other_js_sources])
      Cache.put_bundle_inputs(%{bundle_inputs | js_sources: js_sources})

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      assert cache_state().chunks.bundle_infos[signature].digest == bundle_info.digest
      refute File.exists?(old_bundle_path)
    end

    test "rebuilds the regex compiler's bundle when one of its files was edited", %{opts: opts} do
      run(opts)

      %{bundle_inputs: bundle_inputs, chunks: chunks} = cache_state()
      signature = MapSet.new([:regex_compiler])
      bundle_info = chunks.bundle_infos[signature]

      # The edit is faked in the kept state: the compiler's bundle is under another digest, and the
      # inputs it was built with hold another size of the file.
      old_bundle_path = Path.join(opts[:static_dir], "chunk-OLDCHUNK.js")
      old_bundle_info = move_bundle_files(bundle_info, "OLDCHUNK", old_bundle_path)

      bundle_infos = Map.put(chunks.bundle_infos, signature, old_bundle_info)
      Cache.put_chunks(%{chunks | bundle_infos: bundle_infos})

      {[{path, mtime, size}], other_js_sources} =
        Enum.split_with(bundle_inputs.js_sources, fn {path, _mtime, _size} ->
          Path.basename(path) == "regex_parser.mjs"
        end)

      js_sources = Enum.sort([{path, mtime, size + 1} | other_js_sources])
      Cache.put_bundle_inputs(%{bundle_inputs | js_sources: js_sources})

      run(Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end))

      assert cache_state().chunks.bundle_infos[signature].digest == bundle_info.digest
      refute File.exists?(old_bundle_path)
    end

    test "the chunks are built with the first batch, after the runtime and the data model bundle",
         %{opts: opts} do
      start_cold(opts)
      {record_built, recorded_built} = record_calls()

      next_batch = fn remaining_pages, _links -> [Enum.min(remaining_pages)] end

      run(Keyword.merge(opts, bundles_built: record_built, next_batch: next_batch))

      assert [[:runtime, :data_model, :chunks, _first_page] | rest] = recorded_built.()
      refute Enum.any?(rest, &(:chunks in &1))
      refute Enum.any?(rest, &(:data_model in &1))
      test_chunk_bundles(opts)
    end

    test "the chunks are built alone when the first answer is to stop", %{opts: opts} do
      run(opts)

      fake_edit(@chunk_only_impl)
      Cache.put_pending_pages([Module1])

      {record_built, recorded_built} = record_calls()

      run(
        Keyword.merge(opts,
          bundles_built: record_built,
          next_batch: fn _remaining_pages, _links -> :stop end
        )
      )

      assert recorded_built.() == [[:chunks]]
      assert MapSet.member?(cache_state().pending_pages, Module1)
      test_chunk_bundles(opts)
    end

    test "a run that fails while bundling keeps the chunks it did not rebuild", %{opts: opts} do
      run(opts)

      chunks = cache_state().chunks
      [signature] = signatures_carrying(chunks, @chunk_only_impl)
      fake_edit(@chunk_only_impl)

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert cache_state().chunks.bundle_infos ==
               Map.update!(
                 chunks.bundle_infos,
                 signature,
                 &Map.merge(&1, %{file_scripts: [], outdated?: true})
               )

      assert cache_state().chunks.mfas_by_signature == chunks.mfas_by_signature

      assert count_built_bundles(fn -> run(opts) end) == 1
      assert cache_state().chunks == chunks
      test_chunk_bundles(opts)
    end

    test "a run into a fresh static dir rebuilds every bundle", %{opts: opts} do
      run(opts)

      fresh_static_dir = Path.join(@test_dir, "static_fresh")
      clean_dir(fresh_static_dir)
      fresh_static_dir_opts = Keyword.put(opts, :static_dir, fresh_static_dir)

      assert count_built_bundles(fn -> run(fresh_static_dir_opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      test_chunk_bundles(fresh_static_dir_opts)
      test_page_bundles(fresh_static_dir_opts)
      test_runtime_bundle(fresh_static_dir_opts)
    end

    test "a run with no changes does not look up the reached applications", %{opts: opts} do
      run(opts)

      mfa = {Compiler, :build_app_versions, 1}
      :erlang.trace_pattern(mfa, true, [:call_count])

      try do
        run(opts)

        assert :erlang.trace_info(mfa, :call_count) == {:call_count, 0}
      after
        :erlang.trace_pattern(mfa, false, [:call_count])
      end
    end

    test "a run whose walk builds a module looks up the reached applications", %{opts: opts} do
      run(opts)

      take_out_of_graph(Module2)
      fake_edit(Module1)

      assert count_calls({Compiler, :build_app_versions, 1}, fn -> run(opts) end) == 1
    end

    test "a run with an edit that builds no module looks up the reached applications", %{
      opts: opts
    } do
      run(opts)
      fake_edit(Module1)

      assert count_calls({Compiler, :build_app_versions, 1}, fn -> run(opts) end) == 1
    end

    test "the kept applications and their versions are the ones a full compile finds", %{
      opts: opts
    } do
      run(opts)
      run(opts)
      warm_apps = cache_state().apps
      warm_app_versions = cache_state().runtime.app_versions

      start_cold(opts)
      run_building(opts, [])

      assert warm_apps == cache_state().apps
      assert warm_app_versions == cache_state().runtime.app_versions
      assert warm_app_versions != []
    end

    test "a run with no changes does not analyse the runtime", %{opts: opts} do
      run(opts)

      assert count_calls({CallGraph, :runtime_analysis, 1}, fn -> run(opts) end) == 0
    end

    test "an edit of a module the graph does not hold does not analyse the runtime", %{
      opts: opts
    } do
      run(opts)

      fake_edit(@unreached_module)

      assert count_calls({CallGraph, :runtime_analysis, 1}, fn -> run(opts) end) == 0
    end

    test "an edit of a page analyses the runtime again", %{opts: opts} do
      run(opts)

      fake_edit(Module1)

      assert count_calls({CallGraph, :runtime_analysis, 1}, fn -> run(opts) end) == 1
    end

    test "the kept runtime MFAs and types are the ones a walk finds", %{opts: opts} do
      run(opts)
      run(opts)

      %{call_graph: kept_call_graph, module_infos: module_infos, runtime: runtime} = cache_state()

      module_info_plt = PLT.start(items: Map.to_list(module_infos))
      kept_call_graph_with_infos = %{kept_call_graph | module_info_plt: module_info_plt}

      # The runtime is listed on a copy of the graph without the manually ported MFAs.
      call_graph =
        kept_call_graph_with_infos
        |> CallGraph.clone()
        |> CallGraph.remove_manually_ported_mfas()

      runtime_analysis = CallGraph.runtime_analysis(call_graph)

      assert Map.take(runtime, Map.keys(runtime_analysis)) == runtime_analysis

      CallGraph.stop(call_graph)
      PLT.stop(module_info_plt)
    end

    test "a run with no changes copies no call graph", %{opts: opts} do
      run(opts)

      assert count_calls({CallGraph, :clone, 2}, fn -> run(opts) end) == 0
    end

    # The runtime's copy is what the data layer lists a page's reach on, and the edit moves no
    # page's reach.
    test "an edit of a module the graph does not hold copies no call graph", %{opts: opts} do
      run(opts)

      fake_edit(@unreached_module)

      assert count_calls({CallGraph, :clone, 2}, fn -> run(opts) end) == 0
    end

    test "a run that rebuilds a pending page copies the call graph once", %{opts: opts} do
      run(opts)

      pending_pages = put_pending_kept_pages(1)
      [page_module] = MapSet.to_list(pending_pages)

      {record_built, recorded_built} = record_calls()

      count =
        count_calls({CallGraph, :clone, 2}, fn ->
          run(Keyword.put(opts, :bundles_built, record_built))
        end)

      assert count == 1
      assert recorded_built.() == [[page_module]]
    end

    test "an edit of a page copies the call graph once", %{opts: opts} do
      run(opts)

      fake_edit(Module1)

      assert count_calls({CallGraph, :clone, 2}, fn -> run(opts) end) == 1
    end

    test "a run with no changes validates no template", %{opts: opts} do
      run(opts)

      assert count_validated_templates(fn -> run(opts) end) == 0
    end

    test "an edit of a module no template uses validates no template", %{opts: opts} do
      run(opts)

      refute Enum.any?(cache_state().template_modules, fn {_templatable, used_modules} ->
               MapSet.member?(used_modules, @unreached_module)
             end)

      fake_edit(@unreached_module)

      assert count_validated_templates(fn -> run(opts) end) == 0
    end

    test "an edit of a page validates the page and the templates that use it", %{opts: opts} do
      run(opts)

      num_users =
        Enum.count(cache_state().template_modules, fn {_templatable, used_modules} ->
          MapSet.member?(used_modules, Module1)
        end)

      fake_edit(Module1)

      assert count_validated_templates(fn -> run(opts) end) == 1 + num_users
    end

    test "an edit of a component validates it and the templates that use it", %{opts: opts} do
      run(opts)

      %{editable_modules: editable_modules, template_modules: template_modules} = cache_state()

      # A component some template uses, whose beam a save can rewrite.
      component_module =
        template_modules
        |> Enum.flat_map(fn {_templatable, used_modules} -> MapSet.to_list(used_modules) end)
        |> Enum.find(fn module ->
          Map.has_key?(template_modules, module) and MapSet.member?(editable_modules, module)
        end)

      num_users =
        Enum.count(template_modules, fn {_templatable, used_modules} ->
          MapSet.member?(used_modules, component_module)
        end)

      fake_edit(component_module)

      assert num_users > 0
      assert count_validated_templates(fn -> run(opts) end) == 1 + num_users
    end

    test "the kept template modules are the ones a full validation finds", %{opts: opts} do
      run(opts)
      fake_edit(Module1)
      run(opts)

      %{module_infos: module_infos, template_modules: template_modules} = cache_state()

      module_info_plt = PLT.start(items: Map.to_list(module_infos))

      # The components the run validated are the ones its options name.
      templatable_modules = Compiler.list_pages(module_info_plt) ++ opts[:component_modules]

      # The kept IR PLT holds no IR of a component no page reaches, so the full validation builds
      # its own.
      ir_plt = PLT.start()
      Compiler.build_missing_ir!(ir_plt, templatable_modules)

      assert template_modules == Compiler.validate_prop_usages(templatable_modules, ir_plt)

      PLT.stop(ir_plt)
      PLT.stop(module_info_plt)
    end

    test "the kept template refs are the ones a full summary finds", %{opts: opts} do
      run(opts)
      fake_edit(Module1)
      run(opts)

      %{module_infos: module_infos, template_refs: template_refs} = cache_state()

      module_info_plt = PLT.start(items: Map.to_list(module_infos))

      # The components the build accepts, the ones its options name.
      templatable_modules = Compiler.list_pages(module_info_plt) ++ opts[:component_modules]

      # The kept IR PLT holds no IR of a component no page reaches, so the full summary builds its
      # own.
      ir_plt = PLT.start()
      Compiler.build_missing_ir!(ir_plt, templatable_modules)

      assert template_refs == Compiler.list_template_refs_by_module(templatable_modules, ir_plt)

      PLT.stop(ir_plt)
      PLT.stop(module_info_plt)
    end

    test "an edit of a page summarizes the refs of the templates it validates", %{opts: opts} do
      run(opts)
      fake_edit(Module1)

      {summarized_count, validated_count} =
        count_template_summaries(fn -> count_validated_templates(fn -> run(opts) end) end)

      assert validated_count > 0
      assert summarized_count == validated_count
    end

    test "a run that validates no template still checks the kept refs", %{opts: opts} do
      run(opts)

      clash = {:seq, [{:ref, :clash, 0}, {:ref, :clash, 0}]}

      # No template renders it, so its own render is the only one the clash fails.
      cache_state().template_refs
      |> Map.put(@unrendered_component, clash)
      |> Cache.put_template_refs()

      fake_edit(@unreached_module)

      expected_msg =
        "the ref :clash would name two elements in a render of Hologram.Test.Fixtures.Compiler.Module47, " <>
          "both in the template of Hologram.Test.Fixtures.Compiler.Module47 - " <>
          "an atom ref names one element, so give each element a ref of its own, like {:clash, item.id} for the items of a loop"

      assert count_validated_templates(fn ->
               assert_error Hologram.CompileError, expected_msg, fn -> run(opts) end
             end) == 0
    end

    test "a ref the edited component's new summary declares is checked with the page that renders it",
         %{opts: opts} do
      run(opts)

      # The page keeps a summary that renders the component twice, and the component's own is
      # dropped, so only the summary its edit builds from its IR can supply the clashing ref.
      cache_state().template_refs
      |> Map.put(Module1, {:seq, [{:component, @ref_component}, {:component, @ref_component}]})
      |> Map.delete(@ref_component)
      |> Cache.put_template_refs()

      fake_edit(@ref_component)

      expected_msg =
        "the ref :label would name two elements in the page #{inspect(Module1)} with its layout " <>
          "#{inspect(Module1.__layout_module__())}, " <>
          "both in the template of Hologram.Test.Fixtures.Compiler.Module41 (rendered from #{inspect(Module1)}) - " <>
          "an atom ref names one element, so give each element a ref of its own, like {:label, item.id} for the items of a loop"

      assert_error Hologram.CompileError, expected_msg, fn -> run(opts) end
    end

    test "a compile state without template refs summarizes every template", %{opts: opts} do
      run(opts)

      num_templatables = map_size(cache_state().template_modules)

      Cache.put_template_refs(nil)
      fake_edit(@unreached_module)

      {summarized_count, _result} = count_template_summaries(fn -> run(opts) end)

      assert summarized_count == num_templatables
      assert map_size(cache_state().template_refs) == num_templatables
    end

    test "keeps no IR of a component no page reaches", %{opts: opts} do
      run(opts)

      %{ir_plt: ir_plt, pages_plt: pages_plt, runtime: runtime, module_infos: module_infos} =
        cache_state()

      module_info_plt = PLT.start(items: Map.to_list(module_infos))
      components = Compiler.list_components(module_info_plt)
      PLT.stop(module_info_plt)

      reached_modules =
        pages_plt
        |> PLT.get_all()
        |> Enum.reduce(MapSet.new(), fn {_page_module, page_state}, acc ->
          MapSet.union(acc, page_state.modules)
        end)
        |> MapSet.union(MapSet.new(runtime.mfas, fn {module, _function, _arity} -> module end))

      unreached_components = Enum.reject(components, &MapSet.member?(reached_modules, &1))
      # The test build compiles every fixture component, and most are rendered by no page.
      assert unreached_components != []
      refute Enum.any?(unreached_components, &PLT.member?(ir_plt, &1))
    end

    test "an edit of a component a page reaches keeps its IR", %{opts: opts} do
      run(opts)

      %{editable_modules: editable_modules, pages_plt: pages_plt, module_infos: module_infos} =
        cache_state()

      component_module =
        pages_plt
        |> PLT.get_all()
        |> Enum.flat_map(fn {_page_module, page_state} -> MapSet.to_list(page_state.modules) end)
        |> Enum.find(fn module ->
          MapSet.member?(editable_modules, module) and
            match?(%{component?: true}, module_infos[module])
        end)

      fake_edit(component_module)
      run(opts)

      assert PLT.member?(cache_state().ir_plt, component_module)
    end

    test "a kept page state holds no MFA list", %{opts: opts} do
      run_rebuilding(opts, [Module1])

      %{page_mfas_plt: page_mfas_plt, pages_plt: pages_plt} = cache_state()
      page_states = PLT.get_all(pages_plt)

      assert map_size(page_states) > 0

      Enum.each(page_states, fn {_page_module, page_state} ->
        assert Enum.sort(Map.keys(page_state)) == [
                 :bundle_info,
                 :chunk_types,
                 :component_modules,
                 :lists_atoms?,
                 :looks_up_atoms?,
                 :modules,
                 :shared_bundle_infos
               ]
      end)

      assert {:ok, [_mfa | _rest]} = PLT.get(page_mfas_plt, Module1)
    end

    test "only a page that uses code loading has any code for it", %{opts: opts} do
      run(opts)

      chunk_infos = cache_state().chunks.bundle_infos
      code_loader_info = chunk_infos[MapSet.new([:code_loader])]
      code_table_info = chunk_infos[MapSet.new([:code_table])]

      assert File.read!(code_loader_info.static_bundle_path) =~ "pending_on_load"
      assert File.read!(code_table_info.static_bundle_path) =~ "preLoadedNames"
      assert page_bundle_js(@page_deleting_module) =~ ".codeTable"

      other_page_infos =
        for {page, %{bundle_info: info}} <- PLT.get_all(cache_state().pages_plt),
            page != @page_deleting_module,
            do: info

      other_chunk_infos = for {_signature, info} <- chunk_infos, info != code_table_info, do: info

      # GenServer and Ecto call code:is_loaded/1 when they report an error, and it reads the table only
      # on a page that has it.
      for info <- [cache_state().runtime.bundle_info] ++ other_page_infos ++ other_chunk_infos do
        js = File.read!(info.static_bundle_path)

        refute js =~ ~r/preLoadedNames|stickyNames/
        refute js =~ ~s/"code_server","call"/
      end

      # The page that only deletes a module has no code of the loader either.
      for {_page, %{bundle_info: info}} <- PLT.get_all(cache_state().pages_plt) do
        refute File.read!(info.static_bundle_path) =~ ".codeLoader"
      end

      refute File.read!(cache_state().runtime.bundle_info.static_bundle_path) =~
               ~r/\.codeLoader|\.codeTable|code_server/

      # The runtime's atoms are listed in a chunk, for the pages that look up atoms.
      runtime_atoms_info = chunk_infos[MapSet.new([:runtime_atoms])]

      for info <- [cache_state().runtime.bundle_info, runtime_atoms_info] do
        refute File.read!(info.static_bundle_path) =~
                 ~r/beamfile|check_old_code|check_process_code|delete_module|finish_loading|module_loaded|on_load|prepare_loading|purge/
      end

      # The code table keeps the name of this atom in a constant, so that the list leaves it out.
      refute File.read!(runtime_atoms_info.static_bundle_path) =~ ~s/"preloaded"/

      registry_items = load_chunk_registry_items(opts)

      keys_with = fn info ->
        keys =
          for {key, digests} <- registry_items,
              key not in [
                :build_digest,
                :chunks_digest,
                :ported_functions,
                :ported_functions_digest
              ],
              info.digest in digests,
              do: key

        Enum.sort(keys)
      end

      assert keys_with.(code_table_info) == [{:page, @page_deleting_module}, {:type, :code_table}]
      assert keys_with.(code_loader_info) == [{:type, :code_loader}]
    end

    test "only a page that looks up atoms lists them, without the runtime's", %{opts: opts} do
      run(opts)

      assert %{lists_atoms?: true, looks_up_atoms?: true} = page_state(@page_looking_up_atoms)
      assert %{lists_atoms?: false, looks_up_atoms?: false} = page_state(Module1)

      assert page_bundle_js(@page_looking_up_atoms) =~ "registerAtoms("
      refute page_bundle_js(@page_looking_up_atoms) =~ @runtime_atom_listed
      refute page_bundle_js(Module1) =~ "registerAtoms("
    end

    test "only a page that looks up atoms loads the chunk with the runtime's atoms", %{opts: opts} do
      run(opts)

      assert runtime_atoms_js() =~ @runtime_atom_listed
      assert runtime_atoms_js() =~ ~r/registerAtoms\(.*function_clause/

      items = load_chunk_registry_items(opts)

      assert [digest] = items[{:type, :runtime_atoms}]

      keys_with_it =
        for {key, digests} <- items,
            key not in [
              :build_digest,
              :chunks_digest,
              :ported_functions,
              :ported_functions_digest
            ],
            digest in digests,
            do: key

      assert Enum.sort(keys_with_it) == [
               {:page, @page_looking_up_atoms},
               {:type, :runtime_atoms}
             ]
    end

    test "the chunk with the runtime's atoms rebuilt while the runtime is kept registers them", %{
      opts: opts
    } do
      run(opts)

      Cache.put_runtime(%{cache_state().runtime | body_atoms: ["kept_runtime_atom"]})
      File.rm!(runtime_atoms_path())

      assert run_recording_built(opts) == [:chunks]
      assert runtime_atoms_js() =~ ~r/registerAtoms\(.*kept_runtime_atom/
    end

    test "only the chunk with the runtime's atoms is rebuilt with the runtime when they changed",
         %{
           opts: opts
         } do
      run(opts)

      js = runtime_atoms_js()
      other_bundle_infos = Map.delete(cache_state().chunks.bundle_infos, @runtime_atoms_signature)

      # The runtime is rebuilt with the atoms it had, so the chunk is kept.
      File.rm!(cache_state().runtime.bundle_info.static_bundle_path)
      assert run_recording_built(opts) == [:runtime]

      # As if the runtime on disk had been built with other atoms.
      Cache.put_runtime(%{cache_state().runtime | body_atoms: ["old_runtime_atom"]})
      File.rm!(cache_state().runtime.bundle_info.static_bundle_path)
      File.write!(runtime_atoms_path(), "stale")

      assert run_recording_built(opts) == [:runtime, :chunks]
      assert runtime_atoms_js() == js

      assert Map.delete(cache_state().chunks.bundle_infos, @runtime_atoms_signature) ==
               other_bundle_infos
    end

    test "every page lists its atoms once the runtime looks up atoms", %{opts: opts} do
      run(opts)

      refute File.read!(cache_state().runtime.bundle_info.static_bundle_path) =~
               @error_bundle_atom

      runtime_mfa =
        Enum.find(cache_state().runtime.mfas, fn {module, _function, _arity} ->
          Reflection.alias?(module)
        end)

      CallGraph.add_edge(cache_state().call_graph, runtime_mfa, {:erlang, :_existing_atom, 1})
      fake_edit(Module7)

      built = run_recording_built(opts)

      assert {:erlang, :_existing_atom, 1} in cache_state().runtime.mfas
      assert [:runtime, :chunks | built_pages] = built
      assert Enum.sort(built_pages) == Enum.sort(list_test_pages())
      assert page_state(Module1).lists_atoms?
      refute page_state(Module1).looks_up_atoms?

      # The runtime lists its atoms itself, so there is no chunk of them, and no page needs it. The
      # one there was is removed, which is why the chunks are reported.
      refute Map.has_key?(cache_state().chunks.mfas_by_signature, @runtime_atoms_signature)
      refute Map.has_key?(cache_state().chunks.bundle_infos, @runtime_atoms_signature)

      registry_items = load_chunk_registry_items(opts)
      refute Map.has_key?(registry_items, {:type, :runtime_atoms})

      refute page_state(@page_looking_up_atoms).looks_up_atoms?
      refute :runtime_atoms in page_state(@page_looking_up_atoms).chunk_types

      runtime_js = File.read!(cache_state().runtime.bundle_info.static_bundle_path)
      assert runtime_js =~ @runtime_atom_listed

      # The atoms of the error bundle are there before that bundle is.
      assert runtime_js =~ ~r/registerAtoms\(\[[^\]]*"#{@error_bundle_atom}"/

      assert page_bundle_js(Module1) =~ "registerAtoms("
      refute page_bundle_js(Module1) =~ @runtime_atom_listed
      refute page_bundle_js(@page_looking_up_atoms) =~ @runtime_atom_listed
    end

    test "every page lists its atoms once a chunk looks up atoms", %{opts: opts} do
      run(opts)

      CallGraph.add_edge(
        cache_state().call_graph,
        {@chunk_only_impl, :to_string, 1},
        {:erlang, :_existing_atom, 1}
      )

      fake_edit(Module7)

      built = run_recording_built(opts)

      assert Enum.any?(cache_state().chunks.mfas_by_signature, fn {_signature, mfas} ->
               {:erlang, :_existing_atom, 1} in mfas
             end)

      refute :runtime in built
      assert Enum.all?(list_test_pages(), &(&1 in [@page_looking_up_atoms | built]))
      assert page_state(Module1).lists_atoms?

      # The chunk and the page list only their own atoms. The types of the chunk need the one with the
      # runtime's.
      assert File.read!(chunk_only_impl_path()) =~ "registerAtoms("
      refute File.read!(chunk_only_impl_path()) =~ @runtime_atom_listed
      assert page_bundle_js(Module1) =~ "registerAtoms("
      refute page_bundle_js(Module1) =~ @runtime_atom_listed

      items = load_chunk_registry_items(opts)
      assert [digest] = items[{:type, :runtime_atoms}]

      keys_needing_it =
        for {{kind, type} = key, digests} <- items,
            kind != :page,
            type != :runtime_atoms,
            digest in digests,
            do: if(kind == :type, do: type, else: key)

      assert @chunk_only_type in keys_needing_it

      assert Enum.sort(keys_needing_it) ==
               Compiler.list_atom_lookup_types(cache_state().chunks.mfas_by_signature)
    end

    test "a chunk that looks up atoms is kept when the runtime's atoms changed", %{opts: opts} do
      run(opts)

      CallGraph.add_edge(
        cache_state().call_graph,
        {@chunk_only_impl, :to_string, 1},
        {:erlang, :_existing_atom, 1}
      )

      fake_edit(Module7)
      run(opts)

      path = chunk_only_impl_path()
      stamp = file_stamp(path)

      Cache.put_runtime(%{cache_state().runtime | body_atoms: ["old_runtime_atom"]})
      File.rm!(cache_state().runtime.bundle_info.static_bundle_path)

      assert run_recording_built(opts) == [:runtime, :chunks]
      assert chunk_only_impl_path() == path
      assert file_stamp(path) == stamp
    end

    test "a run with no changes copies no module info", %{opts: opts} do
      run(opts)

      # The chunk registry PLT and the page digest PLT are copied, each for its dump, and the Erlang
      # info PLT three times, to compare its digests, to record them and to list the functions that
      # can pause.
      assert count_calls({PLT, :get_all, 1}, fn -> run(opts) end) == 5
    end

    # The IR prune reads the IR PLT's keys and forget_removed_pages/2 the page states'.
    test "a run with no changes reads the keys of two PLTs", %{opts: opts} do
      run(opts)

      assert count_calls({PLT, :keys, 1}, fn -> run(opts) end) == 2
    end

    test "a run with no changes writes neither the call graph nor the module infos", %{
      opts: opts
    } do
      run(opts)

      module_info_dump_path =
        Path.join(opts[:build_dir], Reflection.module_info_plt_dump_file_name())

      stat_before = File.stat!(module_info_dump_path, time: :posix)

      assert count_dumps(fn -> run(opts) end) == [0, 0]

      stat_after = File.stat!(module_info_dump_path, time: :posix)
      assert {stat_after.mtime, stat_after.size} == {stat_before.mtime, stat_before.size}
    end

    test "an edit of a module no page reaches writes the module infos only", %{opts: opts} do
      run(opts)

      fake_edit(@unreached_module)

      assert count_dumps(fn -> run(opts) end) == [0, 1]
    end

    test "an edit of a page writes the call graph and the module infos", %{opts: opts} do
      run(opts)

      fake_edit(Module1)

      assert count_dumps(fn -> run(opts) end) == [1, 1]
    end

    test "a run with no changes writes both dumps when the module info dump was rewritten", %{
      opts: opts
    } do
      run(opts)

      module_info_dump_path =
        Path.join(opts[:build_dir], Reflection.module_info_plt_dump_file_name())

      %File.Stat{mtime: mtime} = File.stat!(module_info_dump_path, time: :posix)
      File.touch!(module_info_dump_path, mtime - 10)

      assert count_dumps(fn -> run(opts) end) == [1, 1]
    end

    test "a run with no changes writes both dumps when another VM rewrote the module info dump in the same second",
         %{opts: opts} do
      run(opts)

      rewrite_module_info_dump(opts, & &1, 0)

      assert count_dumps(fn -> run(opts) end) == [1, 1]
    end

    test "a run with no changes writes the call graph dump again when it is gone", %{opts: opts} do
      run(opts)

      call_graph_dump_path = Path.join(opts[:build_dir], Reflection.call_graph_dump_file_name())
      File.rm!(call_graph_dump_path)

      assert count_dumps(fn -> run(opts) end) == [1, 0]
      assert File.exists?(call_graph_dump_path)
    end

    test "a run after a reset starts from the build dir", %{opts: opts} do
      run(opts)
      Cache.reset()
      fake_recompile()

      mfa = {CallGraph, :load, 2}
      :erlang.trace_pattern(mfa, true, [:call_count])

      try do
        run(opts)

        assert :erlang.trace_info(mfa, :call_count) == {:call_count, 1}
      after
        :erlang.trace_pattern(mfa, false, [:call_count])
      end

      %{call_graph: call_graph, module_infos: module_infos, pages_plt: pages_plt} = cache_state()

      # The page's state comes from the compile state dump.
      assert {:ok, %{bundle_info: %{}, modules: %MapSet{}}} = PLT.get(pages_plt, Module1)
      assert CallGraph.has_vertex?(call_graph, Module2)
      assert module_infos == load_module_info_items(opts)
    end

    test "reuses the kept module infos against the time the kept compile wrote", %{opts: opts} do
      run(opts)

      %{editable_modules: editable_modules, module_infos: module_infos} = cache_state()

      # A consolidated protocol, whose beam a new implementation rewrites without a compile, so the
      # compiler reports nothing and the beam is checked against its entry.
      protocol_info = module_infos[Enumerable]

      # The state of a compile that dumped in the same second as the beam was last written: its
      # entry cannot be reused, since a beam rewritten during that second matches on mtime and size
      # and still differs. A dump time read from disk can belong to a later compile by another VM,
      # which would make the guard trust the entry below and miss the edit it carries.
      put_kept_module_infos(
        %{module_infos | Enumerable => %{protocol_info | digest: "stale"}},
        protocol_info.mtime,
        editable_modules
      )

      dump_path = Path.join(opts[:build_dir], Reflection.module_info_plt_dump_file_name())
      File.touch!(dump_path, protocol_info.mtime + 100)

      run(opts)

      assert is_integer(cache_state().module_infos[Enumerable].digest)
    end

    test "a run that fails leaves the next one cold", %{opts: opts} do
      run(opts)

      # A directory where the call graph dump goes: the run patches the kept IR PLT and call graph
      # in place and only then raises, which is the shape of a compile that dies after changing
      # what the cache keeps. The page is edited, since a run that changes nothing writes no dump.
      # The dump is written to a file next to it and renamed over it, and the rename onto the
      # directory fails.
      blocked_dump_path = Path.join(opts[:build_dir], Reflection.call_graph_dump_file_name())
      File.rm!(blocked_dump_path)
      File.mkdir!(blocked_dump_path)
      on_exit(fn -> File.rmdir(blocked_dump_path) end)
      fake_edit(Module1)

      assert_raise File.RenameError, fn -> run(opts) end
      assert cache_state().module_infos == nil
      refute File.exists?(@compile_inputs_path)

      File.rmdir!(blocked_dump_path)

      run(opts)

      assert cache_state().module_infos == load_module_info_items(opts)
      test_call_graph(opts)
    end

    test "a run that fails while bundling leaves the next one warm, with its pages pending", %{
      opts: opts
    } do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos,
        pages_plt: pages_plt
      } = cache_state()

      pages_reaching_module_2 =
        pages_plt
        |> PLT.get_all()
        |> Enum.filter(fn {_page_module, page_state} ->
          MapSet.member?(page_state.modules, Module2)
        end)
        |> MapSet.new(fn {page_module, _page_state} -> page_module end)

      report_compiled(Module2)
      edited_info = %{module_infos[Module2] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | Module2 => edited_info},
        dumped_at,
        editable_modules
      )

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert cache_state().module_infos == load_module_info_items(opts)
      assert cache_state().pending_pages == pages_reaching_module_2

      assert count_built_bundles(fn -> run(opts) end) == MapSet.size(pages_reaching_module_2)

      assert MapSet.size(pages_reaching_module_2) > 0
      assert cache_state().pending_pages == MapSet.new()
      test_page_bundles(opts)
    end

    test "a run that fails while bundling leaves the next one rebuilding the runtime", %{
      opts: opts
    } do
      run(opts)

      %{
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        module_infos: module_infos,
        runtime: runtime
      } = cache_state()

      # Only a beam a save can rewrite is rechecked, so the fake edit must be of such a module.
      runtime_module =
        Enum.find_value(runtime.mfas, fn {module, _function, _arity} ->
          if MapSet.member?(editable_modules, module) and Map.has_key?(module_infos, module),
            do: module
        end)

      report_compiled(runtime_module)
      edited_info = %{module_infos[runtime_module] | digest: "edited"}

      put_kept_module_infos(
        %{module_infos | runtime_module => edited_info},
        dumped_at,
        editable_modules
      )

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      mfa = {Compiler, :create_runtime_entry_file, 5}
      :erlang.trace_pattern(mfa, true, [:call_count])

      try do
        run(opts)

        assert :erlang.trace_info(mfa, :call_count) == {:call_count, 1}
      after
        :erlang.trace_pattern(mfa, false, [:call_count])
      end

      assert cache_state().runtime.mfas == runtime.mfas
      test_runtime_bundle(opts)
    end

    # The failed run forgets which JS imports the runtime registers, and the pages and the chunks leave
    # those out.
    test "a run that fails while bundling the runtime leaves the next one rebuilding every bundle",
         %{opts: opts} do
      run(opts)

      fake_edit(find_editable_runtime_module())

      missing_esbuild_path = Path.join(opts[:build_dir], "missing_esbuild")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, missing_esbuild_path)

      assert_raise RuntimeError, ~r/executable not found/, fn -> run(failing_opts) end

      assert cache_state().runtime == nil
      assert MapSet.size(cache_state().pending_pages) < @num_pages

      assert count_built_bundles(fn -> run(opts) end) ==
               @num_pages + 2 + num_chunk_bundles()

      test_chunk_bundles(opts)
      test_page_bundles(opts)
      test_runtime_bundle(opts)
    end

    test "a run whose build dir has no call graph dump rebuilds the graph", %{opts: opts} do
      run(opts)

      opts[:build_dir]
      |> Path.join(Reflection.call_graph_dump_file_name())
      |> File.rm!()

      Cache.reset()
      fake_recompile()

      run(opts)

      test_call_graph(opts)
    end

    test "a run whose build dir holds a call graph dump of another version rebuilds the graph", %{
      opts: opts
    } do
      run(opts)

      # A dump as a Hologram from before the dump version wrote it: the bare graph.
      opts[:build_dir]
      |> Path.join(Reflection.call_graph_dump_file_name())
      |> File.write!(SerializationUtils.serialize(Digraph.new()))

      Cache.reset()
      fake_recompile()

      run(opts)

      test_call_graph(opts)
      test_page_bundles(opts)
    end

    test "a compile that fails on the data model leaves the kept state as it found it", %{
      opts: opts
    } do
      run(opts)
      fake_edit(Module1)

      state_before = cache_state()

      assert_error RuntimeError, "hook failed", fn ->
        run(Keyword.put(opts, :data_model_ready, &raise_hook_failed/2))
      end

      state_after = cache_state()

      assert state_after.dumped_at == state_before.dumped_at
      assert state_after.editable_modules == state_before.editable_modules
      assert state_after.module_infos == state_before.module_infos
    end

    test "a compile whose data model step exits leaves the kept state as it found it", %{
      opts: opts
    } do
      run(opts)
      fake_edit(Module1)

      state_before = cache_state()
      data_model_ready = fn _entity_types, _role_modules -> exit(:hook_failed) end

      assert catch_exit(run(Keyword.put(opts, :data_model_ready, data_model_ready))) ==
               :hook_failed

      assert cache_state().module_infos == state_before.module_infos
    end

    test "the compile after one that failed on the data model finds the same edit, in the kept state",
         %{opts: opts} do
      run(opts)
      fake_edit(Module1)

      assert_error RuntimeError, "hook failed", fn ->
        run(Keyword.put(opts, :data_model_ready, &raise_hook_failed/2))
      end

      {record_remaining, recorded_remaining} = record_calls()

      next_batch = fn remaining_pages, _links ->
        record_remaining.(remaining_pages)
        MapSet.to_list(remaining_pages)
      end

      # Only a compile that starts from the kept state brings the module infos in line in place.
      assert count_calls({Compiler, :patch_module_info_plt!, 5}, fn ->
               run(Keyword.put(opts, :next_batch, next_batch))
             end) == 1

      assert [remaining_pages] = recorded_remaining.()
      assert MapSet.member?(remaining_pages, Module1)
    end

    test "a compile that fails on the data model leaves the model cache filled", %{opts: opts} do
      on_exit(fn ->
        RoleGrant.reset_resolution_cache()
        Model.reset_caches()
        Policy.reset_model_facts_cache()
        Edges.reset_index_cache()
      end)

      run(opts)
      Model.reset_caches()

      assert_error RuntimeError, "hook failed", fn ->
        run(Keyword.put(opts, :data_model_ready, &raise_hook_failed/2))
      end

      module_info_items =
        opts
        |> load_module_info_items()
        |> Map.to_list()

      module_info_plt = PLT.start(items: module_info_items)

      assert :persistent_term.get({Model, :facts}, nil) == %{
               entity_types: Reflection.list_entities(module_info_plt),
               roles: Reflection.list_roles(module_info_plt),
               user_entity: Reflection.user_entity(module_info_plt)
             }
    end

    test "a first compile in a VM that fails on the data model leaves nothing kept", %{opts: opts} do
      assert_error RuntimeError, "hook failed", fn ->
        run(Keyword.put(opts, :data_model_ready, &raise_hook_failed/2))
      end

      assert cache_state().editable_modules == nil
    end
  end

  describe "Erlang modules changed between compiles" do
    setup %{opts: opts} do
      on_exit(&Cache.reset/0)
      run(opts)

      erlang_dir = Path.join(@test_dir, "erlang_ebin")
      clean_dir(erlang_dir)

      path = String.to_charlist(erlang_dir)
      true = :code.add_patha(path)
      on_exit(fn -> :code.del_path(path) end)

      :ok
    end

    test "rebuilds the pages reaching an added, edited, removed and returned module", %{
      opts: opts
    } do
      vertex = {@erlang_module, :run, 1}
      call_missing_erlang_module({Module1, :template, 0})
      num_pages = count_pages_reaching(Module1)

      assert num_pages < @num_pages

      write_erlang_beam("run(X) -> lists:reverse(X).")
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert erlang_module_callees() == [{:lists, :reverse, 1}]
      assert count_pages_reaching(@erlang_module) == num_pages

      write_erlang_beam("run(X) -> erlang:hd(X).")
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert erlang_module_callees() == [{:erlang, :hd, 1}]

      File.rm!(erlang_beam_path())
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert erlang_module_callees() == []
      assert CallGraph.has_edge?(cache_state().call_graph, {Module1, :template, 0}, vertex)

      write_erlang_beam("run(X) -> lists:reverse(X).")
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert erlang_module_callees() == [{:lists, :reverse, 1}]
      assert CallGraph.has_edge?(cache_state().call_graph, {Module1, :template, 0}, vertex)
    end

    # Only a struct type named without the Elixir prefix has its __struct__/0 in a page's bundle. Any
    # other one has it in a chunk or the runtime.
    test "rebuilds a page when the field order alone of a struct type it defines changed", %{
      opts: opts
    } do
      call_missing_erlang_module({Module1, :template, 0})

      run_with_fields = fn fields ->
        source = """
        defmodule #{inspect(@erlang_module)} do
          defstruct #{inspect(fields)}

          def run(_arg), do: __struct__()
        end
        """

        binary = compile_module(source)

        # Compiling loads the module, which the compile finds by its BEAM file instead.
        :code.purge(@erlang_module)
        :code.delete(@erlang_module)

        File.write!(erlang_beam_path(), binary)
        run(opts)

        assert {@erlang_module, :__struct__, 0} in PLT.get!(cache_state().page_mfas_plt, Module1)

        page_bundle_js(Module1)
      end

      registration = &~s/registerStructFields({":#{@erlang_module}":#{&1}})/

      assert run_with_fields.([:my_field, :a]) =~ registration.(~s/["my_field","a"]/)
      assert run_with_fields.([:a, :my_field]) =~ registration.(~s/["a","my_field"]/)
    end

    test "rebuilds the pages reaching a module when an entity type it names gets another default",
         %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})

      # The type's own code changes too, so the page that names it is rebuilt, and the chunk with its
      # Inspect implementation.
      num_pages = count_pages_reaching(Module1) + count_pages_reaching(Module12)
      num_chunks = 1

      write_struct_builder_beam(Module12)
      run(opts)

      redefine_token_default("other-default")

      assert count_built_bundles(fn -> run(opts) end) == num_pages + num_chunks
    end

    test "a new VM rebuilds the pages reaching a module when an entity type it names gets another default",
         %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})

      # The type's own code changes too, as in the test above.
      num_pages = count_pages_reaching(Module1) + count_pages_reaching(Module12)
      num_chunks = 1

      write_struct_builder_beam(Module12)
      run(opts)

      Cache.reset()
      redefine_token_default("other-default")

      assert count_built_bundles(fn -> assert run(opts) == :ok end) == num_pages + num_chunks
    end

    test "builds the info of the edited module only", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> lists:reverse(X).")
      run(opts)

      erlang_info_plt = cache_state().call_graph.erlang_info_plt
      digest = PLT.get!(erlang_info_plt, @erlang_module).digest

      write_erlang_beam("run(X) -> erlang:hd(X).")
      Code.ensure_loaded!(CompiledErlang)

      assert count_calls({CompiledErlang, :info, 3}, fn -> run(opts) end) == 1

      # The one info built was the edited module's.
      new_erlang_info_plt = cache_state().call_graph.erlang_info_plt
      assert PLT.get!(new_erlang_info_plt, @erlang_module).digest != digest
    end

    test "searches a module for the types it names only when its info is built", %{opts: opts} do
      list_named_types = {ServerOnlyDefaults, :list_named_types, 1}

      # Each of them searches the module's debug info.
      searches = [list_named_types, {ServerOnlyDefaults, :list_hidden, 1}]

      Code.ensure_loaded!(ServerOnlyDefaults)

      assert count_calls(searches, fn -> assert run(opts) == :ok end) == 0

      Cache.reset()
      assert count_calls(searches, fn -> assert run(opts) == :noop end) == 0

      # A new VM that compiles takes the types from the call graph dump.
      Cache.reset()
      fake_recompile()
      assert count_calls(searches, fn -> assert run(opts) == :ok end) == 0

      fake_erlang_edit(cache_state().call_graph, :lists)
      assert count_calls(list_named_types, fn -> assert run(opts) == :ok end) > 0
    end

    test "puts the compiled functions of a module in the pages that reach it", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> helper(X).\nhelper(X) -> {X, 1}.")
      run(opts)

      pages = PLT.get_all(cache_state().pages_plt)

      reaching_pages =
        for {page_module, page_state} <- pages,
            MapSet.member?(page_state.modules, @erlang_module),
            do: page_module

      assert reaching_pages != []
      assert length(reaching_pages) < @num_pages

      for function <- ["run", "helper"] do
        defining_pages =
          for {page_module, _page_state} <- pages,
              js = page_bundle_js(page_module),
              defined_in_minified?(js, "defineErlangFunction", @erlang_module, function, 1),
              do: page_module

        assert Enum.sort(defining_pages) == Enum.sort(reaching_pages)
      end
    end

    test "compiles a function with a loop as pausable", %{opts: opts} do
      run_building(opts, [Module1])

      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run([_ | T]) -> run(T);\nrun(X) -> X.")
      run_building(opts, [Module1])

      assert pausable?(@erlang_module)
    end

    test "compiles a function again when an edit of the one it calls makes it pausable or plain",
         %{opts: opts} do
      run(opts)
      call_missing_erlang_module({Module1, :template, 0})
      num_pages = count_pages_reaching(Module1)

      write_erlang_beam("run(X) -> {#{@called_erlang_module}:run(X)}.")
      write_erlang_beam(@called_erlang_module, "run(X) -> {X}.")
      run(opts)
      refute pausable?(@erlang_module)

      write_erlang_beam(@called_erlang_module, "run([_ | T]) -> run(T);\nrun(X) -> X.")
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert pausable?(@erlang_module)

      write_erlang_beam(@called_erlang_module, "run(X) -> {X}.")
      assert count_built_bundles(fn -> run(opts) end) == num_pages
      refute pausable?(@erlang_module)
    end

    test "builds the Elixir module an edited module starts calling", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      refute @unreached_module in CallGraph.modules(cache_state().call_graph)

      write_erlang_beam("run(_X) -> '#{@unreached_module}':my_fun_1().")
      run(opts)

      %{call_graph: call_graph, ir_plt: ir_plt} = cache_state()

      assert erlang_module_callees() == [{@unreached_module, :my_fun_1, 0}]
      assert @unreached_module in CallGraph.modules(call_graph)
      assert PLT.member?(ir_plt, @unreached_module)
    end

    test "a run after one that saw the edit builds nothing and does not walk the graph", %{
      opts: opts
    } do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> lists:reverse(X).")
      run(opts)

      mfa = {CallGraph, :build_reach, 2}

      assert count_calls(mfa, fn ->
               assert count_built_bundles(fn ->
                        assert count_dumps(fn -> run(opts) end) == [0, 0]
                      end) == 0
             end) == 0
    end

    test "rebundles the runtime when it carries the module", %{opts: opts} do
      runtime_mfas = cache_state().runtime.mfas
      assert Enum.any?(runtime_mfas, &match?({:lists, _function, _arity}, &1))

      fake_erlang_edit(cache_state().call_graph, :lists)

      assert count_calls({Compiler, :create_runtime_entry_file, 5}, fn ->
               run_building(opts, [])
             end) == 1

      # The edges that aren't built from the module's info are put back too.
      assert cache_state().runtime.mfas == runtime_mfas
      test_runtime_bundle(opts)
    end

    test "lists what an edited module calls among the runtime's functions", %{opts: opts} do
      call_missing_erlang_module({Enum, :to_list, 1})

      write_erlang_beam("run(X) -> helper(X).\nhelper(X) -> {X, node()}.")
      run(opts)
      assert {@erlang_module, :helper, 1} in cache_state().runtime.mfas

      write_erlang_beam("run(X) -> {X}.")
      run(opts)
      assert {@erlang_module, :run, 1} in cache_state().runtime.mfas
      refute {@erlang_module, :helper, 1} in cache_state().runtime.mfas
    end

    test "rebundles only the chunks that carry the module", %{opts: opts} do
      call_missing_erlang_module({@chunk_only_impl, :to_string, 1})
      write_erlang_beam("run(X) -> lists:reverse(X).")
      run(opts)

      chunks = cache_state().chunks
      carrying = signatures_carrying(chunks, @erlang_module)

      assert carrying != []
      assert length(carrying) < map_size(chunks.bundle_infos)

      write_erlang_beam("run(X) -> {lists:reverse(X)}.")
      assert count_built_bundles(fn -> run(opts) end) == length(carrying)
    end

    test "names the application an edited module starts calling", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      run(opts)
      refute :tools in cache_state().apps

      :ok = Application.ensure_loaded(:tools)
      write_erlang_beam("run(X) -> cover:compile(X).")
      run(opts)

      assert :tools in cache_state().apps
      assert Keyword.has_key?(cache_state().runtime.app_versions, :tools)
    end

    test "looks up the reached applications again when an edit adds no module to the graph", %{
      opts: opts
    } do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> X.")
      run(opts)

      fake_erlang_edit(cache_state().call_graph, @erlang_module)

      assert count_calls({Compiler, :build_app_versions, 1}, fn -> run(opts) end) == 1
    end

    test "brings the graph in line with Elixir and Erlang modules edited together", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> {lists:reverse(X), '#{Module2}':template()}.")
      run(opts)

      call_graph = cache_state().call_graph
      graph = CallGraph.get_graph(call_graph)

      fake_edit(Module2)
      fake_erlang_edit(call_graph, @erlang_module)
      fake_erlang_edit(call_graph, :lists)
      run_building(opts, [])

      %{call_graph: new_call_graph, module_infos: module_infos} = cache_state()

      assert CallGraph.get_graph(new_call_graph) == graph
      assert module_infos[Module2].digest != "edited"
      assert PLT.get!(new_call_graph.erlang_info_plt, @erlang_module).digest != "edited"
      assert PLT.get!(new_call_graph.erlang_info_plt, :lists).digest != "edited"
    end

    test "a run after one that failed past the patch of the graph sees the edit", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      num_pages = count_pages_reaching(Module1)
      write_erlang_beam("run(X) -> lists:reverse(X).")
      run(opts)

      write_erlang_beam("run(X) -> erlang:hd(X).")

      # What a compile that fails there leaves in the cache: the patched graph and no module infos.
      Compiler.patch_erlang_modules!(kept_call_graph(), PLT.start(), [@erlang_module])
      Cache.clear_module_infos()

      assert count_built_bundles(fn -> run(opts) end) == num_pages
      assert erlang_module_callees() == [{:erlang, :hd, 1}]
    end

    # The module info dump's stamp is what tells another VM that the dumps moved.
    test "writes the call graph and the module infos", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      write_erlang_beam("run(X) -> X.")
      run(opts)

      fake_erlang_edit(cache_state().call_graph, @erlang_module)

      assert count_dumps(fn -> run(opts) end) == [1, 1]
    end

    test "a new VM sees an edit made since the last compile", %{opts: opts} do
      call_missing_erlang_module({Module1, :template, 0})
      num_pages = count_pages_reaching(Module1)

      write_erlang_beam("run(X) -> lists:reverse(X).")
      run(opts)

      Cache.reset()
      write_erlang_beam("run(X) -> erlang:hd(X).")

      assert count_built_bundles(fn -> assert run(opts) == :ok end) == num_pages
      assert erlang_module_callees() == [{:erlang, :hd, 1}]

      Cache.reset()
      assert run(opts) == :noop
    end
  end

  describe "an application's version changed between compiles" do
    setup %{opts: opts} do
      on_exit(&Cache.reset/0)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      on_exit(fn -> :application.unload(@versioned_app) end)

      run(opts)

      erlang_dir = Path.join(@test_dir, "erlang_ebin")
      clean_dir(erlang_dir)

      path = String.to_charlist(erlang_dir)
      true = :code.add_patha(path)
      on_exit(fn -> :code.del_path(path) end)

      load_versioned_app(~c"1.0.0")

      :ok
    end

    test "rebuilds the runtime bundle with nothing edited", %{opts: opts} do
      call_versioned_app()
      run(opts)
      assert cache_state().runtime.app_versions[@versioned_app] == ~c"1.0.0"

      load_versioned_app(~c"2.0.0")

      # The runtime bundle and the error bundle. The applications are the kept ones.
      assert count_calls({Compiler, :build_app_versions, 1}, fn ->
               assert count_built_bundles(fn -> run(opts) end) == 2
             end) == 0

      assert cache_state().runtime.app_versions[@versioned_app] == ~c"2.0.0"
      assert runtime_bundle_js(opts) =~ app_version_js(@versioned_app, "2.0.0")
      test_runtime_bundle(opts)

      assert count_built_bundles(fn -> run(opts) end) == 0
    end

    test "builds no bundle while client stack traces are off", %{opts: opts} do
      turn_client_stacktraces_off(opts)
      call_versioned_app()
      run(opts)
      assert @versioned_app in cache_state().apps
      assert cache_state().runtime.app_versions == []

      load_versioned_app(~c"2.0.0")
      assert count_built_bundles(fn -> run(opts) end) == 0
    end

    test "turning client stack traces on puts the versions into the runtime bundle", %{opts: opts} do
      turn_client_stacktraces_off(opts)
      refute runtime_bundle_js(opts) =~ app_version_js(:elixir, System.version())

      Application.put_env(:hologram, :client_stacktraces, true)
      run(opts)

      %{apps: apps, runtime: runtime} = cache_state()
      assert :elixir in apps
      assert runtime.app_versions == Compiler.read_app_versions(apps)
      assert runtime_bundle_js(opts) =~ app_version_js(:elixir, System.version())
    end

    test "a new VM compiles and rebuilds the runtime bundle", %{opts: opts} do
      call_versioned_app()
      run(opts)

      Cache.reset()
      load_versioned_app(~c"2.0.0")

      assert count_built_bundles(fn -> assert run(opts) == :ok end) == 2
      assert runtime_bundle_js(opts) =~ app_version_js(@versioned_app, "2.0.0")

      Cache.reset()
      assert run(opts) == :noop
    end

    test "a new VM finds nothing changed while client stack traces are off", %{opts: opts} do
      turn_client_stacktraces_off(opts)
      call_versioned_app()
      run(opts)
      assert @versioned_app in cache_state().apps

      Cache.reset()
      load_versioned_app(~c"2.0.0")

      assert run(opts) == :noop
    end
  end

  describe "nothing changed since the last compile" do
    setup %{opts: opts} do
      on_exit(&Cache.reset/0)
      run(opts)
      Cache.reset()

      :ok
    end

    # The page calls the module, which has a BEAM file but no entry among the module infos.
    @tag :skip_on_windows
    test "a new VM finds nothing changed when a page calls an ignored module", %{opts: opts} do
      opts = Keyword.update!(opts, :ignored_modules, &MapSet.put(&1, Module4))

      fake_recompile()
      assert run(opts) == :ok

      assert cache_state().call_graph.erlang_info_plt
             |> PLT.get!(Module4)
             |> CompiledErlang.unlisted?()

      # Another test may have just written the file, and the stamp of one that new isn't kept.
      %{ctime: ctime} =
        Module4
        |> :code.which()
        |> File.stat!(time: :posix)

      file_age = System.os_time(:second) - ctime
      Process.sleep(max(3 - file_age, 0) * 1_000)

      # The compile that reads the info from the dump and checks it against the BEAM file.
      Cache.reset()
      fake_recompile()
      assert run(opts) == :ok
      assert PLT.get!(cache_state().call_graph.erlang_info_plt, Module4).beam_stamp != nil

      Cache.reset()
      assert run(opts) == :noop
    end

    test "a new VM after a recompile compiles", %{opts: opts} do
      fake_recompile()

      assert run(opts) == :ok
    end

    test "a new VM after an edit of imported JavaScript compiles", %{opts: opts} do
      import_fixture_copy(Module4)
      assert run(opts) == :ok

      Cache.reset()
      assert run(opts) == :noop

      # A run after a :noop in the same VM compiles without reading the record.
      Cache.reset()

      with_edited_fixture("js_fixture.mjs", fn ->
        assert run(opts) == :ok
      end)
    end

    test "a new VM whose data model bundle is gone compiles and writes it again", %{opts: opts} do
      [_bundle_file_name, _gzip_copy_file_name] = file_names = list_data_model_files(opts)
      Enum.each(file_names, &File.rm!(Path.join(opts[:static_dir], &1)))

      assert run(opts) == :ok
      assert list_data_model_files(opts) == file_names
    end

    test "a new VM whose kept bundle is gone compiles", %{opts: opts} do
      [bundle_path | _bundle_paths] =
        opts[:static_dir]
        |> Path.join("page-*.js")
        |> Path.wildcard()

      File.rm!(bundle_path)

      assert run(opts) == :ok
    end

    for dump_file_name <- [
          Reflection.chunk_registry_plt_dump_file_name(),
          Reflection.index_needs_plt_dump_file_name(),
          Reflection.max_write_batch_size_file_name(),
          Reflection.module_info_plt_dump_file_name(),
          Reflection.page_digest_plt_dump_file_name(),
          Reflection.page_types_plt_dump_file_name(),
          Reflection.queries_plt_dump_file_name()
        ] do
      test "a new VM whose #{dump_file_name} is gone compiles and writes it again", %{opts: opts} do
        dump_path = Path.join(opts[:build_dir], unquote(dump_file_name))
        File.rm!(dump_path)

        assert run(opts) == :ok
        assert File.exists?(dump_path)
      end
    end

    # The call graph dump alone is no before picture: nothing says which modules it's in line with.
    test "a new VM whose module info dump is gone starts cold", %{opts: opts} do
      list_bundle_names = fn ->
        opts[:static_dir]
        |> File.ls!()
        |> Enum.sort()
      end

      bundle_names = list_bundle_names.()

      opts[:build_dir]
      |> Path.join(Reflection.module_info_plt_dump_file_name())
      |> File.rm!()

      assert count_calls({CallGraph, :load, 2}, fn ->
               assert run(opts) == :ok
             end) == 0

      assert list_bundle_names.() == bundle_names
    end

    test "a new VM with no record compiles", %{opts: opts} do
      File.rm!(@compile_inputs_path)

      assert run(opts) == :ok
    end

    test "a compile after a failed one in the same VM compiles", %{opts: opts} do
      fake_recompile()
      assert run(opts) == :ok

      # What a failed compile leaves in the cache. The record of the compile inputs this run wrote
      # stands for one another process's compile wrote since.
      Cache.clear_module_infos()

      assert run(opts) == :ok
    end

    test "a run after one that found nothing changed in the same VM compiles", %{opts: opts} do
      assert run(opts) == :noop
      assert run(opts) == :ok
    end

    test "a new VM with nothing changed does not compile", %{opts: opts} do
      assert count_calls({CallGraph, :load, 2}, fn ->
               assert run(opts) == :noop
             end) == 0
    end

    # No module changed since the compile that validated the data model.
    test "a new VM with nothing changed validates nothing", %{opts: opts} do
      assert count_calls({Hologram.Entity.Validator, :validate_model!, 1}, fn ->
               assert run(opts) == :noop
             end) == 0
    end

    test "a new VM with the client stack traces setting changed compiles", %{opts: opts} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, not Hologram.client_stacktraces?())

      assert run(opts) == :ok
    end

    test "a new VM with the project's own applications changed compiles", %{opts: opts} do
      assert run(Keyword.put(opts, :own_apps, [@incremental_app])) == :ok
    end

    test "a record of another version is ignored", %{opts: opts} do
      File.write!(@compile_inputs_path, SerializationUtils.serialize({0, %{}}))

      assert run(opts) == :ok
    end

    test "a VM that compiled compiles again, whatever the record says", %{opts: opts} do
      fake_recompile()
      run(opts)

      assert run(opts) == :ok
    end
  end

  describe "module metadata" do
    setup do
      # Reset on the way out too: a test here can leave a faked entry in the kept module infos.
      on_exit(fn ->
        Application.delete_env(:hologram, :client_stacktraces)
        Cache.reset()
      end)

      :ok
    end

    test "a page bundle registers the application of its page", %{opts: opts} do
      Application.put_env(:hologram, :client_stacktraces, true)
      run_rebuilding(opts, [Module1])

      page_digest =
        opts
        |> load_page_digest_items()
        |> Map.fetch!(Module1)

      bundle_path =
        Path.join(
          opts[:static_dir],
          "page-#{Reflection.module_name(Module1)}-#{page_digest}.js"
        )

      bundle = File.read!(bundle_path)

      assert String.contains?(bundle, "registerModuleMetadata")
      assert String.contains?(bundle, ~s/"#{Reflection.module_name(Module1)}":{app:"hologram"}/)
    end

    # The first run takes the metadata from the dump, so it's forgotten for the counted ones to have
    # none. The recorded batches tell that both of them got past where it's built.
    test "is built only when client stack traces are on", %{opts: opts} do
      {record_batch, recorded_batches} = record_calls()

      next_batch = fn remaining_pages, _links ->
        record_batch.(remaining_pages)
        :stop
      end

      count_builds = fn stacktraces? ->
        Application.put_env(:hologram, :client_stacktraces, stacktraces?)
        Cache.put_module_metadata(nil)
        fake_edit(Module1)

        count_calls({Compiler, :build_module_metadata, 1}, fn ->
          run(Keyword.put(opts, :next_batch, next_batch))
        end)
      end

      run(opts)

      assert count_builds.(true) == 1
      assert count_builds.(false) == 0
      assert length(recorded_batches.()) == 2
    end

    test "a run with no changes builds no module metadata", %{opts: opts} do
      Application.put_env(:hologram, :client_stacktraces, true)
      run_rebuilding(opts, [Module1])

      assert count_calls({Compiler, :build_module_metadata, 1}, fn -> run(opts) end) == 0
    end

    test "the kept module metadata after an edit is the one a full build finds", %{opts: opts} do
      Application.put_env(:hologram, :client_stacktraces, true)
      run_rebuilding(opts, [Module1])
      fake_edit(Module1)
      run(opts)

      %{module_infos: module_infos, module_metadata: module_metadata} = cache_state()
      module_info_plt = PLT.start(items: Map.to_list(module_infos))

      assert module_metadata == Compiler.build_module_metadata(module_info_plt)

      PLT.stop(module_info_plt)
    end

    test "turning client stack traces off forgets the module metadata", %{opts: opts} do
      Application.put_env(:hologram, :client_stacktraces, true)
      run(opts)

      assert cache_state().module_metadata != nil

      Application.put_env(:hologram, :client_stacktraces, false)
      run_building(opts, [])

      assert cache_state().module_metadata == nil
    end
  end

  describe "dynamic call gate" do
    setup do
      on_exit(&Cache.reset/0)
    end

    # The page's init/3 puts an Ecto schema and a struct into state, and its client code calls no
    # reflection function on a module it does not name.
    test "a page gets no reflection function only its server code could reach", %{opts: opts} do
      run_rebuilding(opts, [@reflection_closed_page])

      {:ok, mfas} = PLT.get(cache_state().page_mfas_plt, @reflection_closed_page)

      refute {@reflection_schema, :__changeset__, 0} in mfas
      refute {@reflection_schema, :__schema__, 1} in mfas
      refute {@reflection_schema, :__schema__, 2} in mfas
    end

    # The page's action calls __changeset__/0 on a module it reads from state.
    test "a page gets the reflection function its client code calls on a module it does not name",
         %{opts: opts} do
      run_rebuilding(opts, [@reflection_open_page])

      {:ok, mfas} = PLT.get(cache_state().page_mfas_plt, @reflection_open_page)

      assert {@reflection_schema, :__changeset__, 0} in mfas
    end

    # Only the String.Chars implementation for a struct the page's init/3 puts into state calls
    # __changeset__/0.
    test "a schema's chunk gets the reflection function a struct's protocol implementation calls, and the page doesn't",
         %{opts: opts} do
      opts
      |> Keyword.put(:page_modules, [@reflection_impl_page])
      |> run_rebuilding([@reflection_impl_page])

      state = cache_state()

      chunk_mfas =
        state.chunks.mfas_by_signature
        |> Map.values()
        |> Enum.concat()

      page_mfas = PLT.get!(state.page_mfas_plt, @reflection_impl_page)

      assert {@reflection_schema, :__changeset__, 0} in chunk_mfas
      refute {@reflection_schema, :__schema__, 1} in chunk_mfas
      refute {@reflection_schema, :__changeset__, 0} in page_mfas
    end

    # The first page names neither struct type the protocol it dispatches is implemented for.
    # Broadcasting code names the one whose implementation calls __changeset__/0, and the other, whose
    # implementation calls __schema__/1, is an entity type sync sends rows of.
    #
    # The only other page in the build uses a component that queries the entity type, so that its rows
    # sync, and calls no reflection function.
    test "a schema's chunk gets the reflection functions the implementations for a broadcast struct and a synced row call",
         %{opts: opts} do
      opts
      |> Keyword.put(:page_modules, [@reflection_held_types_page, PageModule18])
      |> run()

      mfas =
        cache_state().chunks.mfas_by_signature
        |> Map.values()
        |> Enum.concat()

      assert {@reflection_schema, :__changeset__, 0} in mfas
      assert {@reflection_schema, :__schema__, 1} in mfas
      refute {@reflection_schema, :__schema__, 2} in mfas
    end

    # The only page in the build asks for the message of the exception its init/3 names, whose
    # message/1 calls __changeset__/0. Only broadcasting code names the one whose message/1 calls
    # __schema__/2, which has no protocol implementation.
    test "a schema's chunk gets the reflection functions the message/1 of a page's exception and of a broadcast one call, and the page doesn't",
         %{opts: opts} do
      opts
      |> Keyword.put(:page_modules, [@reflection_exception_page])
      |> run_rebuilding([@reflection_exception_page])

      state = cache_state()

      chunk_mfas =
        state.chunks.mfas_by_signature
        |> Map.values()
        |> Enum.concat()

      page_mfas = PLT.get!(state.page_mfas_plt, @reflection_exception_page)

      assert {@reflection_schema, :__changeset__, 0} in chunk_mfas
      assert {@reflection_schema, :__schema__, 2} in chunk_mfas
      refute {@reflection_schema, :__schema__, 1} in chunk_mfas
      refute {@reflection_schema, :__changeset__, 0} in page_mfas

      refute @reflection_broadcast_exception in state.chunks.gate_held_types
    end

    # The page's action passes a module it reads from state to a function that erlc inlined the
    # function with the dynamic call into, so the module's graph has no edge between the two.
    test "a page gets the reflection function a module compiled from its BEAM file calls", %{
      opts: opts
    } do
      start_cold(opts)
      run_building(opts, [Module18])

      assert PLT.member?(cache_state().erlang_info_plt, DynamicCallGateModule3)

      {:ok, mfas} = PLT.get(cache_state().page_mfas_plt, Module18)

      assert {@reflection_schema, :__changeset__, 0} in mfas
    end

    test "every standard library module a page or the runtime reaches is compiled from its BEAM file",
         %{opts: opts} do
      run(opts)

      state = cache_state()
      std_lib_modules = MapSet.new(Reflection.list_std_lib_elixir_modules())

      page_modules =
        for {_page_module, page_state} <- PLT.get_all(state.pages_plt),
            module <- page_state.modules,
            do: module

      reached_modules =
        state.runtime.mfas
        |> Enum.map(fn {module, _function, _arity} -> module end)
        |> Enum.concat(page_modules)
        |> Enum.uniq()
        |> Enum.filter(&MapSet.member?(std_lib_modules, &1))

      assert Enum in reached_modules
      assert Enum.reject(reached_modules, &PLT.member?(state.erlang_info_plt, &1)) == []

      runtime_js = File.read!(state.runtime.bundle_info.static_bundle_path)

      assert defined_in_minified?(runtime_js, "definePausableFunction", Enum, "reduce", 3)
    end

    # Only the function erlc inlined into the one the page's action calls spells the atom.
    test "a page's data layer reads what erlc inlined in a module compiled from its BEAM file", %{
      opts: opts
    } do
      start_cold(opts)
      run_building(opts, [])

      assert :other in cache_state().data_layer.pages[Module18].atoms
    end

    test "keeps what the runtime's dynamic calls open with the runtime state", %{opts: opts} do
      run(opts)

      assert %{
               runtime: %{
                 dynamic_calls: %{
                   exposed: %{},
                   indirect_calls: [_indirect_call | _rest],
                   open: %MapSet{},
                   page_callers: %{}
                 }
               }
             } = cache_state()
    end

    # The page callers of the exposed runtime functions move with the pages, so a compile whose
    # graph changed takes them again, and a later compile that keeps the runtime's MFAs reads them
    # from the kept state, even when the runtime bundle itself was kept. The kept state is given
    # an open function here that the graph does not give, to tell a state taken again from one kept.
    test "updates the kept runtime state's dynamic calls when the runtime bundle is kept",
         %{opts: opts} do
      run(opts)

      %{runtime: %{bundle_info: bundle_info, dynamic_calls: dynamic_calls} = runtime} =
        cache_state()

      stale_dynamic_calls = %{dynamic_calls | open: MapSet.new([{:__changeset__, 0}])}
      assert stale_dynamic_calls != dynamic_calls

      Cache.put_runtime(%{runtime | dynamic_calls: stale_dynamic_calls})
      fake_edit(@reflection_open_page)

      run(opts)

      assert %{runtime: %{bundle_info: ^bundle_info, dynamic_calls: ^dynamic_calls}} =
               cache_state()
    end

    # The MFAs the pages leave out can change while the ones of the runtime and the error bundle, and
    # so the two bundles, stay the same.
    test "updates the kept runtime state's shared MFAs when the runtime bundle is kept",
         %{opts: opts} do
      run(opts)

      %{runtime: runtime} = cache_state()

      Cache.put_runtime(%{runtime | shared_mfas: tl(runtime.shared_mfas)})
      fake_edit(@reflection_open_page)

      run(opts)

      new_runtime = cache_state().runtime
      keys = [:bundle_info, :error_bundle_info, :shared_mfas]

      assert Map.take(new_runtime, keys) == Map.take(runtime, keys)
    end

    # The kept MFA list of a page the edit doesn't reach is emptied, so that only a relisting of the
    # kept pages gives it back.
    test "relists the kept pages when the runtime's shared MFAs change", %{opts: opts} do
      run_rebuilding(opts, [@reflection_closed_page])

      %{page_mfas_plt: page_mfas_plt, runtime: runtime} = cache_state()
      {:ok, mfas} = PLT.get(page_mfas_plt, @reflection_closed_page)

      Cache.put_runtime(%{runtime | shared_mfas: tl(runtime.shared_mfas)})
      PLT.put(page_mfas_plt, @reflection_closed_page, [])
      fake_edit(@reflection_open_page)

      run(opts)

      assert PLT.get(cache_state().page_mfas_plt, @reflection_closed_page) == {:ok, mfas}
    end

    # The page's kept MFA list is emptied for the same reason as in the test above.
    test "relists the kept pages when the runtime's indirect calls change", %{opts: opts} do
      run_rebuilding(opts, [@reflection_closed_page])

      %{page_mfas_plt: page_mfas_plt, runtime: %{dynamic_calls: dynamic_calls} = runtime} =
        cache_state()

      {:ok, mfas} = PLT.get(page_mfas_plt, @reflection_closed_page)

      stale_dynamic_calls = %{dynamic_calls | indirect_calls: [{{nil, :my_fun, 1}, [:other]}]}
      assert stale_dynamic_calls != dynamic_calls

      Cache.put_runtime(%{runtime | dynamic_calls: stale_dynamic_calls})
      PLT.put(page_mfas_plt, @reflection_closed_page, [])
      fake_edit(@reflection_open_page)

      run(opts)

      assert PLT.get(cache_state().page_mfas_plt, @reflection_closed_page) == {:ok, mfas}
    end

    # The edit adds an action that calls __changeset__/0 on a module it reads from state.
    test "rebuilds a page when an edit of its client code opens a reflection function", %{
      opts: opts
    } do
      mfa = {@reflection_schema, :__changeset__, 0}
      beam_path = :code.which(@reflection_closed_page)

      action_source = """
        def action(:reflect, _params, component) do
          ecto_schema = component.state.ecto_schema
          put_state(component, :ecto_schema, ecto_schema.__changeset__())
        end

      """

      source = File.read!(@reflection_closed_page.module_info(:compile)[:source])

      # Matched without the line's end, which is a different one in a Windows checkout.
      edited_source =
        String.replace(source, "  def template do", action_source <> "  def template do")

      assert edited_source != source

      run_rebuilding(opts, [@reflection_closed_page])

      refute mfa in PLT.get!(cache_state().page_mfas_plt, @reflection_closed_page)

      remove_beam(@reflection_closed_page)
      File.write!(beam_path, compile_module(edited_source))
      reload_beam(@reflection_closed_page)
      report_compiled(@reflection_closed_page)

      assert @reflection_closed_page in run_recording_built(opts)
      assert mfa in PLT.get!(cache_state().page_mfas_plt, @reflection_closed_page)
    end

    # Kernel.struct!/2, a runtime function, calls __struct__/1 on its parameter. A struct's struct
    # functions load with the struct type's chunks, so the call opens and exposes nothing.
    test "tracks no __struct__ call of a runtime function", %{opts: opts} do
      run(opts)

      %{exposed: exposed, open: open} = cache_state().runtime.dynamic_calls

      refute {:__struct__, 0} in open
      refute {:__struct__, 1} in open
      refute Map.has_key?(exposed, {{Kernel, :struct!, 2}, 0})
    end
  end

  test "stops the processes it spawns once compilation finishes", %{opts: initial_opts} do
    opts = Keyword.put(initial_opts, :build_dir, setup_empty_build_dir())

    # The cache's own PLT lives on after the run, so it is started before the count.
    cache_state()

    before_count = count_plt_processes()
    run(opts)
    after_count = count_plt_processes()

    assert after_count == before_count
  end

  describe "compiler locking" do
    test "locking mechanism prevents concurrent compilation", %{opts: opts} do
      # The lock guards the actual compilation work, which emits
      # [:hologram, :compiler, :start] when it enters the critical section and
      # [:hologram, :compiler, :stop] when it leaves. By tracking how many
      # compilations are inside the critical section at any moment, we verify the
      # lock's core guarantee directly: at no point do two compilations overlap.
      # If the lock failed, two concurrent invocations would be inside the section
      # together and the observed maximum concurrency would be 2.
      {:ok, tracker} = Agent.start_link(fn -> %{current: 0, max: 0} end)

      handler_id = "compiler-lock-test"

      events = [
        [:hologram, :compiler, :start],
        [:hologram, :compiler, :stop]
      ]

      :telemetry.attach_many(handler_id, events, &__MODULE__.handle_compiler_telemetry/4, tracker)
      on_exit(fn -> :telemetry.detach(handler_id) end)

      1..3
      |> Enum.map(fn _i -> Task.async(fn -> run(opts) end) end)
      |> Task.await_many(:infinity)

      assert Agent.get(tracker, & &1.max) == 1
    end

    test "lock file is cleaned up after successful compilation", %{opts: opts} do
      refute File.exists?(@lock_path)

      run(opts)

      refute File.exists?(@lock_path)
    end

    test "lock file is cleaned up after esbuild can't be installed", %{opts: initial_opts} do
      proxy_env_vars = ["HTTPS_PROXY", "NO_PROXY", "https_proxy", "no_proxy"]
      original_env = Map.new(proxy_env_vars, &{&1, System.get_env(&1)})
      on_exit(fn -> System.put_env(original_env) end)

      # A proxy that isn't supported fails the install before anything is sent.
      Enum.each(proxy_env_vars, &System.delete_env/1)
      System.put_env("HTTPS_PROXY", "socks5://127.0.0.1:1080")

      esbuild_dir = Path.join(@test_dir, "esbuild_failed")

      opts =
        initial_opts
        |> Keyword.delete(:esbuild_bin_path)
        |> Keyword.put(:esbuild_dir, esbuild_dir)

      refute File.exists?(@lock_path)

      assert_raise RuntimeError, ~r/^Hologram can't download esbuild: .+socks5/, fn ->
        run(opts)
      end

      refute File.exists?(@lock_path)
    end

    test "lock dir (which is the build dir) is created if it doesn't exist", %{opts: initial_opts} do
      opts = Keyword.put(initial_opts, :build_dir, setup_empty_build_dir())

      build_dir = opts[:build_dir]
      lock_path = Path.join(build_dir, @compiler_lock_file_name)

      FileUtils.rm_rf_with_retries!(build_dir, 5, 10)

      refute File.exists?(build_dir)

      run(opts)

      assert File.exists?(build_dir)

      refute File.exists?(lock_path)
    end

    test "stale lock file is automatically detected and removed", %{opts: opts} do
      # Create a stale lock file with a non-existent OS-level PID
      # Use a very high OS-level PID that's unlikely to exist
      # Default max PIDs are:
      # Linux = 32,768, see: https://stackoverflow.com/a/6294196/13040586
      # macOs = 99,998, see: https://apple.stackexchange.com/a/260798
      # Windows = 4,294,967,295, see: https://learn.microsoft.com/en-us/answers/questions/70930/maximum-value-of-process-id
      stale_os_pid = 32_768
      FileUtils.write_p!(@lock_path, "#{stale_os_pid}")

      assert File.exists?(@lock_path)

      run(opts)

      # Lock should be cleaned up after successful compilation
      refute File.exists?(@lock_path)
    end

    test "valid lock file with running OS-level process is respected", %{opts: opts} do
      FileUtils.write_p!(@lock_path, "#{start_os_process()}")

      assert File.exists?(@lock_path)

      # Start a task that will try to run compilation
      task =
        Task.async(fn ->
          start_time = System.system_time(:millisecond)
          run(opts)
          end_time = System.system_time(:millisecond)
          end_time - start_time
        end)

      # Remove the lock file after a short delay to simulate the "running" process finishing
      Process.sleep(2_000)
      File.rm!(@lock_path)

      # The task should eventually complete after waiting for the lock
      duration = Task.await(task, :infinity)

      # Should have waited at least 2 seconds (our sleep above)
      assert duration >= 2_000

      # Lock should be cleaned up after successful compilation
      refute File.exists?(@lock_path)
    end

    test "records the build env again when a mix clean it waited for removed it", %{opts: opts} do
      build_env_path = Path.join(opts[:build_dir], Reflection.build_env_file_name())
      File.rm_rf!(build_env_path)
      FileUtils.write_p!(@lock_path, "#{start_os_process()}")

      task = Task.async(fn -> run(opts) end)

      # The compile records it before it waits for the lock.
      wait_for_file(build_env_path, 10_000)

      File.rm!(build_env_path)
      File.rm!(@lock_path)
      Task.await(task, :infinity)

      assert File.read!(build_env_path) == Atom.to_string(Mix.env())
    end

    test "lock file with this VM's OS-level PID is removed", %{opts: opts} do
      # No process of this VM holds it: its holder was killed, or an earlier VM with the same OS-level
      # PID left it.
      FileUtils.write_p!(@lock_path, System.pid())

      run(opts)

      refute File.exists?(@lock_path)
    end

    @tag :capture_log
    test "lock file left by a compilation killed in this VM is removed", %{opts: opts} do
      # A kill skips the compilation's own removal of the lock file.
      {pid, ref} = spawn_monitor(fn -> run(opts) end)
      wait_for_file(@lock_path, 5_000)

      # The processes the compilation is linked to exit along with it, and are waited for, so that
      # none is still running when the next compilation starts.
      {:links, links} = Process.info(pid, :links)
      linked_refs = for linked when is_pid(linked) <- links, do: Process.monitor(linked)

      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}

      for linked_ref <- linked_refs do
        assert_receive {:DOWN, ^linked_ref, :process, _linked, _reason}, 5_000
      end

      assert File.read!(@lock_path) == System.pid()

      run(opts)

      refute File.exists?(@lock_path)
    end

    test "empty lock file younger than the grace period is respected", %{opts: opts} do
      # An empty lock file is a lock in the middle of being acquired: the owner has
      # created it but hasn't written its OS-level PID yet. It must be waited on, not
      # removed, otherwise a lock that was just legitimately acquired is deleted and
      # two compilations run at once.
      FileUtils.write_p!(@lock_path, "")

      assert File.exists?(@lock_path)

      # Start a task that will try to run compilation
      task = Task.async(fn -> run(opts) end)

      # Long enough for the task to have run the stale-lock check at least twice
      # (it runs once on entry and then once per second while waiting).
      Process.sleep(2_000)

      # The planted lock is still there and still empty, i.e. the task is waiting for
      # it rather than having removed it and taken the lock for itself - a compilation
      # holding the lock would have replaced the content with its own OS-level PID.
      assert File.read!(@lock_path) == ""

      # Remove the lock file to simulate the acquiring process finishing
      File.rm!(@lock_path)

      # The task should eventually complete after waiting for the lock
      Task.await(task, :infinity)

      # Lock should be cleaned up after successful compilation
      refute File.exists?(@lock_path)
    end

    test "empty lock file older than the grace period is removed as abandoned", %{opts: opts} do
      # An empty lock file whose owner died between creating it and writing its
      # OS-level PID would never be filled or removed by anyone, so it is presumed
      # abandoned once it is older than the grace period. The mtime is backdated
      # instead of sleeping through the real wait.
      FileUtils.write_p!(@lock_path, "")

      # 6 seconds is one second past @abandoned_empty_lock_grace_period_s in
      # Mix.Tasks.Compile.Hologram, which the test file can't read.
      File.touch!(@lock_path, System.os_time(:second) - 6)

      assert File.exists?(@lock_path)

      run(opts)

      # Lock should be cleaned up after successful compilation
      refute File.exists?(@lock_path)
    end

    test "lock file with invalid OS-level PID format is removed", %{opts: opts} do
      # Create a lock file with invalid OS-level PID format
      FileUtils.write_p!(@lock_path, "invalid_pid_format")

      assert File.exists?(@lock_path)

      run(opts)

      # Lock should be cleaned up after successful compilation
      refute File.exists?(@lock_path)
    end

    test "lock file contains current OS-level process PID during compilation", %{opts: opts} do
      # Start compilation in a background task
      compilation_task =
        Task.async(fn ->
          run(opts)
        end)

      # Wait for lock file to appear and read its content
      lock_content = wait_for_file(@lock_path, 5_000)

      # Verify the OS-level PID format
      assert is_binary(lock_content)
      assert {parsed_os_pid, ""} = Integer.parse(lock_content)
      assert parsed_os_pid > 0

      # The OS-level PID should correspond to a running OS process
      assert SystemUtils.os_process_alive?(parsed_os_pid)

      # Clean up: kill the background compilation task
      Task.shutdown(compilation_task, :brutal_kill)
    end
  end

  describe "incremental builds after source edits" do
    setup %{opts: opts} do
      debug_info = Code.get_compiler_option(:debug_info)
      ignore_already_consolidated = Code.get_compiler_option(:ignore_already_consolidated)
      ebin_dir_charlist = String.to_charlist(@incremental_ebin_dir)

      on_exit(fn ->
        Code.put_compiler_option(:debug_info, debug_info)
        Code.put_compiler_option(:ignore_already_consolidated, ignore_already_consolidated)

        Application.delete_env(:hologram, ReflectionModule7)

        :code.del_path(ebin_dir_charlist)
        :application.unload(@incremental_app)
        File.rm_rf!(@incremental_app_dir)

        Enum.each(incremental_sources(), fn {module, _code} -> unload(module) end)
        Enum.each(incremental_late_modules(), &unload/1)
        Cache.reset()
        RoleGrant.reset_resolution_cache()
        Model.reset_caches()
        Policy.reset_model_facts_cache()
        Edges.reset_index_cache()
      end)

      # The compiler reads a module's IR from the debug info, which mix test turns off.
      Code.put_compiler_option(:debug_info, true)

      # String.Chars is consolidated before its implementation here is compiled.
      Code.put_compiler_option(:ignore_already_consolidated, true)

      clean_dir(@incremental_ebin_dir)

      app_spec = [applications: [:kernel, :stdlib], modules: []]
      :ok = :application.load({:application, @incremental_app, app_spec})
      true = :code.add_patha(ebin_dir_charlist)

      # The compiler takes only the beams of a reloadable app for ones an edit can rewrite.
      Application.put_env(:hologram, ReflectionModule7, reloadable_apps: [@incremental_app])

      write_incremental_sources()

      # Listed again, since setup_all lists the components before the fake app exists.
      new_opts =
        opts
        |> Keyword.put(:component_modules, list_test_components())
        |> put_incremental_pages()

      [opts: new_opts]
    end

    # Both builds use the same dirs, because the dirs end up in the digests of the bundles.
    @tag timeout: 600_000
    test "have the same build digest when built from scratch twice", %{opts: opts} do
      restore_initial_build(opts)
      build_digest = load_chunk_registry_items(opts)[:build_digest]

      build_from_scratch(opts)

      assert load_chunk_registry_items(opts)[:build_digest] == build_digest
      assert static_dir_build_digest(opts) == build_digest
    end

    # All the builds use the same dirs, one after the other, because the dirs end up in the digests.
    @tag timeout: 600_000
    test "have the bundles of a build from scratch, and keep nothing it doesn't have", %{
      opts: opts
    } do
      initial_record = build_from_scratch(opts)

      copied_build_dir = Path.join(@tmp_dir, "incremental_build")
      copied_static_dir = Path.join(@tmp_dir, "incremental_static")
      File.cp_r!(opts[:build_dir], copied_build_dir)
      File.cp_r!(opts[:static_dir], copied_static_dir)

      running_vm_records =
        Enum.map(incremental_steps(), fn {step, edit} ->
          edit.()
          {{:running_vm, step}, build_incrementally(opts)}
        end)

      # A new VM that loads the dumps several compiles in one VM wrote.
      {last_step, _edit} = List.last(incremental_steps())
      write_incremental_manifest()
      Cache.reset()
      restarted_vm_record = {{:restarted_vm, last_step}, build_incrementally(opts)}

      write_incremental_sources()
      clean_dir(opts[:build_dir])
      File.cp_r!(copied_build_dir, opts[:build_dir])
      clean_dir(opts[:static_dir])
      File.cp_r!(copied_static_dir, opts[:static_dir])

      new_vm_records =
        Enum.map(incremental_steps(), fn {step, edit} ->
          edit.()
          Cache.reset()
          {{:new_vm, step}, build_incrementally(opts)}
        end)

      write_incremental_sources()

      scratch_records =
        Enum.map(incremental_steps(), fn {step, edit} ->
          edit.()
          {step, build_from_scratch(opts)}
        end)

      # Each edit changes the bundles it is there to change, and no others. The protocol isn't
      # consolidated, so its dispatcher calls Code.ensure_compiled/1, a ported function that the runtime
      # has only while the template of Page2 calls the protocol.
      {changed_bundles, _last_record} =
        Enum.map_reduce(scratch_records, initial_record, fn {step, record}, previous_record ->
          {{step, list_changed_bundles(previous_record, record)}, record}
        end)

      assert changed_bundles == [
               drop_calls: [{:page, IncrementalBuild.Page1}],
               remove_module: [],
               add_call: [{:page, IncrementalBuild.Page1}, {:page, IncrementalBuild.Page2}],
               change_bodies: [
                 :runtime,
                 {:chunk, [IncrementalBuild.Struct1]},
                 {:page, IncrementalBuild.Page1},
                 {:page, IncrementalBuild.Page2}
               ],
               remove_called_module: [{:page, IncrementalBuild.Page2}],
               restore_module: [{:page, IncrementalBuild.Page1}, {:page, IncrementalBuild.Page2}],
               call_init_code_from_template: [:runtime, {:page, IncrementalBuild.Page2}],
               add_struct_types: [
                 {:chunk, [IncrementalBuild.Plain]},
                 {:chunk, [IncrementalBuild.QuotaError]},
                 {:chunk, [{:exception, IncrementalBuild.QuotaError}]}
               ],
               drop_init_code_from_template: [:runtime, {:page, IncrementalBuild.Page2}]
             ]

      # Page2 ships the implementation and what only it calls while its template calls the protocol,
      # not while only its init/3 does.
      init_mfas = [
        {IncrementalBuild.InitHelper, :text, 0},
        {IncrementalBuild.InitProtocol.Integer, :text, 1}
      ]

      shipped_init_mfas =
        for {step, record} <- [{:initial, initial_record} | scratch_records],
            mfa <- init_mfas,
            mfa in record.mfas_by_bundle[{:page, IncrementalBuild.Page2}],
            do: {step, mfa}

      assert shipped_init_mfas ==
               for(
                 step <- [:call_init_code_from_template, :add_struct_types],
                 mfa <- init_mfas,
                 do: {step, mfa}
               )

      incremental_records = running_vm_records ++ [restarted_vm_record] ++ new_vm_records

      # Only those bundles are built, and none after a restart with no edit: a build that builds them
      # all would have the bundles of a build from scratch too.
      bundles_to_build = fn
        {:restarted_vm, _step} -> []
        {_vm, step} -> changed_bundles[step]
      end

      assert Enum.map(incremental_records, fn {build, record} -> {build, record.built} end) ==
               Enum.map(incremental_records, fn {build, _record} ->
                 {build, expected_built(bundles_to_build.(build))}
               end)

      scratch_records_by_step = Map.new(scratch_records)

      differences =
        for {{vm, step}, record} <- incremental_records,
            scratch_record = scratch_records_by_step[step],
            {name, [_item | _items] = items} <-
              list_differences(vm, record, scratch_record) do
          {vm, step, name, items}
        end

      assert differences == []
    end

    test "raise for an edited module without debug info, naming it", %{opts: opts} do
      restore_initial_build(opts)
      assert run(opts) == :ok

      Code.put_compiler_option(:debug_info, false)
      edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source("edited split"))

      assert_raise Hologram.CompileError,
                   ~r/IncrementalBuild\.SplitHelper has no debug info/,
                   fn ->
                     run(opts)
                   end
    end

    test "raise for a page without debug info, naming it", %{opts: opts} do
      Code.put_compiler_option(:debug_info, false)

      edit_incremental_source(
        IncrementalBuild.Page1,
        page_source("Page1", "<IncrementalBuild.Shared />")
      )

      assert_raise Hologram.CompileError, ~r/IncrementalBuild\.Page1 has no debug info/, fn ->
        build_from_scratch(opts)
      end
    end

    # Its template is validated all the same, from its IR.
    test "raise for a component no page uses without debug info, naming it", %{opts: opts} do
      Code.put_compiler_option(:debug_info, false)

      edit_incremental_source(IncrementalBuild.UnusedComponent, """
      defmodule Hologram.Test.IncrementalBuild.UnusedComponent do
        use Hologram.Component

        def template do
          ~HOLO"unused"
        end
      end
      """)

      # Listed again, since the setup lists the components before this one exists.
      new_opts = Keyword.put(opts, :component_modules, Reflection.list_components())

      assert_raise Hologram.CompileError,
                   ~r/IncrementalBuild\.UnusedComponent has no debug info/,
                   fn ->
                     build_from_scratch(new_opts)
                   end
    end

    @tag timeout: 600_000
    test "raise for an operation nothing declares in a module nothing calls", %{opts: opts} do
      asker = IncrementalBuild.OperationAsker
      expected_error = ~r/unknown operation :nope in #{inspect(asker)}\.ask\/1/

      restore_initial_build(opts)
      assert run(opts) == :ok

      edit_incremental_source(asker, operation_asker_source(:nope))
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      # The compile that failed judged nothing for the next one.
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      edit_incremental_source(asker, operation_asker_source(:read))
      assert run(opts) == :ok

      # Edited once more, now that a compile took the module.
      edit_incremental_source(asker, operation_asker_source(:nope))
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      assert_raise Hologram.CompileError, expected_error, fn -> build_from_scratch(opts) end
    end

    @tag timeout: 600_000
    test "raise for an operation nothing declares in a module only server code calls", %{
      opts: opts
    } do
      restore_initial_build(opts)

      asker = IncrementalBuild.OperationAsker
      expected_error = ~r/unknown operation :nope in #{inspect(asker)}\.ask\/1/

      edit_incremental_source(asker, operation_asker_source(:read))

      # Like a Phoenix controller, which no page reaches.
      edit_incremental_source(IncrementalBuild.OperationAskerCaller, """
      defmodule Hologram.Test.IncrementalBuild.OperationAskerCaller do
        def call, do: Hologram.Test.IncrementalBuild.OperationAsker.ask(nil)
      end
      """)

      assert run(opts) == :ok

      edit_incremental_source(asker, operation_asker_source(:nope))
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      assert_raise Hologram.CompileError, expected_error, fn -> build_from_scratch(opts) end
    end

    @tag timeout: 600_000
    test "raise for an operation nothing declares in a module an edit left unused", %{opts: opts} do
      restore_initial_build(opts)

      asker = IncrementalBuild.OperationAsker
      edit_incremental_source(asker, operation_asker_source(:read))

      edit_incremental_source(
        IncrementalBuild.Page1,
        page_source("Page1", "{IncrementalBuild.OperationAsker.ask(nil)}")
      )

      {_built_count, built_entries} = build_incrementally(opts).built
      assert IncrementalBuild.Page1 in built_entries

      edit_incremental_source(
        IncrementalBuild.Page1,
        page_source("Page1", "<IncrementalBuild.Shared />")
      )

      assert run(opts) == :ok

      edit_incremental_source(asker, operation_asker_source(:nope))

      assert_raise Hologram.CompileError,
                   ~r/unknown operation :nope in #{inspect(asker)}\.ask\/1/,
                   fn -> run(opts) end
    end

    test "judge the operations of the edited modules alone", %{opts: opts} do
      restore_initial_build(opts)
      assert run(opts) == :ok

      edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source("edited split"))

      scope = [modules: [IncrementalBuild.SplitHelper]]

      assert trace_calls(
               [{Compiler, :validate_operations!, [:_, :_, :_, scope]}],
               fn -> assert run(opts) == :ok end
             ) == [{Compiler, :validate_operations!}]
    end

    test "raise for a module nothing calls that asks about an operation, without debug info", %{
      opts: opts
    } do
      Code.put_compiler_option(:debug_info, false)
      edit_incremental_source(IncrementalBuild.OperationAsker, operation_asker_source(:read))

      assert_raise Hologram.CompileError,
                   ~r/IncrementalBuild\.OperationAsker has no debug info/,
                   fn -> build_from_scratch(opts) end
    end

    # The digest is taken of the debug info, so without it an edit is in no module digests diff.
    @tag timeout: 600_000
    test "raise for an edit that adds the first ask to a module without debug info", %{opts: opts} do
      restore_initial_build(opts)

      asker = IncrementalBuild.OperationAsker

      asking_nothing_source = """
      defmodule Hologram.Test.IncrementalBuild.OperationAsker do
        def ask(_entity), do: true
      end
      """

      Code.put_compiler_option(:debug_info, false)
      edit_incremental_source(asker, asking_nothing_source)
      assert run(opts) == :ok

      expected_error = ~r/IncrementalBuild\.OperationAsker has no debug info/

      edit_incremental_source(asker, operation_asker_source(:read))
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      # The compile that failed judged nothing for the next one.
      assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end

      edit_incremental_source(asker, asking_nothing_source)
      run(opts)

      # The same edit in a new VM, which compares the module with the dump, so the rest isn't judged.
      edit_incremental_source(asker, operation_asker_source(:read))
      Cache.reset()

      assert trace_calls(
               [{Compiler, :validate_operations!, [:_, :_, :_, [modules: [asker]]]}],
               fn -> assert_raise Hologram.CompileError, expected_error, fn -> run(opts) end end
             ) == [{Compiler, :validate_operations!}]
    end

    @tag timeout: 600_000
    test "rebuild once the pages reaching an edited module compiled from its BEAM file", %{
      opts: opts
    } do
      restore_initial_build(opts)
      assert run(opts) == :ok

      assert split_helper_compiled?()
      refute page_bundle_js(IncrementalBuild.Page1) =~ "edited split"

      assert build_incrementally(opts).built == expected_built([])

      edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source("edited split"))
      record = build_incrementally(opts)

      assert record.built ==
               expected_built([{:page, IncrementalBuild.Page1}, {:page, IncrementalBuild.Page2}])

      assert split_helper_compiled?()
      assert page_bundle_js(IncrementalBuild.Page1) =~ "edited split"

      # A new VM with nothing changed.
      Cache.reset()
      assert run(opts) == :noop

      assert record.bundles == build_from_scratch(opts).bundles
    end

    @tag timeout: 600_000
    test "have the bundles of a build from scratch after client stacktraces changed", %{
      opts: opts
    } do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # Only the clause heads of its private function call :erlang.is_port/1.
      edit_incremental_source(IncrementalBuild.SplitHelper, """
      defmodule Hologram.Test.IncrementalBuild.SplitHelper do
        def text_1, do: text(Process.get(:my_key))

        def text_2, do: "split 2"

        defp text(value) when is_port(value) or is_nil(value), do: "split 1"
      end
      """)

      clause_head_edge? = fn ->
        CallGraph.has_edge?(
          cache_state().call_graph,
          {IncrementalBuild.SplitHelper, :text, 1},
          {:erlang, :is_port, 1}
        )
      end

      Application.put_env(:hologram, :client_stacktraces, true)
      on_record = build_from_scratch(opts)
      assert clause_head_edge?.()

      # Changed in the running VM.
      Application.put_env(:hologram, :client_stacktraces, false)
      changed_off_record = build_incrementally(opts)
      refute clause_head_edge?.()

      # Changed back in a new VM, which finds the dumps made with the setting off.
      Application.put_env(:hologram, :client_stacktraces, true)
      Cache.reset()
      changed_on_record = build_incrementally(opts)
      assert clause_head_edge?.()

      Application.put_env(:hologram, :client_stacktraces, false)
      off_record = build_from_scratch(opts)

      assert list_changed_bundles(changed_off_record, off_record) == []
      assert list_changed_bundles(changed_on_record, on_record) == []
    end

    @tag timeout: 600_000
    test "put what an added broadcast caller compiled from its BEAM file references in the runtime",
         %{opts: opts} do
      restore_initial_build(opts)

      delete_incremental_beam(IncrementalBuild.Broadcaster)
      write_incremental_manifest()
      initial_record = build_incrementally(opts)

      component_mfa = {IncrementalBuild.BroadcastComponent, :template, 0}
      refute component_mfa in initial_record.mfas_by_bundle.runtime

      # Left over, it would keep the compile below from taking the module as an added one.
      refute PLT.member?(cache_state().erlang_info_plt, IncrementalBuild.Broadcaster)
      refute IncrementalBuild.Broadcaster in initial_record.graph.modules

      edit_incremental_source(IncrementalBuild.Broadcaster, broadcaster_source())
      record = build_incrementally(opts)

      assert component_mfa in record.mfas_by_bundle.runtime
      assert PLT.member?(cache_state().erlang_info_plt, IncrementalBuild.Broadcaster)

      scratch_record = build_from_scratch(opts)

      assert component_mfa in scratch_record.mfas_by_bundle.runtime
      assert list_changed_bundles(record, scratch_record) == []
    end

    @tag timeout: 600_000
    test "put what a module compiled from its BEAM file references in the runtime once it's edited to broadcast",
         %{opts: opts} do
      restore_initial_build(opts)

      edit_incremental_source(IncrementalBuild.Broadcaster, """
      defmodule Hologram.Test.IncrementalBuild.Broadcaster do
        def notify, do: :ok
      end
      """)

      initial_record = build_incrementally(opts)

      component_mfa = {IncrementalBuild.BroadcastComponent, :template, 0}
      refute component_mfa in initial_record.mfas_by_bundle.runtime
      refute PLT.member?(cache_state().erlang_info_plt, IncrementalBuild.Broadcaster)

      edit_incremental_source(IncrementalBuild.Broadcaster, broadcaster_source())
      record = build_incrementally(opts)

      assert component_mfa in record.mfas_by_bundle.runtime
      assert PLT.member?(cache_state().erlang_info_plt, IncrementalBuild.Broadcaster)

      scratch_record = build_from_scratch(opts)

      assert component_mfa in scratch_record.mfas_by_bundle.runtime
      assert list_changed_bundles(record, scratch_record) == []
    end

    @tag timeout: 600_000
    test "have the bundles of a build from scratch after a module compiled from its BEAM file is restored",
         %{opts: opts} do
      initial_record = build_from_scratch(opts)

      delete_incremental_beam(IncrementalBuild.SplitHelper)
      write_incremental_manifest()
      build_incrementally(opts)
      refute split_helper_compiled?()

      edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source())
      record = build_incrementally(opts)
      assert split_helper_compiled?()

      built_bundles = [{:page, IncrementalBuild.Page1}, {:page, IncrementalBuild.Page2}]
      assert record.built == expected_built(built_bundles)

      assert_equals_scratch_record(record, initial_record)
    end

    @tag timeout: 600_000
    test "rebuild the page whose client code calls a module that becomes an Ecto repo and stops being one",
         %{opts: opts} do
      test_repo_changes({:page, IncrementalBuild.RepoPage}, opts)
    end

    @tag timeout: 600_000
    test "rebuild the chunk whose code calls a module that becomes an Ecto repo and stops being one",
         %{opts: opts} do
      test_repo_changes({:chunk, [IncrementalBuild.Struct1]}, opts)
    end

    @tag timeout: 600_000
    test "ship a ported function in the runtime only while client code calls it", %{opts: opts} do
      port = {String, :trim, 1}

      initial_record = restore_initial_build(opts)
      assert run(opts) == :ok
      refute port in list_shipped_ports()

      edit_incremental_source(
        IncrementalBuild.Shared,
        shared_source("{String.trim(Process.get(:my_text))}")
      )

      added_record = build_incrementally(opts)
      assert port in list_shipped_ports()
      assert "String.trim/1" in load_chunk_registry_items(opts)[:ported_functions]
      test_registered_ported_functions(opts)
      assert :runtime in list_changed_bundles(added_record, initial_record)

      # Nothing changed, so every bundle is kept.
      write_incremental_manifest()
      unchanged_record = build_incrementally(opts)
      assert unchanged_record.built == expected_built([])
      assert unchanged_record.bundles == added_record.bundles
      test_registered_ported_functions(opts)

      assert list_changed_bundles(added_record, build_from_scratch(opts)) == []

      edit_incremental_source(IncrementalBuild.Shared, shared_source("shared"))
      removed_record = build_incrementally(opts)
      refute port in list_shipped_ports()
      test_registered_ported_functions(opts)

      assert list_changed_bundles(removed_record, initial_record) == []
    end

    # No page reaches the function that makes the call, but its module is in the graph.
    @tag timeout: 600_000
    test "reach the applications a build from scratch does after the only call to another app is added or removed",
         %{opts: opts} do
      initial_record = restore_initial_build(opts)

      app = :hologram_incremental_build_dep
      app_spec = [modules: [:hologram_incremental_build_dep], vsn: ~c"1.2.3"]
      :ok = :application.load({:application, app, app_spec})
      on_exit(fn -> :application.unload(app) end)

      assert run(opts) == :ok
      refute app in initial_record.graph.apps

      edit_incremental_source(IncrementalBuild.SplitHelper, """
      defmodule Hologram.Test.IncrementalBuild.SplitHelper do
        @compile {:no_warn_undefined, :hologram_incremental_build_dep}

        def text_1, do: "split 1"

        def text_2, do: "split 2"

        def text_3, do: :hologram_incremental_build_dep.fun()
      end
      """)

      added_record = build_incrementally(opts)
      assert app in added_record.graph.apps

      edit_incremental_source(IncrementalBuild.SplitHelper, split_helper_source())
      removed_record = build_incrementally(opts)
      refute app in removed_record.graph.apps

      assert list_graph_differences(removed_record, initial_record) == []
      assert list_changed_bundles(removed_record, initial_record) == []
    end

    @tag timeout: 600_000
    test "leave out of the graph an added implementation of a protocol only server code calls", %{
      opts: opts
    } do
      impl = @init_protocol_atom_impl
      on_exit(fn -> unload(impl) end)

      build_from_scratch(opts)

      edit_incremental_source(impl, """
      defimpl Hologram.Test.IncrementalBuild.InitProtocol, for: Atom do
        def text(_value), do: Hologram.Test.IncrementalBuild.AddedHelper.text()
      end
      """)

      record = build_incrementally(opts)
      refute impl in record.graph.modules
      refute IncrementalBuild.AddedHelper in record.graph.modules

      assert_equals_scratch(record, opts)
    end

    @tag timeout: 600_000
    test "have the graph of a build from scratch after a protocol only chunk code calls is removed and restored",
         %{opts: opts} do
      impl = @waiting_protocol_integer_impl
      on_exit(fn -> Enum.each([impl, IncrementalBuild.WaitingProtocol], &unload/1) end)

      edit_incremental_source(IncrementalBuild.WaitingProtocol, waiting_protocol_source())

      edit_incremental_source(impl, """
      defimpl Hologram.Test.IncrementalBuild.WaitingProtocol, for: Integer do
        def text(_value, _task), do: Hologram.Test.IncrementalBuild.AddedHelper.text()
      end
      """)

      edit_struct_impl("Hologram.Test.IncrementalBuild.WaitingProtocol.text(1, 2)")

      initial_record = build_from_scratch(opts)
      assert impl in initial_record.graph.modules

      delete_incremental_beam(IncrementalBuild.WaitingProtocol)
      write_incremental_manifest()
      removed_record = build_incrementally(opts)
      refute impl in removed_record.graph.modules

      assert_equals_scratch(removed_record, opts)

      edit_incremental_source(IncrementalBuild.WaitingProtocol, waiting_protocol_source())
      restored_record = build_incrementally(opts)

      assert list_graph_differences(restored_record, initial_record) == []
      assert list_changed_bundles(restored_record, initial_record) == []
    end

    # The component's beam doesn't move when the attribute becomes a server-only one, but what the
    # client may have of the struct in its clause head does. The clause heads, which only client
    # stacktraces put in a bundle, are rendered from the IR. The edit that drops the component edits it
    # too, so the prop validation builds its IR after the graph dropped it.
    @tag timeout: 600_000
    test "have the bundles of a build from scratch after the entity type of an unused component is edited, with a failed compile in between",
         %{opts: opts} do
      on_exit(fn ->
        Application.delete_env(:hologram, :client_stacktraces)
        Enum.each([IncrementalBuild.EntityComponent, IncrementalBuild.EntityType], &unload/1)
      end)

      Application.put_env(:hologram, :client_stacktraces, true)

      edit_entity_type = fn attribute_opts ->
        edit_incremental_source(IncrementalBuild.EntityType, """
        defmodule Hologram.Test.IncrementalBuild.EntityType do
          use Hologram.Entity

          attribute :text, :string, #{attribute_opts}
        end
        """)
      end

      edit_entity_component = fn text ->
        edit_incremental_source(IncrementalBuild.EntityComponent, """
        defmodule Hologram.Test.IncrementalBuild.EntityComponent do
          use Hologram.Component

          @entity %Hologram.Test.IncrementalBuild.EntityType{}

          def template do
            ~HOLO"{text(Process.get(:my_key))}"
          end

          defp text(@entity), do: "entity"
          defp text(_value), do: "#{text}"
        end
        """)
      end

      using_page_source = page_source("Page1", "<IncrementalBuild.EntityComponent />")

      edit_entity_type.(~s|default: "my secret"|)

      edit_entity_component.("other 1")
      edit_incremental_source(IncrementalBuild.Page1, using_page_source)

      # Listed again, since the setup lists the components before this one exists, and only the
      # listed ones are validated.
      opts = Keyword.put(opts, :component_modules, list_test_components())

      build_from_scratch(opts)
      assert Map.has_key?(cache_state().template_modules, IncrementalBuild.EntityComponent)
      assert page_bundle_js(IncrementalBuild.Page1) =~ "my secret"

      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "no component"))
      edit_entity_component.("other 2")
      failing_opts = Keyword.put(opts, :esbuild_bin_path, Path.join(@tmp_dir, "missing_esbuild"))

      # Failing any earlier would have the next compile load everything from the dumps.
      assert_raise RuntimeError, ~r/^executable not found at .+missing_esbuild$/, fn ->
        run(failing_opts)
      end

      edit_entity_type.(~s|default: "my secret", server_only: true|)
      edit_incremental_source(IncrementalBuild.Page1, using_page_source)
      record = build_incrementally(opts)
      refute page_bundle_js(IncrementalBuild.Page1) =~ "my secret"

      assert_equals_scratch(record, opts)
    end

    # LightPage and Struct1's chunks write a term, which reaches :erl_features, but not the code for
    # the errors of unknown features. Any other code that calls info/1 by its name alone may call the
    # :erl_features of their bundles.
    @tag timeout: 600_000
    test "have the bundles of a build from scratch after a call by name turns an option rule off or on again",
         %{opts: opts} do
      on_exit(fn ->
        Enum.each([IncrementalBuild.LightPage, IncrementalBuild.OtherPage], &unload/1)
      end)

      edit_page = fn name, text_code ->
        IncrementalBuild
        |> Module.safe_concat(name)
        |> edit_incremental_source(waiting_page_source(name, "page", text_code))
      end

      call_by_name = "Process.get(:my_module).info(Process.get(:my_feature))"
      write_term = ~s|IO.iodata_to_binary(:io_lib.format("~w", [1]))|

      struct1_chunk? = fn bundle ->
        match?({:chunk, _types}, bundle) and IncrementalBuild.Struct1 in elem(bundle, 1)
      end

      # Whether LightPage and Struct1's chunks have the code for the errors. Code that other struct
      # types need too is in a chunk they share with Struct1.
      find_error_code = fn record ->
        error_bundles =
          for {bundle, mfas} <- record.mfas_by_bundle,
              {:erl_features, :format_error, 2} in mfas,
              do: bundle

        %{
          chunk?: Enum.any?(error_bundles, struct1_chunk?),
          page?: {:page, IncrementalBuild.LightPage} in error_bundles
        }
      end

      edit_page.("LightPage", "{params.value, #{write_term}}")
      edit_page.("OtherPage", "params.value")
      opts = put_incremental_pages(opts)

      # Nothing names the exception, and only its exception/1 gets the given code.
      edit_exception = fn message_code ->
        edit_incremental_source(IncrementalBuild.QuotaError, """
        defmodule Hologram.Test.IncrementalBuild.QuotaError do
          defexception [:message]

          def exception(_arg), do: %__MODULE__{message: #{message_code}}
        end
        """)
      end

      edit_exception.("nil")
      edit_struct_impl(write_term)

      initial_record = build_from_scratch(opts)
      assert find_error_code.(initial_record) == %{chunk?: false, page?: false}

      # Each edit that adds a call by name, the edit that removes it, and the bundles that get the
      # code meanwhile.
      steps = [
        {fn -> edit_struct_impl(call_by_name <> " <> " <> write_term) end,
         fn -> edit_struct_impl(write_term) end, %{chunk?: true, page?: true}},
        {fn -> edit_exception.(call_by_name) end, fn -> edit_exception.("nil") end,
         %{chunk?: true, page?: true}},
        {fn -> edit_page.("OtherPage", "{params.value, #{call_by_name}}") end,
         fn -> edit_page.("OtherPage", "params.value") end, %{chunk?: true, page?: false}}
      ]

      for {add_call, remove_call, expected} <- steps do
        add_call.()
        added_record = build_incrementally(opts)
        added_scratch_record = build_from_scratch(opts)

        # A build from scratch lists all of its pages, and an incremental one only the ones it built.
        assert find_error_code.(added_scratch_record) == expected
        assert list_changed_bundles(added_record, added_scratch_record) == []
        assert list_graph_differences(added_record, added_scratch_record) == []

        remove_call.()
        removed_record = build_incrementally(opts)
        assert list_changed_bundles(removed_record, initial_record) == []
        assert list_graph_differences(removed_record, initial_record) == []
      end
    end

    @tag timeout: 600_000
    test "have the bundles of a build from scratch after a protocol implementation starts or stops waiting for a task",
         %{opts: opts} do
      write_waiting_sources("IncrementalBuild.WaitingProtocol.text(params.value, params.task)")
      opts = put_incremental_pages(opts)

      initial_record = build_from_scratch(opts)

      # The second edit changes the body of an implementation that keeps waiting.
      impl_codes = ["Task.await(task)", "{:edited, Task.await(task)}", "{:plain, task}"]

      records =
        Enum.map(impl_codes, fn impl_code ->
          edit_waiting_protocol_impl(impl_code)
          build_incrementally(opts)
        end)

      # A protocol's dispatcher always counts as able to pause, so no edit changes the page's bundle. The
      # runtime has the port of Task.await/1 only while the implementation calls it, so it's built for the
      # edits that add and remove the call.
      chunk = {:chunk, [IncrementalBuild.Struct1]}

      assert Enum.map(records, & &1.built) == [
               expected_built([:runtime, chunk]),
               expected_built([chunk]),
               expected_built([:runtime, chunk])
             ]

      changed_bundles =
        impl_codes
        |> Enum.drop(-1)
        |> Enum.zip(records)
        |> Enum.map(fn {impl_code, record} ->
          edit_waiting_protocol_impl(impl_code)
          list_changed_bundles(record, build_from_scratch(opts))
        end)

      assert changed_bundles == [[], []]

      # The last edit undoes the first.
      restored_record = List.last(records)
      assert list_changed_bundles(restored_record, initial_record) == []
    end

    @tag timeout: 600_000
    test "have the bundles of a build from scratch after a protocol's only implementation starts or stops being able to pause",
         %{opts: opts} do
      write_pausing_sources()
      opts = put_incremental_pages(opts)

      initial_record = build_from_scratch(opts)

      protocol_mfa = {IncrementalBuild.PausingProtocol, :text, 1}
      page = {:page, IncrementalBuild.PausingPage}

      assert protocol_mfa in initial_record.mfas_by_bundle.runtime
      refute protocol_mfa in initial_record.mfas_by_bundle[page]

      edit_pausing_protocol_impl("value.(:text)")
      edited_record = build_incrementally(opts)

      edit_pausing_protocol_impl("{value}")
      restored_record = build_incrementally(opts)
      assert list_changed_bundles(restored_record, initial_record) == []

      edit_pausing_protocol_impl("value.(:text)")
      assert list_changed_bundles(edited_record, build_from_scratch(opts)) == []
    end

    @tag timeout: 600_000
    test "have the bundles of a build from scratch after a function a page calls starts or stops calling a fun",
         %{opts: opts} do
      on_exit(fn ->
        Enum.each([IncrementalBuild.PausingPage, IncrementalBuild.PausingHelper], &unload/1)
      end)

      edit_helper = fn text_code ->
        edit_incremental_source(IncrementalBuild.PausingHelper, """
        defmodule Hologram.Test.IncrementalBuild.PausingHelper do
          def text(value), do: #{text_code}
        end
        """)
      end

      edit_helper.("{value}")

      # The params are passed whole, since params.value can be a call of a module's function, which
      # would make the action pausable whatever the helper does.
      edit_incremental_source(
        IncrementalBuild.PausingPage,
        waiting_page_source(
          "PausingPage",
          "pausing",
          "IncrementalBuild.PausingHelper.text(params)"
        )
      )

      opts = put_incremental_pages(opts)
      page = {:page, IncrementalBuild.PausingPage}

      # Whether the page's bundle has the helper and the action that calls it as pausable functions.
      find_pausable = fn ->
        js = bundle_js(page)

        %{
          action?:
            defined_in_minified?(
              js,
              "definePausableFunction",
              IncrementalBuild.PausingPage,
              "action",
              3
            ),
          helper?:
            defined_in_minified?(
              js,
              "definePausableFunction",
              IncrementalBuild.PausingHelper,
              "text",
              1
            )
        }
      end

      initial_record = build_from_scratch(opts)
      assert find_pausable.() == %{action?: false, helper?: false}

      edit_helper.("value.(:text)")
      edited_record = build_incrementally(opts)
      assert find_pausable.() == %{action?: true, helper?: true}
      assert edited_record.built == expected_built([page])

      edit_helper.("{value}")
      restored_record = build_incrementally(opts)
      assert find_pausable.() == %{action?: false, helper?: false}
      assert list_changed_bundles(restored_record, initial_record) == []

      edit_helper.("value.(:text)")
      assert list_changed_bundles(edited_record, build_from_scratch(opts)) == []
    end

    test "load the file system only on a page while its client code reads files", %{opts: opts} do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      waiting_page = {:page, IncrementalBuild.WaitingPage}

      put_page = fn text_code ->
        edit_incremental_source(
          IncrementalBuild.WaitingPage,
          waiting_page_source("WaitingPage", "page", text_code)
        )
      end

      list_loading_pages = fn page_opts ->
        # Code that reads only whole files doesn't need the classes for open files.
        refute waiting_page in list_open_file_loaders(page_opts)

        for {:page, _page_module} = key <- list_file_system_loaders(page_opts), do: key
      end

      put_page.("params.path")
      page_opts = put_incremental_pages(opts)

      initial_record = build_from_scratch(page_opts)
      assert list_loading_pages.(page_opts) == []

      put_page.("File.read(params.path)")
      added_record = build_incrementally(page_opts)
      assert list_loading_pages.(page_opts) == [waiting_page]
      assert added_record.bundles.runtime == initial_record.bundles.runtime

      # The page is kept, in the same VM and in a new one.
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited"))
      kept_record = build_incrementally(page_opts)
      assert kept_record.built == expected_built([{:page, IncrementalBuild.Page1}])
      assert list_loading_pages.(page_opts) == [waiting_page]

      Cache.reset()
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited again"))
      restarted_record = build_incrementally(page_opts)
      assert restarted_record.built == expected_built([{:page, IncrementalBuild.Page1}])
      assert list_loading_pages.(page_opts) == [waiting_page]

      put_page.("params.path")
      removed_record = build_incrementally(page_opts)
      assert list_loading_pages.(page_opts) == []
      assert removed_record.bundles.runtime == initial_record.bundles.runtime
    end

    @tag timeout: 600_000
    test "load the classes for open files only on a page while its client code opens files", %{
      opts: opts
    } do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      waiting_page = {:page, IncrementalBuild.WaitingPage}

      put_page = fn text_code ->
        edit_incremental_source(
          IncrementalBuild.WaitingPage,
          waiting_page_source("WaitingPage", "page", text_code)
        )
      end

      # The pages that load the file system, and the ones that load the classes for open files.
      list_loading_pages = fn page_opts ->
        for loaders <- [list_file_system_loaders(page_opts), list_open_file_loaders(page_opts)] do
          Enum.filter(loaders, &match?({:page, _page_module}, &1))
        end
      end

      put_page.("File.read(params.path)")
      page_opts = put_incremental_pages(opts)

      initial_record = build_from_scratch(page_opts)
      assert list_loading_pages.(page_opts) == [[waiting_page], []]

      put_page.("Enum.to_list(File.stream!(params.path))")
      opening_record = build_incrementally(page_opts)
      assert list_loading_pages.(page_opts) == [[waiting_page], [waiting_page]]
      assert opening_record.bundles.runtime == initial_record.bundles.runtime

      # The page is kept, in the same VM and in a new one.
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited"))
      kept_record = build_incrementally(page_opts)
      assert kept_record.built == expected_built([{:page, IncrementalBuild.Page1}])
      assert list_loading_pages.(page_opts) == [[waiting_page], [waiting_page]]

      Cache.reset()
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited again"))
      restarted_record = build_incrementally(page_opts)
      assert restarted_record.built == expected_built([{:page, IncrementalBuild.Page1}])
      assert list_loading_pages.(page_opts) == [[waiting_page], [waiting_page]]

      # The page's own code opens the file here, and not the chunk of a type it uses.
      put_page.("File.open(params.path, [:raw])")
      build_incrementally(page_opts)
      assert list_loading_pages.(page_opts) == [[waiting_page], [waiting_page]]
      assert :open_file in page_state(IncrementalBuild.WaitingPage).chunk_types

      put_page.("File.read(params.path)")
      reading_record = build_incrementally(page_opts)
      assert list_loading_pages.(page_opts) == [[waiting_page], []]
      assert reading_record.bundles.runtime == initial_record.bundles.runtime
    end

    # The client opens only raw files, so nothing needs the process of an open file, nor the code that
    # prints the terms written to it.
    @tag timeout: 600_000
    test "build the page of a file stream without the code of files opened with a process", %{
      opts: opts
    } do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      edit_incremental_source(
        IncrementalBuild.WaitingPage,
        waiting_page_source("WaitingPage", "page", "Enum.to_list(File.stream!(params.path))")
      )

      build_from_scratch(put_incremental_pages(opts))

      chunks_js =
        for {_signature, info} <- cache_state().chunks.bundle_infos,
            do: File.read!(info.static_bundle_path)

      page_js = bundle_js({:page, IncrementalBuild.WaitingPage})

      defined? = fn module, function, arity ->
        Enum.any?([page_js | chunks_js], fn js ->
          defined_in_minified?(js, "defineErlangFunction", module, function, arity) or
            defined_in_minified?(js, "definePausableFunction", module, function, arity)
        end)
      end

      assert defined?.(:raw_file_io_list, "open_layer", 3)
      refute defined?.(:file_io_server, "start", 3)
      refute page_js =~ "io_lib_pretty"
    end

    # File.Stream's implementation of Enumerable reads the file's info, and opens the file.
    @tag timeout: 600_000
    test "load the file scripts with a file stream's chunk, and not on the page whose server code makes the stream and reads files",
         %{opts: opts} do
      restore_initial_build(opts)

      edit_incremental_source(
        IncrementalBuild.Page1,
        page_source("Page1", "page", """
        def init(_params, component, _server) do
          put_state(component, lines: File.stream!("my_file"), text: File.read!("my_file"))
        end
        """)
      )

      build_incrementally(opts)

      for loaders <- [list_file_system_loaders(opts), list_open_file_loaders(opts)] do
        assert {:type, File.Stream} in loaders
        refute {:page, IncrementalBuild.Page1} in loaders
      end
    end

    # No page names the struct, and it isn't one of the app's own, so a value of it can only come
    # from code the build doesn't follow.
    @tag timeout: 600_000
    test "load the file system with the chunk of a struct whose implementation reads files", %{
      opts: opts
    } do
      restore_initial_build(opts)
      build_incrementally(opts)
      refute {:type, IncrementalBuild.Struct1} in list_file_system_loaders(opts)

      edit_struct_impl(~s|File.read!("my_file")|)
      build_incrementally(opts)

      loaders = list_file_system_loaders(opts)
      assert {:type, IncrementalBuild.Struct1} in loaders
      refute {:type, IncrementalBuild.Struct1} in list_open_file_loaders(opts)
      refute Enum.any?(loaders, &match?({:page, _page_module}, &1))

      # The chunk is kept.
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited"))
      build_incrementally(opts)
      assert list_file_system_loaders(opts) == loaders
    end

    # The function in the runtime reads files, so any page's code can.
    @tag timeout: 600_000
    test "load the file system on every page when the runtime reads files", %{opts: opts} do
      restore_initial_build(opts)
      build_incrementally(opts)

      [runtime_mfa | _mfas] = cache_state().runtime.mfas
      CallGraph.add_edge(cache_state().call_graph, runtime_mfa, {:file, :read_file, 1})
      edit_incremental_source(IncrementalBuild.Page1, page_source("Page1", "edited"))
      build_incrementally(opts)

      assert {:file, :read_file, 1} in cache_state().runtime.mfas

      pages = for {:page, page_module} <- list_file_system_loaders(opts), do: page_module
      assert Enum.sort(pages) == Enum.sort(opts[:page_modules])
    end

    # The page in the build doesn't name the schema, so only its chunk can hold the function.
    @tag timeout: 600_000
    test "change the reflection functions in a schema's chunk after a page starts or stops calling them",
         %{opts: opts} do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      put_page = fn text_code ->
        edit_incremental_source(
          IncrementalBuild.WaitingPage,
          waiting_page_source("WaitingPage", "page", text_code)
        )
      end

      put_page.("params.schema")

      # The other pages call the functions already.
      page_opts = Keyword.put(opts, :page_modules, [IncrementalBuild.WaitingPage])

      initial_record = build_from_scratch(page_opts)
      assert list_schema_chunk_functions(initial_record) == []

      put_page.("params.schema.__changeset__()")
      added_record = build_incrementally(page_opts)
      assert list_schema_chunk_functions(added_record) == [__changeset__: 0]

      put_page.("params.schema")
      removed_record = build_incrementally(page_opts)
      assert list_schema_chunk_functions(removed_record) == []
      assert list_changed_bundles(removed_record, initial_record) == []

      put_page.("params.schema.__changeset__()")
      assert list_changed_bundles(added_record, build_from_scratch(page_opts)) == []
    end

    # The broadcast puts the component's client functions in the runtime bundle, so the page's bundle
    # has none of them. The component's init/3 calls the helper, which only runs on the server.
    @tag timeout: 600_000
    test "change the reflection functions of a page when server code of a component in the runtime starts or stops naming a schema",
         %{opts: opts} do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      put_helper = fn code ->
        edit_incremental_source(IncrementalBuild.AddedHelper, """
        defmodule Hologram.Test.IncrementalBuild.AddedHelper do
          def text, do: #{code}
        end
        """)
      end

      put_helper.(~s'"added"')

      edit_incremental_source(IncrementalBuild.BroadcastComponent, """
      defmodule Hologram.Test.IncrementalBuild.BroadcastComponent do
        use Hologram.Component

        def init(_props, component, _server) do
          put_state(component, :value, Hologram.Test.IncrementalBuild.AddedHelper.text())
        end

        def template do
          ~HOLO"broadcast"
        end
      end
      """)

      edit_incremental_source(IncrementalBuild.WaitingPage, """
      defmodule Hologram.Test.IncrementalBuild.WaitingPage do
        use Hologram.Page

        route "/hologram-test-incremental-build-waitingpage"

        layout Hologram.Test.IncrementalBuild.Layout

        def init(_params, component, _server) do
          put_state(component, :module, Hologram.Test.IncrementalBuild.BroadcastComponent)
        end

        def template do
          ~HOLO"page"
        end

        def action(:show, params, component) do
          put_state(component, :value, params.schema.__changeset__())
        end
      end
      """)

      page_opts = Keyword.put(opts, :page_modules, [IncrementalBuild.WaitingPage])
      page_key = {:page, IncrementalBuild.WaitingPage}
      mfa = {@reflection_schema, :__changeset__, 0}
      schema_code = inspect(@reflection_schema)

      initial_record = build_from_scratch(page_opts)
      refute mfa in initial_record.mfas_by_bundle[page_key]

      refute Enum.any?(initial_record.mfas_by_bundle[page_key], fn {module, _function, _arity} ->
               module == IncrementalBuild.BroadcastComponent
             end)

      put_helper.(schema_code)
      added_record = build_incrementally(page_opts)
      assert mfa in added_record.mfas_by_bundle[page_key]

      put_helper.(~s'"added"')
      removed_record = build_incrementally(page_opts)
      refute mfa in removed_record.mfas_by_bundle[page_key]
      assert list_changed_bundles(removed_record, initial_record) == []

      put_helper.(schema_code)
      assert list_changed_bundles(added_record, build_from_scratch(page_opts)) == []
    end

    # The runtime holds the function that names the component, so the page doesn't count the component
    # as its own. When the function leaves the runtime, the page does, with the same functions in its
    # bundle: the runtime still holds the component's, since a broadcast names it too. The edit after
    # that only touches server code the component calls.
    @tag timeout: 600_000
    test "change the reflection functions of a page after a function that names a component leaves the runtime",
         %{opts: opts} do
      on_exit(fn ->
        unload(IncrementalBuild.NamedComponent)
        unload(IncrementalBuild.NamingHelper)
        unload(IncrementalBuild.WaitingPage)
      end)

      edit_incremental_source(IncrementalBuild.NamedComponent, """
      defmodule Hologram.Test.IncrementalBuild.NamedComponent do
        use Hologram.Component

        def init(_props, component, _server) do
          put_state(component, :value, Hologram.Test.IncrementalBuild.AddedHelper.text())
        end

        def template do
          ~HOLO"named"
        end
      end
      """)

      edit_incremental_source(IncrementalBuild.NamingHelper, """
      defmodule Hologram.Test.IncrementalBuild.NamingHelper do
        def component, do: Hologram.Test.IncrementalBuild.NamedComponent
      end
      """)

      edit_incremental_source(
        IncrementalBuild.BroadcastComponent,
        broadcast_component_source("{Hologram.Test.IncrementalBuild.NamingHelper.component()}")
      )

      edit_incremental_source(IncrementalBuild.Broadcaster, """
      defmodule Hologram.Test.IncrementalBuild.Broadcaster do
        alias Hologram.Test.IncrementalBuild.BroadcastComponent
        alias Hologram.Test.IncrementalBuild.NamedComponent

        def notify do
          Hologram.Realtime.broadcast_action(:channel, :show, %{
            component: BroadcastComponent,
            other_component: NamedComponent
          })
        end
      end
      """)

      edit_incremental_source(IncrementalBuild.WaitingPage, """
      defmodule Hologram.Test.IncrementalBuild.WaitingPage do
        use Hologram.Page

        route "/hologram-test-incremental-build-waitingpage"

        layout Hologram.Test.IncrementalBuild.Layout

        def init(_params, component, _server) do
          put_state(component, :module, Hologram.Test.IncrementalBuild.NamingHelper.component())
        end

        def template do
          ~HOLO"page"
        end

        def action(:show, params, component) do
          put_state(component, :value, params.schema.__changeset__())
        end
      end
      """)

      page_opts = Keyword.put(opts, :page_modules, [IncrementalBuild.WaitingPage])
      page_key = {:page, IncrementalBuild.WaitingPage}
      component_mfa = {IncrementalBuild.NamedComponent, :template, 0}
      helper_mfa = {IncrementalBuild.NamingHelper, :component, 0}
      schema_mfa = {@reflection_schema, :__changeset__, 0}

      initial_record = build_from_scratch(page_opts)
      assert component_mfa in initial_record.mfas_by_bundle.runtime
      assert helper_mfa in initial_record.mfas_by_bundle.runtime
      refute schema_mfa in initial_record.mfas_by_bundle[page_key]

      edit_incremental_source(
        IncrementalBuild.BroadcastComponent,
        broadcast_component_source("broadcast")
      )

      left_record = build_incrementally(page_opts)
      assert component_mfa in left_record.mfas_by_bundle.runtime
      refute helper_mfa in left_record.mfas_by_bundle.runtime
      assert left_record.mfas_by_bundle[page_key] == initial_record.mfas_by_bundle[page_key]

      edit_incremental_source(IncrementalBuild.AddedHelper, """
      defmodule Hologram.Test.IncrementalBuild.AddedHelper do
        def text, do: #{inspect(@reflection_schema)}
      end
      """)

      added_record = build_incrementally(page_opts)
      assert schema_mfa in added_record.mfas_by_bundle[page_key]
      assert list_changed_bundles(added_record, build_from_scratch(page_opts)) == []
    end

    # Nothing names the exception, so only a function that broadcasts what it's given can bring it to
    # the page, whose own listing stays as it was. The message/1 of a broadcast exception among the
    # fixtures calls __schema__/2 in every build here.
    @tag timeout: 600_000
    test "put in a schema's chunk the function the message/1 of an exception calls when the app defines the exception",
         %{opts: opts} do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      edit_incremental_source(
        IncrementalBuild.WaitingPage,
        waiting_page_source("WaitingPage", "page", "Exception.message(params.error)")
      )

      page_opts = Keyword.put(opts, :page_modules, [IncrementalBuild.WaitingPage])
      own_opts = Keyword.put(page_opts, :own_apps, [@incremental_app])

      initial_record = build_from_scratch(own_opts)
      assert list_schema_chunk_functions(initial_record) == [__schema__: 2]

      edit_incremental_source(IncrementalBuild.QuotaError, """
      defmodule Hologram.Test.IncrementalBuild.QuotaError do
        defexception [:schema]

        def message(error), do: inspect(error.schema.__changeset__())
      end
      """)

      own_record = build_incrementally(own_opts)
      assert list_schema_chunk_functions(own_record) == [__changeset__: 0, __schema__: 2]

      page_key = {:page, IncrementalBuild.WaitingPage}
      assert own_record.mfas_by_bundle[page_key] == initial_record.mfas_by_bundle[page_key]
      assert own_record.bundles[page_key] == initial_record.bundles[page_key]
      refute IncrementalBuild.QuotaError in cache_state().chunks.gate_held_types

      # The same exception as a dependency's, on an unchanged graph.
      dependency_record = build_incrementally(page_opts)
      assert list_schema_chunk_functions(dependency_record) == [__schema__: 2]

      scratch_record = build_from_scratch(own_opts)
      assert list_changed_bundles(own_record, scratch_record) == []
      assert scratch_record.mfas_by_bundle[page_key] == initial_record.mfas_by_bundle[page_key]
    end

    # Neither the page nor broadcasting code names the struct.
    @tag timeout: 600_000
    test "put in a schema's chunk the function the implementation for a struct calls when the app defines the struct",
         %{opts: opts} do
      on_exit(fn -> unload(IncrementalBuild.WaitingPage) end)

      edit_struct_impl("inspect(Process.get(:schema).__changeset__())")

      edit_incremental_source(
        IncrementalBuild.WaitingPage,
        waiting_page_source("WaitingPage", "page", "to_string(params.value)")
      )

      page_opts = Keyword.put(opts, :page_modules, [IncrementalBuild.WaitingPage])

      dependency_record = build_from_scratch(page_opts)
      assert list_schema_chunk_functions(dependency_record) == []

      own_record =
        page_opts
        |> Keyword.put(:own_apps, [@incremental_app])
        |> build_from_scratch()

      assert list_schema_chunk_functions(own_record) == [__changeset__: 0]

      page_key = {:page, IncrementalBuild.WaitingPage}
      assert own_record.mfas_by_bundle[page_key] == dependency_record.mfas_by_bundle[page_key]
      refute IncrementalBuild.Struct1 in cache_state().chunks.gate_held_types
    end

    # The page prints a value, and only the implementation for the struct it names calls the protocol.
    # The entity type the protocol is implemented for reaches the page in the rows its query includes,
    # and neither the page nor broadcasting code names it.
    @tag timeout: 600_000
    test "put in a schema's chunk the function an implementation for a synced row calls when only another implementation dispatches it",
         %{opts: opts} do
      on_exit(fn ->
        Enum.each(
          [
            IncrementalBuild.WaitingPage,
            @waiting_protocol_entity_impl,
            IncrementalBuild.WaitingProtocol
          ],
          &unload/1
        )
      end)

      edit_incremental_source(IncrementalBuild.WaitingProtocol, waiting_protocol_source())

      edit_incremental_source(@waiting_protocol_entity_impl, """
      defimpl Hologram.Test.IncrementalBuild.WaitingProtocol, for: #{inspect(ImplEntity7)} do
        def text(entity, _task), do: entity.label.__changeset__()
      end
      """)

      edit_struct_impl(
        "Hologram.Test.IncrementalBuild.WaitingProtocol.text(Process.get(:entity), nil)"
      )

      edit_incremental_source(IncrementalBuild.WaitingPage, """
      defmodule Hologram.Test.IncrementalBuild.WaitingPage do
        use Hologram.Page
        use Hologram.DB

        route "/hologram-test-incremental-build-waitingpage"

        layout Hologram.Test.IncrementalBuild.Layout

        derived :rows, [#{inspect(ImplEntity6)}], fn ->
          include(#{inspect(ImplEntity6)}, target)
        end

        def template do
          ~HOLO"page"
        end

        def action(:show, params, component) do
          %{component | state: {Hologram.Test.IncrementalBuild.Struct1, to_string(params.value)}}
        end
      end
      """)

      record =
        opts
        |> Keyword.put(:page_modules, [IncrementalBuild.WaitingPage])
        |> build_from_scratch()

      %{chunks: chunks} = cache_state()

      assert ImplEntity7 in chunks.gate_held_types
      refute ImplEntity7 in chunks.held_types

      assert list_schema_chunk_functions(record) == [__changeset__: 0]
    end
  end
end
