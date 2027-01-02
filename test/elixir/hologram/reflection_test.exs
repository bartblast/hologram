defmodule Hologram.ReflectionTest do
  use Hologram.Test.BasicCase, async: false
  import Hologram.Reflection

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Test.EctoRepo
  alias Hologram.Test.Fixtures.Entity
  alias Hologram.Test.Fixtures.Job
  alias Hologram.Test.Fixtures.Policy
  alias Hologram.Test.Fixtures.Reflection.Module1
  alias Hologram.Test.Fixtures.Reflection.Module2
  alias Hologram.Test.Fixtures.Reflection.Module3
  alias Hologram.Test.Fixtures.Reflection.Module4
  alias Hologram.Test.Fixtures.Reflection.Module7
  alias Hologram.Test.Fixtures.Reflection.Module8
  alias Hologram.Test.Fixtures.Reflection.Module9
  alias Hologram.Test.Fixtures.Role

  # Reproduces the way some Erlang libraries (e.g. luerl) name their modules with an
  # "Elixir." prefix for interop. Such modules are compiled by the Erlang compiler, so
  # they lack the __info__/1 function that the Elixir compiler injects, and must not be
  # treated as Elixir modules.
  defp build_elixir_named_erlang_module do
    {module, binary} = compile_elixir_named_erlang_module()
    {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    module
  end

  defp compile_elixir_named_erlang_module do
    module = Hologram.Test.Fixtures.Reflection.ErlangModuleWithElixirName

    sources = [
      "-module('#{module}').",
      "-export([my_fun/0]).",
      "my_fun() -> my_value."
    ]

    forms =
      Enum.map(sources, fn source ->
        charlist = String.to_charlist(source)
        :merl.quote(charlist)
      end)

    {:ok, ^module, binary} = :compile.forms(forms, [:debug_info])

    {module, binary}
  end

  # Error pages are compiled inline rather than from file fixtures, because file fixtures would be
  # error pages of the app the compile.hologram Mix task tests compile.
  defp compile_error_page(name, status) do
    compile_with_debug_info("""
    defmodule Hologram.Test.Fixtures.Reflection.#{name} do
      use Hologram.ErrorPage

      status #{status}

      layout Hologram.Test.Fixtures.LayoutFixture

      @impl Page
      def template, do: ~HOLO""
    end
    """)
  end

  defp compile_to_digest(code) do
    beam_info(compile_with_debug_info(code)).digest
  end

  # Code compiled inside the test run carries no debug info unless asked for, and a beam
  # without a Dbgi chunk has the same digest for any source and no literals to read.
  defp compile_with_debug_info(code) do
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    try do
      [{module, bytecode}] = Code.compile_string(code)
      :code.purge(module)
      :code.delete(module)
      bytecode
    after
      Code.put_compiler_option(:debug_info, debug_info?)
    end
  end

  defp in_umbrella_with_deps(dir, app, post_config, fun) do
    project_dir = Path.join([@fixtures_dir, "umbrella_with_deps", dir])

    # Nested in Hologram's own project, Mix would look the project up in Hologram's deps and find none.
    Mix.ProjectStack.on_clean_slate(fn ->
      Mix.Project.in_project(app, project_dir, post_config, fn _module -> fun.() end)
    end)
  end

  defp load_app_depending_on_hologram(app) do
    spec =
      {:application, app,
       applications: [:hologram],
       description: ~c"fixture",
       modules: [],
       registered: [],
       vsn: ~c"0.0.0"}

    :ok = :application.load(spec)

    on_exit(fn -> :application.unload(app) end)
  end

  # A real application that holds a model depends on Hologram, and the entity and role listings
  # read only the applications that reach it.
  defp load_app_with_modules(app, modules, deps \\ [:hologram]) do
    spec =
      {:application, app,
       applications: deps,
       description: ~c"fixture",
       modules: modules,
       registered: [],
       vsn: ~c"0.0.0"}

    :ok = :application.load(spec)

    on_exit(fn -> :application.unload(app) end)
  end

  defp otp_app_root_in_app(app) do
    umbrella_dir = Path.join(@fixtures_dir, "umbrella")

    Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: app], fn _module ->
      otp_app_root()
    end)
  end

  # Puts the key back as it was before the test, set or not.
  defp put_env_with_cleanup(app, key, value) do
    previous = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case previous do
        {:ok, previous_value} -> Application.put_env(app, key, previous_value)
        :error -> Application.delete_env(app, key)
      end
    end)
  end

  # Names a dir that is not called "consolidated" as the project's consolidation dir, with the
  # :consolidation_path option, off the code path and holding one beam, and puts the project back
  # when the test exits. Returns the dir. The listing reads only the file names, so the beam needs
  # no content.
  defp put_named_consolidation_dir(tmp_subdir) do
    dir = Path.join([tmp_dir(), "tests", "reflection", tmp_subdir, "protocols"])
    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    dir
    |> Path.join("Elixir.Hologram.Test.Fixtures.Reflection.ConsolidatedModule.beam")
    |> File.write!("")

    project = Mix.Project.pop()
    config = Keyword.put(project.config, :consolidation_path, dir)
    Mix.ProjectStack.push(project.name, config, project.file)

    on_exit(fn ->
      Mix.Project.pop()
      Mix.ProjectStack.push(project.name, project.config, project.file)
    end)

    refute String.to_charlist(dir) in :code.get_path()

    dir
  end

  # Takes Mix's consolidation dir off the code path, as it is during mix compile until Mix puts it there,
  # and puts it back when the test exits. Returns the dir.
  defp take_consolidation_dir_off_code_path do
    consolidation_dir = Path.expand(Mix.Project.consolidation_path())

    # The test build consolidates protocols.
    assert File.dir?(consolidation_dir)

    Code.delete_path(consolidation_dir)
    on_exit(fn -> Code.prepend_path(consolidation_dir) end)

    refute String.to_charlist(consolidation_dir) in :code.get_path()

    consolidation_dir
  end

  # Leaves the beam on a code path added for the test, so that the module exists on disk only.
  defp write_unloaded_beam(module, tmp_subdir, bytecode) do
    ebin_dir = Path.join([tmp_dir(), "tests", "reflection", tmp_subdir, "ebin"])
    ebin_dir_charlist = String.to_charlist(ebin_dir)
    beam_path = Path.join(ebin_dir, "#{module}.beam")
    File.mkdir_p!(ebin_dir)
    File.write!(beam_path, bytecode)
    true = :code.add_path(ebin_dir_charlist)

    on_exit(fn ->
      :code.del_path(ebin_dir_charlist)
      :code.purge(module)
      :code.delete(module)
    end)
  end

  # Compiles the module, unloads it, and leaves its beam on disk only.
  defp write_unloaded_module(module, tmp_subdir, body) do
    [{^module, bytecode}] = Code.compile_string("defmodule #{inspect(module)} do #{body} end")
    :code.purge(module)
    :code.delete(module)
    write_unloaded_beam(module, tmp_subdir, bytecode)
  end

  # Compiles the module, unloads it, and leaves its beam in the given application's ebin directory
  # only, so that a listing of that application's beams finds it while the VM does not hold it.
  defp write_unloaded_module_to_ebin(module, app, body) do
    [{^module, bytecode}] = Code.compile_string("defmodule #{inspect(module)} do #{body} end")
    :code.purge(module)
    :code.delete(module)

    beam_path = Path.join([:code.lib_dir(app), "ebin", "#{module}.beam"])
    File.write!(beam_path, bytecode)

    on_exit(fn ->
      File.rm!(beam_path)
      :code.purge(module)
      :code.delete(module)
    end)
  end

  describe "alias?/1" do
    test "atom which is an alias" do
      assert alias?(Calendar.ISO)
    end

    test "atom which is not an alias" do
      refute alias?(:abc)
    end

    test "non-atom" do
      refute alias?(123)
    end
  end

  describe "beam_info/1" do
    test "beam file path of a plain module" do
      beam_path = :code.which(Module1)
      %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)

      assert %{
               digest: digest,
               mtime: ^mtime,
               size: ^size,
               page?: false,
               component?: false,
               entity?: false,
               policy?: false,
               role?: false,
               migration?: false,
               lazy_entity?: false,
               user_entity?: false,
               protocol?: false,
               protocol_implementation?: false,
               struct?: false,
               exception?: false,
               blame?: false,
               ecto_schema?: false,
               js_imports?: false,
               broadcast_caller?: false,
               operation_asker?: false,
               source_path: source_path,
               layout_module: nil,
               route: nil,
               error_statuses: nil,
               protocol_functions: nil,
               implementation_for: nil,
               implemented_protocol: nil,
               query_stages?: false,
               otp_callbacks: [],
               child_spec?: false,
               ecto_repo?: false,
               server_only_functions: [],
               time_zone_database?: false
             } = beam_info(beam_path)

      assert is_integer(digest)
      assert String.ends_with?(source_path, "test/elixir/support/fixtures/reflection/module_1.ex")
    end

    test "module with JS imports" do
      module = Hologram.Test.Fixtures.Compiler.Module12

      assert %{js_imports?: true} = beam_info(:code.which(module))
    end

    test "module calling a broadcast function" do
      module = Hologram.Test.Fixtures.Controller.Module6

      assert %{broadcast_caller?: true} = beam_info(:code.which(module))
    end

    test "module asking about an entity operation" do
      module = Hologram.Test.Fixtures.Page.Module11

      assert %{operation_asker?: true} = beam_info(:code.which(module))
    end

    test "module asking about an entity operation with can?/4" do
      bytecode =
        compile_with_debug_info("""
        defmodule Hologram.Test.Fixtures.Reflection.OperationAsker do
          def ask(user, entity), do: Hologram.Auth.can?(user, :read, entity, [])
        end
        """)

      assert %{operation_asker?: true} = beam_info(bytecode)
    end

    test "module calling a query stage" do
      module = Hologram.Test.Fixtures.Compiler.QueryChains.Module7

      assert %{query_stages?: true} = beam_info(:code.which(module))
    end

    test "module calling a query stage only in a module attribute" do
      bytecode =
        compile_with_debug_info("""
        defmodule QueryInAttribute do
          import Hologram.Query

          @recent take(Hologram.Test.Fixtures.Entity.Module2, 5)

          def recent, do: @recent
        end
        """)

      assert %{query_stages?: true} = beam_info(bytecode)
    end

    test "module calling a query stage, compiled without debug info" do
      bytecode =
        compile_with_debug_info("""
        defmodule QueryWithoutDebugInfo do
          @compile {:debug_info, false}

          import Hologram.Query

          def recent, do: take(Hologram.Test.Fixtures.Entity.Module2, 5)
        end
        """)

      assert %{query_stages?: false} = beam_info(bytecode)
    end

    test "module that uses GenServer" do
      bytecode =
        compile_with_debug_info("""
        defmodule Hologram.Test.Fixtures.Reflection.GenServerModule do
          use GenServer

          def init(arg), do: {:ok, arg}

          def handle_continue(_arg, state), do: {:noreply, state}
        end
        """)

      # The functions that the module doesn't define are the defaults of use GenServer.
      assert %{
               otp_callbacks: [
                 handle_call: 3,
                 handle_cast: 2,
                 handle_continue: 2,
                 handle_info: 2,
                 init: 1,
                 terminate: 2
               ],
               child_spec?: true
             } = beam_info(bytecode)
    end

    test "module with two OTP behaviours and no child_spec/1" do
      code = """
      defmodule Hologram.Test.Fixtures.Reflection.TwoOtpBehavioursModule do
        @behaviour Supervisor
        @behaviour :gen_statem

        def init(arg), do: arg

        def callback_mode, do: :state_functions

        def open(_type, _event, data), do: {:keep_state, data}
      end
      """

      # The compiler warns that both behaviours define init/1.
      {bytecode, _warnings} =
        ExUnit.CaptureIO.with_io(:stderr, fn -> compile_with_debug_info(code) end)

      assert %{otp_callbacks: [callback_mode: 0, init: 1, open: 3], child_spec?: false} =
               beam_info(bytecode)
    end

    test "module with child_spec/1 and no OTP behaviour" do
      assert %{otp_callbacks: [], child_spec?: true} = beam_info(:code.which(Task))
    end

    test "Ecto repo" do
      assert %{ecto_repo?: true, server_only_functions: functions} =
               beam_info(:code.which(EctoRepo))

      assert {:all, 1} in functions
      refute {:config, 0} in functions
    end

    test "module of a database client" do
      assert %{ecto_repo?: false, server_only_functions: functions} =
               beam_info(:code.which(Postgrex))

      assert {:query, 3} in functions
      refute {:__info__, 1} in functions
    end

    test "source path is the one the loaded module reports" do
      assert beam_info(:code.which(Module1)).source_path == source_path(Module1)
      assert beam_info(:code.which(Enum)).source_path == source_path(Enum)
    end

    test "page module" do
      assert %{
               page?: true,
               component?: false,
               layout_module: Module4,
               route: "/hologram-test-fixtures-commons-reflection-module2",
               error_statuses: nil
             } = beam_info(:code.which(Module2))
    end

    test "page module without a layout" do
      bytecode =
        compile_with_debug_info(
          "defmodule PageWithoutLayout do def __is_hologram_page__, do: true end"
        )

      assert %{page?: true, layout_module: nil, route: nil} = beam_info(bytecode)
    end

    test "page module whose layout function computes its value" do
      bytecode =
        compile_with_debug_info(
          "defmodule PageWithComputedLayout do def __is_hologram_page__, do: true; def __layout_module__, do: Application.get_env(:hologram, :layout) end"
        )

      assert %{page?: true, layout_module: nil} = beam_info(bytecode)
    end

    test "page module whose route is not a string" do
      bytecode =
        compile_with_debug_info(
          "defmodule PageWithAtomRoute do def __is_hologram_page__, do: true; def __route__, do: :admin end"
        )

      assert %{page?: true, route: :admin} = beam_info(bytecode)
    end

    test "page module whose route is interpolated from a module attribute" do
      bytecode =
        compile_with_debug_info(
          ~S'defmodule PageWithInterpolatedRoute do def __is_hologram_page__, do: true; @prefix "admin"; def __route__, do: "/#{@prefix}/users" end'
        )

      assert %{page?: true, route: "/admin/users"} = beam_info(bytecode)
    end

    test "page module whose route comes from a module attribute" do
      bytecode =
        compile_with_debug_info(
          ~S'defmodule PageWithAttributeRoute do def __is_hologram_page__, do: true; @path "/from-attribute"; def __route__, do: @path end'
        )

      assert %{page?: true, route: "/from-attribute"} = beam_info(bytecode)
    end

    test "page module whose route function computes its value" do
      bytecode =
        compile_with_debug_info(
          "defmodule PageWithComputedRoute do def __is_hologram_page__, do: true; def __route__, do: Application.get_env(:hologram, :route) end"
        )

      assert %{page?: true, route: nil} = beam_info(bytecode)
    end

    test "error page module with a status" do
      bytecode = compile_error_page("ErrorPageWithStatus", ":not_found")

      assert %{page?: true, route: nil, error_statuses: [404]} = beam_info(bytecode)
    end

    test "error page module with a list of statuses" do
      bytecode = compile_error_page("ErrorPageWithStatuses", "[:forbidden, 401]")

      assert %{page?: true, route: nil, error_statuses: [401, 403]} = beam_info(bytecode)
    end

    test "error page module with :any status" do
      bytecode = compile_error_page("ErrorPageWithAnyStatus", ":any")

      assert %{page?: true, route: nil, error_statuses: :any} = beam_info(bytecode)
    end

    test "component module" do
      assert %{page?: false, component?: true} = beam_info(:code.which(Module3))
    end

    test "entity type module" do
      assert %{entity?: true, policy?: false, role?: false, user_entity?: false} =
               beam_info(:code.which(Entity.Module1))

      assert entity?(Entity.Module1)
    end

    test "policy module" do
      assert %{entity?: false, policy?: true, role?: false, user_entity?: false} =
               beam_info(:code.which(Policy.Shared.Module1))

      assert policy?(Policy.Shared.Module1)
    end

    test "role module" do
      assert %{entity?: false, policy?: false, role?: true, user_entity?: false} =
               beam_info(:code.which(Role.Module1))

      assert role?(Role.Module1)
    end

    test "migration module" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(random_module(), V20260813091522000)
      code = "defmodule #{inspect(module)} do use Hologram.Migration end"

      [{^module, bytecode}] = Code.compile_string(code, "app/migrations/20260813091522000.ex")

      assert %{migration?: true, entity?: false} = beam_info(bytecode)
    end

    test "lazy entity type module" do
      assert %{entity?: true, lazy_entity?: true, user_entity?: false} =
               beam_info(:code.which(Entity.Module62))

      assert lazy_entity?(Entity.Module62)
    end

    test "user entity type module" do
      assert %{entity?: true, policy?: false, role?: false, user_entity?: true} =
               beam_info(:code.which(Entity.Module14))

      assert user_entity?(Entity.Module14)
    end

    test "protocol module" do
      assert %{
               protocol?: true,
               protocol_implementation?: false,
               protocol_functions: [to_string: 1]
             } =
               beam_info(:code.which(String.Chars))

      assert protocol?(String.Chars)
    end

    test "protocol implementation module" do
      assert %{
               protocol?: false,
               protocol_implementation?: true,
               implementation_for: Function,
               implemented_protocol: Enumerable
             } = beam_info(:code.which(Enumerable.Function))

      assert protocol_implementation?(Enumerable.Function)
    end

    test "struct module" do
      assert %{struct?: true} = beam_info(:code.which(Module9))
      assert has_struct?(Module9)
    end

    test "exception module" do
      assert %{exception?: true, blame?: false, struct?: true} =
               beam_info(:code.which(ArgumentError))

      assert exception?(ArgumentError)
    end

    test "exception module with blame/2" do
      assert %{exception?: true, blame?: true} = beam_info(:code.which(ArithmeticError))
    end

    test "time zone database module" do
      assert %{time_zone_database?: true} =
               beam_info(:code.which(Calendar.UTCOnlyTimeZoneDatabase))
    end

    test "module exporting one time zone database function, with no behaviour" do
      for function <- [
            :time_zone_period_from_utc_iso_days,
            :time_zone_periods_from_wall_datetime
          ] do
        bytecode =
          compile_with_debug_info("""
          defmodule Hologram.Test.Fixtures.Reflection.PartialTimeZoneDatabase do
            def #{function}(_time, _time_zone), do: {:error, :time_zone_not_found}
          end
          """)

        assert %{time_zone_database?: true} = beam_info(bytecode)
      end
    end

    test "module exporting a time zone database function's name with another arity" do
      bytecode =
        compile_with_debug_info("""
        defmodule Hologram.Test.Fixtures.Reflection.NoTimeZoneDatabase do
          def time_zone_period_from_utc_iso_days(_iso_days), do: :ok
        end
        """)

      assert %{time_zone_database?: false} = beam_info(bytecode)
    end

    test "module that declares a behaviour of the logger" do
      for {behaviour, callbacks, log_formatter?, log_handler?} <- [
            {:logger_formatter, [check_config: 1, format: 2], true, false},
            {:logger_handler, [log: 2], false, true},
            {:supervisor, [init: 1], false, false}
          ] do
        functions =
          Enum.map_join(callbacks, "\n", fn {name, arity} ->
            "def #{name}(#{Enum.map_join(1..arity, ", ", &"_arg_#{&1}")}), do: :ok"
          end)

        bytecode =
          compile_with_debug_info("""
          defmodule Hologram.Test.Fixtures.Reflection.LoggerBehaviour do
            @behaviour #{inspect(behaviour)}
            #{functions}
          end
          """)

        info = beam_info(bytecode)

        assert {behaviour, info.log_formatter?, info.log_handler?} ==
                 {behaviour, log_formatter?, log_handler?}
      end
    end

    test "module with the functions of a log handler and a formatter, with no behaviour" do
      bytecode =
        compile_with_debug_info("""
        defmodule Hologram.Test.Fixtures.Reflection.UndeclaredLogHandler do
          def format(_event, _config), do: ""
          def log(_event, _config), do: :ok
        end
        """)

      assert %{log_formatter?: false, log_handler?: false} = beam_info(bytecode)
    end

    test "Ecto schema module" do
      assert %{ecto_schema?: true, struct?: true} = beam_info(:code.which(Module8))
      assert ecto_schema?(Module8)
    end

    # TODO: Remove when Hologram.Reflection.beam_source/1 goes (see the removal
    # note there), together with the beam_source/1 and umbrella?/0 describes.
    test "beam binary gives the same digest and no mtime or size" do
      {Module1, bytecode, beam_path} = :code.get_object_code(Module1)

      assert %{digest: digest, mtime: nil, size: nil} = beam_info(bytecode)
      assert digest == beam_info(beam_path).digest
    end

    test "Erlang module that uses Elixir-style naming" do
      {_module, binary} = compile_elixir_named_erlang_module()

      assert beam_info(binary) == nil
    end

    test "the same source compiled twice gives the same digest" do
      code = "defmodule Hologram.Test.Fixtures.Reflection.BeamInfoModule1 do def fun, do: 1 end"

      assert compile_to_digest(code) == compile_to_digest(code)
    end

    test "a changed definition changes the digest" do
      code_1 = "defmodule Hologram.Test.Fixtures.Reflection.BeamInfoModule2 do def fun, do: 1 end"
      code_2 = "defmodule Hologram.Test.Fixtures.Reflection.BeamInfoModule2 do def fun, do: 2 end"

      assert compile_to_digest(code_1) != compile_to_digest(code_2)
    end

    test "a protocol's debug info written in another way gives the same digest" do
      {String.Chars, bytecode, _beam_path} = :code.get_object_code(String.Chars)
      {:ok, _module, chunks} = :beam_lib.all_chunks(bytecode)
      {~c"Dbgi", dbgi_chunk} = List.keyfind(chunks, ~c"Dbgi", 0)

      # Elixir writes it compressed.
      other_dbgi_chunk =
        dbgi_chunk
        |> :erlang.binary_to_term()
        |> :erlang.term_to_binary()

      assert other_dbgi_chunk != dbgi_chunk

      {:ok, other_bytecode} =
        chunks
        |> List.keyreplace(~c"Dbgi", 0, {~c"Dbgi", other_dbgi_chunk})
        |> :beam_lib.build_module()

      assert beam_info(other_bytecode).digest == beam_info(bytecode).digest
    end

    test "a new implementation of a consolidated protocol changes the digest" do
      [digest, other_digest] =
        for impls <- [[Atom], [Atom, Integer]] do
          {:ok, bytecode} = Protocol.consolidate(String.Chars, impls)
          beam_info(bytecode).digest
        end

      assert other_digest != digest
    end
  end

  # TODO: Remove this describe when Hologram.Reflection.beam_source/1 goes (see
  # the removal note there).
  test "beam_info_keys/0" do
    keys =
      Module1
      |> :code.which()
      |> beam_info()
      |> Map.keys()

    assert Enum.sort(beam_info_keys()) == Enum.sort(keys)
  end

  describe "beam_source/1" do
    test "module whose beam file exists" do
      assert beam_source(Hologram.Reflection) == :code.which(Hologram.Reflection)
    end

    test "module recompiled in memory, with object code in the code path" do
      module = Hologram.Test.Fixtures.Reflection.Module1
      {^module, bytecode, _beam_path} = :code.get_object_code(module)
      {:module, ^module} = :code.load_binary(module, [], bytecode)

      on_exit(fn ->
        :code.purge(module)
        {:module, ^module} = :code.load_file(module)
      end)

      assert beam_source(module) == bytecode
    end

    # Reproduces the state Phoenix's code reloader leaves behind when it purges a
    # stale consolidated protocol beam: the module stays loaded from the removed
    # file, while its object code is still findable in the code path.
    test "loaded module whose consolidated beam was removed, with object code in the code path" do
      module = Hologram.Test.Fixtures.Reflection.OrphanedBeamModule
      code = "defmodule #{inspect(module)} do end"
      [{^module, bytecode}] = Code.compile_string(code)

      ebin_dir = Path.join([tmp_dir(), "tests", "reflection", "beam_source_1", "ebin"])
      ebin_dir_charlist = String.to_charlist(ebin_dir)
      beam_file_path = Path.join(ebin_dir, "#{module}.beam")

      File.mkdir_p!(ebin_dir)
      File.write!(beam_file_path, bytecode)
      true = :code.add_path(ebin_dir_charlist)

      {:module, ^module} =
        :code.load_binary(module, ~c"/removed/consolidated/#{module}.beam", bytecode)

      on_exit(fn ->
        :code.del_path(ebin_dir_charlist)
        :code.purge(module)
        :code.delete(module)
        File.rm_rf!(ebin_dir)
      end)

      assert beam_source(module) == bytecode
    end

    test "loaded module whose consolidated beam was removed, without object code in the code path" do
      module = Hologram.Test.Fixtures.Reflection.VanishedBeamModule
      code = "defmodule #{inspect(module)} do end"
      [{^module, bytecode}] = Code.compile_string(code)

      {:module, ^module} =
        :code.load_binary(module, ~c"/removed/consolidated/#{module}.beam", bytecode)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      assert beam_source(module) == nil
    end

    # Regular (non-consolidated) beam paths are returned without checking that the
    # file exists, so the hot compilation paths don't pay a stat per module.
    test "loaded module whose non-consolidated beam file was removed" do
      module = Hologram.Test.Fixtures.Reflection.MissingRegularBeamModule
      code = "defmodule #{inspect(module)} do end"
      [{^module, bytecode}] = Code.compile_string(code)

      beam_path = ~c"/removed/ebin/#{module}.beam"
      {:module, ^module} = :code.load_binary(module, beam_path, bytecode)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      assert beam_source(module) == beam_path
    end
  end

  test "before_picture_pending_file_name/0" do
    assert before_picture_pending_file_name() == "before_picture.pending"
  end

  test "broadcast_mfas/0" do
    result = broadcast_mfas()

    assert result == Enum.sort(result)
    assert {Hologram.Component, :put_broadcast, 3} in result
    assert {Hologram.Realtime, :broadcast_action, 2} in result
  end

  test "build_dir/0" do
    assert build_dir() == "#{File.cwd!()}/_build/test/lib/hologram/priv"
  end

  test "bundles_dir/0" do
    assert bundles_dir() == "#{File.cwd!()}/_build/test/lib/hologram/priv/static"
  end

  test "call_graph_dump_file_name/0" do
    assert call_graph_dump_file_name() == "call_graph.bin"
  end

  test "chunk_registry_plt_dump_file_name/0" do
    assert chunk_registry_plt_dump_file_name() == "chunk_registry.plt"
  end

  test "compile_inputs_dump_file_name/0" do
    assert compile_inputs_dump_file_name() == "compile_inputs.bin"
  end

  test "compile_state_dump_file_name/0" do
    assert compile_state_dump_file_name() == "compile_state.bin"
  end

  test "compiler_lock_file_name/0" do
    assert String.length(compiler_lock_file_name()) > 0
  end

  describe "component?" do
    test "is a component module" do
      assert component?(Module3)
    end

    test "is not a module" do
      refute component?(123)
    end

    test "is not a component module" do
      refute component?(__MODULE__)
    end
  end

  test "data_layer_pending_file_name/0" do
    assert data_layer_pending_file_name() == "data_layer.pending"
  end

  test "data_model_inputs_dump_file_name/0" do
    assert data_model_inputs_dump_file_name() == "data_model_inputs.bin"
  end

  describe "ecto_schema?/1" do
    test "module which is an Ecto schema" do
      assert ecto_schema?(Module8)
    end

    test "module which is not an Ecto schema" do
      refute ecto_schema?(Calendar.ISO)
    end

    test "non-module" do
      refute ecto_schema?(123)
    end
  end

  describe "ecto_schema?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{ecto_schema?: true})

      assert ecto_schema?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Module8, %{ecto_schema?: false})

      refute ecto_schema?(Module8, module_info_plt)
    end

    test "module the PLT does not hold is decided the ecto_schema?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert ecto_schema?(Module8, module_info_plt)
      refute ecto_schema?(Calendar.ISO, module_info_plt)
    end

    test "entry without the flag is decided the ecto_schema?/1 way", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Module8, %{digest: 1})

      assert ecto_schema?(Module8, module_info_plt)
    end
  end

  describe "error_page?/1" do
    test "is an error page module" do
      # Inline fixture used, because a file fixture would be an error page of the app the
      # compile.hologram Mix task tests compile.
      defmodule InlineErrorPageFixture do
        use Hologram.ErrorPage

        status 404

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template do
          ~HOLO""
        end
      end

      assert error_page?(InlineErrorPageFixture)
    end

    test "is a page module with a route" do
      refute error_page?(Module2)
    end

    test "is not a page module" do
      refute error_page?(__MODULE__)
    end

    test "is not a module" do
      refute error_page?(123)
    end
  end

  test "esbuild_dir/0" do
    assert esbuild_dir() == "#{File.cwd!()}/_build/test/lib/hologram/esbuild"
  end

  describe "exception?/1" do
    test "module which is an exception" do
      assert exception?(ArgumentError)
    end

    test "module which is not an exception" do
      refute exception?(Calendar.ISO)
    end

    test "non-module" do
      refute exception?(123)
    end
  end

  describe "elixir_module?/1" do
    test "existing Elixir module" do
      assert elixir_module?(Calendar.ISO)
    end

    test "atom that starts with an uppercase letter and is an alias of a non existing Elixir module" do
      refute elixir_module?(Aaa.Bbb)
    end

    test "atom that starts with an uppercase letter and is not an Elixir alias" do
      refute elixir_module?(:MyModule)
    end

    test "existing Erlang module" do
      refute elixir_module?(:maps)
    end

    test "Erlang module that uses Elixir-style naming" do
      refute elixir_module?(build_elixir_named_erlang_module())
    end

    test "atom that starts with a lowercase letter and is not an existing Erlang module" do
      refute elixir_module?(:my_module)
    end

    test "non-atom" do
      refute elixir_module?(123)
    end

    test "does not load the module" do
      module = Hologram.Test.Fixtures.Reflection.NotLoadedElixirModule
      write_unloaded_module(module, "elixir_module_1", "")

      assert :code.is_loaded(module) == false
      assert elixir_module?(module)
      assert :code.is_loaded(module) == false
    end
  end

  describe "elixir_module?/2" do
    setup do
      [ir_plt: PLT.start()]
    end

    test "module the IR PLT holds, without consulting the code path", %{ir_plt: ir_plt} do
      PLT.put(ir_plt, Aaa.Bbb, :ir)

      assert elixir_module?(Aaa.Bbb, ir_plt)
    end

    test "module the IR PLT holds only library IR of, without consulting the code path", %{
      ir_plt: ir_plt
    } do
      PLT.put(ir_plt, {:library_ir, Aaa.Bbb}, {true, :ir})

      assert elixir_module?(Aaa.Bbb, ir_plt)
    end

    test "existing Elixir module the IR PLT does not hold", %{ir_plt: ir_plt} do
      assert elixir_module?(Calendar.ISO, ir_plt)
    end

    test "non existing Elixir module the IR PLT does not hold", %{ir_plt: ir_plt} do
      refute elixir_module?(Aaa.Bbb, ir_plt)
    end

    test "existing Erlang module", %{ir_plt: ir_plt} do
      refute elixir_module?(:maps, ir_plt)
    end

    test "Erlang module that uses Elixir-style naming", %{ir_plt: ir_plt} do
      refute elixir_module?(build_elixir_named_erlang_module(), ir_plt)
    end

    test "non-atom", %{ir_plt: ir_plt} do
      refute elixir_module?(123, ir_plt)
    end

    test "nil IR PLT decides the elixir_module?/1 way" do
      assert elixir_module?(Calendar.ISO, nil)
      refute elixir_module?(Aaa.Bbb, nil)
    end
  end

  describe "entity?/1" do
    test "is an entity type module" do
      assert entity?(Entity.Module1)
    end

    test "is not a module" do
      refute entity?(123)
    end

    test "is not an entity type module" do
      refute entity?(__MODULE__)
    end
  end

  describe "entity?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{entity?: true})

      assert entity?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Entity.Module1, %{entity?: false})

      refute entity?(Entity.Module1, module_info_plt)
    end

    test "module the PLT does not hold is decided the entity?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert entity?(Entity.Module1, module_info_plt)
      refute entity?(Hologram.Reflection, module_info_plt)
    end

    test "entry without the flag is decided the entity?/1 way", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Entity.Module1, %{digest: 1})

      assert entity?(Entity.Module1, module_info_plt)
    end

    test "nil PLT decides the entity?/1 way" do
      assert entity?(Entity.Module1, nil)
      refute entity?(Hologram.Reflection, nil)
    end
  end

  describe "erlang_module?/1" do
    test "existing Elixir module" do
      refute erlang_module?(Calendar.ISO)
    end

    test "atom that starts with an uppercase letter and is an alias of a non existing Elixir module" do
      refute erlang_module?(Aaa.Bbb)
    end

    test "atom that starts with an uppercase letter and is not an Elixir alias" do
      refute erlang_module?(:MyModule)
    end

    test "existing Erlang module" do
      assert erlang_module?(:maps)
    end

    test "Erlang module that uses Elixir-style naming" do
      assert erlang_module?(build_elixir_named_erlang_module())
    end

    test "atom that starts with a lowercase letter and is not an existing Erlang module" do
      refute erlang_module?(:my_module)
    end

    test "non-atom" do
      refute erlang_module?(123)
    end

    test "does not load the module" do
      {module, binary} = compile_elixir_named_erlang_module()
      write_unloaded_beam(module, "erlang_module_1", binary)

      assert :code.is_loaded(module) == false
      assert erlang_module?(module)
      assert :code.is_loaded(module) == false
    end
  end

  describe "has_function?/3" do
    test "returns true if the module has a function with the given name and arity" do
      assert has_function?(Module4, :test_fun, 2)
    end

    test "returns false if the module doesn't have a function with the given name and arity" do
      refute has_function?(Module4, :test_fun, 3)
    end

    test "not loaded module that exports the function" do
      module = Hologram.Test.Fixtures.Reflection.NotLoadedModuleWithFun
      write_unloaded_module(module, "has_function_3", "def my_fun(_a), do: :ok")

      assert :code.is_loaded(module) == false
      assert has_function?(module, :my_fun, 1)
      assert :code.is_loaded(module) == false
    end

    test "not loaded module that does not export the function" do
      module = Hologram.Test.Fixtures.Reflection.NotLoadedModuleWithoutFun
      write_unloaded_module(module, "has_function_3", "def my_fun(_a), do: :ok")

      refute has_function?(module, :other_fun, 1)
      refute has_function?(module, :my_fun, 2)
    end

    test "not loaded module whose beam cannot be read" do
      module = Hologram.Test.Fixtures.Reflection.NotLoadedModuleWithUnreadableBeam
      write_unloaded_beam(module, "has_function_3_unreadable", "not a beam")

      assert is_list(:code.which(module))
      refute has_function?(module, :my_fun, 1)
    end
  end

  describe "has_struct?/1" do
    test "has a struct defined" do
      assert has_struct?(Module9)
    end

    test "doesn't have a struct defined" do
      refute has_struct?(__MODULE__)
    end
  end

  test "hologram_dep_dir/0" do
    assert hologram_dep_dir() == File.cwd!() <> "/deps/hologram"
  end

  describe "js_imports?/1" do
    test "module that declares JS imports" do
      assert js_imports?(Hologram.Test.Fixtures.Compiler.Module12)
    end

    test "module that does not declare JS imports" do
      refute js_imports?(Hologram.Reflection)
    end

    test "non-existing module" do
      refute js_imports?(Aaa.Bbb)
    end
  end

  describe "js_imports?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{js_imports?: true})

      assert js_imports?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Hologram.Test.Fixtures.Compiler.Module12, %{js_imports?: false})

      refute js_imports?(Hologram.Test.Fixtures.Compiler.Module12, module_info_plt)
    end

    test "module the PLT does not hold is decided the js_imports?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert js_imports?(Hologram.Test.Fixtures.Compiler.Module12, module_info_plt)
      refute js_imports?(Hologram.Reflection, module_info_plt)
    end

    test "entry without the flag is decided the js_imports?/1 way", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Hologram.Test.Fixtures.Compiler.Module12, %{digest: 1})

      assert js_imports?(Hologram.Test.Fixtures.Compiler.Module12, module_info_plt)
    end

    test "nil PLT decides the js_imports?/1 way" do
      assert js_imports?(Hologram.Test.Fixtures.Compiler.Module12, nil)
      refute js_imports?(Hologram.Reflection, nil)
    end
  end

  test "list_all_otp_apps/0" do
    assert Enum.sort(list_all_otp_apps()) == Enum.sort(list_all_otp_apps())
  end

  describe "list_candidate_modules/0" do
    test "includes the project's Elixir modules" do
      result = list_candidate_modules()

      assert Hologram.Reflection in result
      assert Module1 in result
      assert Calendar.ISO in result
    end

    test "excludes ignored modules" do
      refute Kernel.SpecialForms in list_candidate_modules()
    end
  end

  describe "list_candidate_modules/1" do
    test "includes the given apps' Elixir-named modules and no Erlang-named ones" do
      result = list_candidate_modules([:elixir, :stdlib])

      assert Kernel in result
      assert Calendar.ISO in result
      refute :maps in result
      refute :elixir_map in result
      refute Hologram.Reflection in result
    end

    test "excludes ignored modules" do
      refute Kernel.SpecialForms in list_candidate_modules([:elixir])
    end
  end

  describe "list_components/0" do
    test "lists the component modules of the loaded applications, sorted by name" do
      result = list_components()

      assert Hologram.Test.Fixtures.Compiler.CallGraph.Module3 in result
      assert Module3 in result

      refute Hologram.Compiler.Context in result
      refute Module2 in result

      assert result == Enum.sort(result)
    end

    test "lists a component whose beam is in an application's ebin directory without loading it" do
      module = Hologram.Test.Fixtures.Reflection.ComponentInEbinOnly

      write_unloaded_module_to_ebin(module, :hologram, """
      use Hologram.Component
      @impl Component
      def template, do: ~HOLO"ComponentInEbinOnly template"
      """)

      assert module in list_components()
      assert :code.is_loaded(module) == false
    end

    test "asks the code server about no module" do
      assert count_calls({:code, :which, 1}, &list_components/0) == 0
    end
  end

  describe "job?/1" do
    test "is a job type module" do
      assert job?(Job.Module1)
    end

    test "is not a module" do
      refute job?(123)
    end

    test "is an entity type module that is not a job type module" do
      refute job?(Entity.Module1)
    end
  end

  describe "lazy_entity?/1" do
    test "entity type declared lazy" do
      assert lazy_entity?(Entity.Module62)
    end

    test "entity type not declared lazy" do
      refute lazy_entity?(Entity.Module1)
    end

    test "module that is not an entity type" do
      refute lazy_entity?(Hologram.Reflection)
    end
  end

  describe "list_consolidated_beams/0" do
    test "leaves out the beams of modules that are not Elixir-named" do
      # The listing reads only the file names, so the files need no content.
      dir =
        Path.join([tmp_dir(), "tests", "reflection", "list_consolidated_beams_0", "consolidated"])

      File.rm_rf!(dir)
      File.mkdir_p!(dir)

      elixir_beam_path =
        Path.join(dir, "Elixir.Hologram.Test.Fixtures.Reflection.ConsolidatedModule.beam")

      File.write!(elixir_beam_path, "")

      dir
      |> Path.join("erlang_named_module.beam")
      |> File.write!("")

      Code.prepend_path(dir)
      on_exit(fn -> Code.delete_path(dir) end)

      beam_paths = list_consolidated_beams()

      assert beam_paths[Hologram.Test.Fixtures.Reflection.ConsolidatedModule] ==
               String.to_charlist(elixir_beam_path)

      refute Map.has_key?(beam_paths, :erlang_named_module)
    end

    test "leaves out the beams of the other directories on the code path" do
      refute Map.has_key?(list_consolidated_beams(), Hologram.Reflection)
    end

    test "maps a consolidated protocol to its consolidated beam" do
      beam_path = :code.which(Enumerable)

      # The test build consolidates protocols.
      assert :string.find(beam_path, ~c"/consolidated/") != :nomatch

      assert list_consolidated_beams()[Enumerable] == beam_path
    end

    test "lists the consolidated beams of Mix's consolidation dir while it's off the code path" do
      consolidation_dir = take_consolidation_dir_off_code_path()

      assert list_consolidated_beams()[Enumerable] ==
               consolidation_dir
               |> Path.join("Elixir.Enumerable.beam")
               |> String.to_charlist()
    end

    test "lists the beams of Mix's consolidation dir when the project gives it another name" do
      dir = put_named_consolidation_dir("list_consolidated_beams_0")

      assert list_consolidated_beams()[Hologram.Test.Fixtures.Reflection.ConsolidatedModule] ==
               dir
               |> Path.join("Elixir.Hologram.Test.Fixtures.Reflection.ConsolidatedModule.beam")
               |> String.to_charlist()
    end

    test "takes a module from the first consolidated directory on the code path" do
      base_dir = Path.join([tmp_dir(), "tests", "reflection", "list_consolidated_beams_0"])
      first_dir = Path.join([base_dir, "first", "consolidated"])
      second_dir = Path.join([base_dir, "second", "consolidated"])
      beam_file_name = "Elixir.Hologram.Test.Fixtures.Reflection.ConsolidatedModule.beam"

      for dir <- [first_dir, second_dir] do
        File.rm_rf!(dir)
        File.mkdir_p!(dir)

        dir
        |> Path.join(beam_file_name)
        |> File.write!("")
      end

      # Prepended second, so it is first on the path.
      Code.prepend_path(second_dir)
      Code.prepend_path(first_dir)

      on_exit(fn ->
        Code.delete_path(first_dir)
        Code.delete_path(second_dir)
      end)

      first_beam_path = Path.join(first_dir, beam_file_name)

      assert list_consolidated_beams()[Hologram.Test.Fixtures.Reflection.ConsolidatedModule] ==
               String.to_charlist(first_beam_path)
    end
  end

  describe "list_ebin_modules/1" do
    test "OTP app has ebin dir" do
      result = list_ebin_modules(:websock_adapter)

      expected_modules = [
        WebSockAdapter,
        WebSockAdapter.Plug,
        WebSockAdapter.UpgradeError,
        WebSockAdapter.UpgradeValidation
      ]

      assert Enum.sort(result) == expected_modules
    end

    test "OTP app is not on the code path" do
      assert list_ebin_modules(:nonexistent_otp_app) == []
    end
  end

  describe "list_editable_apps/0" do
    test "lists the project's application, and only it, without umbrella apps or path dependencies" do
      assert list_editable_apps() == [:hologram]
    end

    test "adds the applications the Phoenix endpoint reloads" do
      put_env_with_cleanup(:hologram, Module7, reloadable_apps: [:file_system])

      assert list_editable_apps() == [:hologram, :file_system]
    end

    test "leaves out a reloadable application that is not loaded" do
      put_env_with_cleanup(:hologram, Module7, reloadable_apps: [:not_loaded_app])

      assert list_editable_apps() == [:hologram]
    end
  end

  describe "list_editable_beams/0" do
    test "lists the beams of the editable applications with their paths" do
      assert {Hologram.Reflection, :code.which(Hologram.Reflection)} in list_editable_beams()
    end

    test "lists a consolidated protocol from its consolidated beam" do
      beam_path = :code.which(Enumerable)

      # The test build consolidates protocols.
      assert :string.find(beam_path, ~c"/consolidated/") != :nomatch

      assert {Enumerable, beam_path} in list_editable_beams()
    end

    test "lists a consolidated protocol from its consolidated beam while the consolidated dir is off the code path" do
      consolidation_dir = take_consolidation_dir_off_code_path()

      beam_path =
        consolidation_dir
        |> Path.join("Elixir.Enumerable.beam")
        |> String.to_charlist()

      assert {Enumerable, beam_path} in list_editable_beams()
    end

    test "lists the beams of Mix's consolidation dir when the project gives it another name" do
      dir = put_named_consolidation_dir("list_editable_beams_0")

      beam_path =
        dir
        |> Path.join("Elixir.Hologram.Test.Fixtures.Reflection.ConsolidatedModule.beam")
        |> String.to_charlist()

      assert {Hologram.Test.Fixtures.Reflection.ConsolidatedModule, beam_path} in list_editable_beams()
    end

    test "leaves out the modules of the other applications" do
      refute List.keymember?(list_editable_beams(), Enum, 0)
    end

    test "leaves out the beams of modules that are not Elixir-named" do
      # The listing reads only the file names, so the files need no content.
      dir = Path.join([tmp_dir(), "tests", "reflection", "list_editable_beams_0", "consolidated"])
      File.rm_rf!(dir)
      File.mkdir_p!(dir)

      elixir_beam_path =
        Path.join(dir, "Elixir.Hologram.Test.Fixtures.Reflection.EditableModule.beam")

      File.write!(elixir_beam_path, "")

      dir
      |> Path.join("erlang_named_module.beam")
      |> File.write!("")

      Code.prepend_path(dir)
      on_exit(fn -> Code.delete_path(dir) end)

      beam_paths = Map.new(list_editable_beams())

      assert beam_paths[Hologram.Test.Fixtures.Reflection.EditableModule] ==
               String.to_charlist(elixir_beam_path)

      refute Map.has_key?(beam_paths, :erlang_named_module)
    end

    test "lists every module once" do
      modules = Enum.map(list_editable_beams(), fn {module, _beam_path} -> module end)

      assert Enum.uniq(modules) == modules
    end
  end

  describe "list_elixir_modules/0" do
    test "lists the Elixir modules of the loaded applications" do
      result = list_elixir_modules()

      assert Calendar.ISO in result
      assert Hologram.Template.Tokenizer in result
      assert Mix.Tasks.Holo.Check.TestFileNames in result
      assert Sobelow.CI in result
      assert Mix.Tasks.Sobelow in result

      refute :elixir_map in result
      refute :dialyzer in result

      refute Enumerable.Atom in result
      refute Kernel.SpecialForms in result
    end

    test "asks the code server about no module" do
      assert count_calls({:code, :which, 1}, &list_elixir_modules/0) == 0
    end
  end

  describe "list_elixir_modules/1" do
    test "returns all Elixir modules belonging to the given OTP apps" do
      result = list_elixir_modules([:elixir, :hologram])

      assert Calendar.ISO in result
      assert Hologram.Template.Tokenizer in result
      assert Mix.Tasks.Holo.Check.TestFileNames in result
      refute Sobelow.CI in result
      refute Mix.Tasks.Sobelow in result

      refute :elixir_map in result
      refute :dialyzer in result

      refute Enumerable.Atom in result
      refute Kernel.SpecialForms in result
    end

    test "includes a module found in ebin but not in Application.spec, without loading it" do
      module = Hologram.Test.Fixtures.Reflection.ModuleInEbinOnly
      write_unloaded_module_to_ebin(module, :hologram, "def test_function, do: :test_value")

      refute module in Application.spec(:hologram, :modules)

      assert module in list_elixir_modules([:hologram])
      assert :code.is_loaded(module) == false
    end

    test "excludes an Erlang module with an Elixir-style name found in ebin" do
      {module, bytecode} = compile_elixir_named_erlang_module()
      beam_path = Path.join([:code.lib_dir(:hologram), "ebin", "#{module}.beam"])
      File.write!(beam_path, bytecode)

      on_exit(fn -> File.rm!(beam_path) end)

      refute module in list_elixir_modules([:hologram])
    end
  end

  describe "list_entities/0" do
    test "lists the entity types of the project, sorted by name" do
      result = list_entities()

      assert Entity.Module1 in result
      assert Entity.Module3 in result

      refute Hologram.Compiler.Context in result
      refute Module2 in result

      assert result == Enum.sort(result)
    end

    test "includes the role grant store, since the project designates a user entity type" do
      assert Hologram.Auth.RoleGrant in list_entities()
    end

    test "lists an entity type whose beam is in an application's ebin directory without loading it" do
      module = Hologram.Test.Fixtures.Reflection.EntityInEbinOnly

      write_unloaded_module_to_ebin(module, :hologram, "use Hologram.Entity")

      assert module in list_entities()
      assert :code.is_loaded(module) == false
    end

    test "asks the code server about no module" do
      assert count_calls({:code, :which, 1}, &list_entities/0) == 0
    end

    test "lists an entity type compiled in memory that an application spec declares" do
      defmodule InMemoryEntityFixture do
        use Hologram.Entity
      end

      load_app_with_modules(:hologram_reflection_in_memory_entity_fixture_app, [
        InMemoryEntityFixture
      ])

      # No beam on the code path: the module is in the VM alone.
      assert :code.get_object_code(InMemoryEntityFixture) == :error
      assert InMemoryEntityFixture in list_entities()
    end

    test "lists an entity type of an application that depends on Hologram through another one" do
      defmodule IndirectEntityFixture do
        use Hologram.Entity
      end

      load_app_with_modules(:hologram_reflection_indirect_entity_bridge_app, [])

      load_app_with_modules(
        :hologram_reflection_indirect_entity_fixture_app,
        [IndirectEntityFixture],
        [:hologram_reflection_indirect_entity_bridge_app]
      )

      assert IndirectEntityFixture in list_entities()
    end

    test "lists no entity type of an application that does not depend on Hologram" do
      defmodule UnrelatedAppEntityFixture do
        use Hologram.Entity
      end

      load_app_with_modules(
        :hologram_reflection_unrelated_entity_fixture_app,
        [UnrelatedAppEntityFixture],
        []
      )

      refute UnrelatedAppEntityFixture in list_entities()
    end
  end

  describe "list_entities/1" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "excludes the role grant store when the PLT records no user entity type", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, [
        {Entity.Module1, %{entity?: true, user_entity?: false}},
        {Entity.Module3, %{entity?: true, user_entity?: false}},
        {Hologram.Auth.RoleGrant, %{entity?: true, user_entity?: false}}
      ])

      assert list_entities(module_info_plt) == [Entity.Module1, Entity.Module3]
    end

    test "includes the role grant store when the PLT records a user entity type", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, [
        {Entity.Module1, %{entity?: true, user_entity?: false}},
        {Entity.Module14, %{entity?: true, user_entity?: true}},
        {Hologram.Auth.RoleGrant, %{entity?: true, user_entity?: false}}
      ])

      assert list_entities(module_info_plt) == [
               Hologram.Auth.RoleGrant,
               Entity.Module1,
               Entity.Module14
             ]
    end

    test "lists no module when the PLT records no entity type", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Module2, %{entity?: false, user_entity?: false})

      assert list_entities(module_info_plt) == []
    end

    test "lists the entity types the PLT records, sorted by name, without consulting the code path",
         %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, [
        {Entity.Module3, %{entity?: true, user_entity?: false}},
        {Aaa.Bbb, %{entity?: true, user_entity?: false}},
        {Module2, %{entity?: false, user_entity?: false}},
        {Entity.Module1, %{entity?: true, user_entity?: false}}
      ])

      assert list_entities(module_info_plt) == [Aaa.Bbb, Entity.Module1, Entity.Module3]
    end
  end

  test "list_loaded_otp_apps/0" do
    result = list_loaded_otp_apps()

    assert :crypto in result
    assert :elixir in result
    assert :file_system in result
    assert :hologram in result
  end

  describe "list_module_applications/0" do
    test "maps modules of the project, of Elixir and of Erlang/OTP to their applications" do
      result = list_module_applications()

      assert result[Hologram.Reflection] == :hologram
      assert result[Enum] == :elixir
      assert result[:lists] == :stdlib
    end

    test "has no entry for a module no loaded application lists" do
      refute Map.has_key?(list_module_applications(), Aaa.Bbb)
    end

    test "agrees with Application.get_application/1" do
      result = list_module_applications()

      result
      |> Map.keys()
      |> Enum.take_every(50)
      |> Enum.each(fn module ->
        assert Application.get_application(module) == result[module]
      end)
    end
  end

  describe "list_own_apps/0" do
    test "leaves out Hologram" do
      assert list_own_apps() == []
    end

    test "lists every child application in an umbrella root" do
      load_app_depending_on_hologram(:own_app_fixture_a)

      result =
        in_umbrella_with_deps(".", :umbrella_with_deps_fixture, [app: nil], &list_own_apps/0)

      assert Enum.sort(result) == [:own_app_fixture_a, :own_app_fixture_b]
    end

    test "lists a child application and its umbrella dependencies, without its path dependencies" do
      result =
        in_umbrella_with_deps(
          "apps/own_app_fixture_a",
          :own_app_fixture_a,
          [],
          &list_own_apps/0
        )

      assert result == [:own_app_fixture_a, :own_app_fixture_b]
    end
  end

  describe "list_pages/0" do
    test "lists the page modules of the loaded applications, sorted by name" do
      result = list_pages()

      assert Hologram.Test.Fixtures.Compiler.CallGraph.Module11 in result
      assert Hologram.Test.Fixtures.Reflection.Module2 in result
      assert Hologram.Test.Fixtures.Reflection.Module6 in result
      assert Hologram.Test.Fixtures.Page.Module1 in result

      refute Hologram.Test.Fixtures.Compiler.Module6 in result
      refute Hologram.Test.Fixtures.Compiler.CallGraph.Module4 in result
      refute Hologram.Compiler.Context in result

      assert result == Enum.sort(result)
    end

    test "lists a page whose beam is in an application's ebin directory without loading it" do
      module = Hologram.Test.Fixtures.Reflection.PageInEbinOnly

      write_unloaded_module_to_ebin(module, :hologram, """
      use Hologram.Page
      route "/hologram-test-fixtures-reflection-page-in-ebin-only"
      layout Hologram.Test.Fixtures.LayoutFixture
      @impl Page
      def template, do: ~HOLO"PageInEbinOnly template"
      """)

      assert module in list_pages()
      assert :code.is_loaded(module) == false
    end

    test "asks the code server about no module" do
      assert count_calls({:code, :which, 1}, &list_pages/0) == 0
    end
  end

  describe "list_protocol_implementations/2" do
    setup do
      module_info_plt =
        PLT.start(
          items: [
            {String.Chars.Atom,
             %{protocol_implementation?: true, implemented_protocol: String.Chars}},
            {String.Chars.Integer,
             %{protocol_implementation?: true, implemented_protocol: String.Chars}},
            {Enumerable.List,
             %{protocol_implementation?: true, implemented_protocol: Enumerable}},
            {Calendar.ISO, %{protocol_implementation?: false, implemented_protocol: nil}},
            {String.Chars, %{protocol?: true}}
          ]
        )

      [module_info_plt: module_info_plt]
    end

    test "modules the PLT records as implementations of the protocol", %{
      module_info_plt: module_info_plt
    } do
      sorted_impls =
        String.Chars
        |> list_protocol_implementations(module_info_plt)
        |> Enum.sort()

      assert sorted_impls == [String.Chars.Atom, String.Chars.Integer]
    end

    test "protocol the PLT records no implementation of", %{module_info_plt: module_info_plt} do
      assert list_protocol_implementations(Inspect, module_info_plt) == []
    end

    test "the fixture app's PLT lists its implementation" do
      module_info_plt = Compiler.build_module_info_plt!(PLT.start(), nil)

      result = list_protocol_implementations(String.Chars, module_info_plt)

      assert String.Chars.Atom in result
      assert String.Chars.Hologram.Test.Fixtures.Reflection.Module5 in result
      refute Enumerable.List in result
    end
  end

  describe "list_migrations/0" do
    test "lists no migration of the project, which defines none" do
      assert list_migrations() == []
    end

    test "lists a migration compiled in memory that an application spec declares" do
      module = compile_migration("20260813091522000", "")

      load_app_with_modules(:hologram_reflection_in_memory_migration_fixture_app, [module])

      assert list_migrations() == [module]
    end

    test "lists no migration of an application that does not depend on Hologram" do
      module = compile_migration("20260813091522000", "")

      load_app_with_modules(:hologram_reflection_unrelated_migration_fixture_app, [module], [])

      refute module in list_migrations()
    end
  end

  describe "list_roles/0" do
    test "lists the global roles of the project, sorted by name" do
      result = list_roles()

      assert Role.Module1 in result
      assert Role.Module2 in result

      refute Entity.Module1 in result
      refute Hologram.Reflection in result

      assert result == Enum.sort(result)
    end

    test "lists a role whose beam is in an application's ebin directory without loading it" do
      module = Hologram.Test.Fixtures.Reflection.RoleInEbinOnly

      write_unloaded_module_to_ebin(module, :hologram, "use Hologram.Role")

      assert module in list_roles()
      assert :code.is_loaded(module) == false
    end

    test "lists a role compiled in memory that an application spec declares" do
      defmodule InMemoryRoleFixture do
        use Hologram.Role
      end

      load_app_with_modules(:hologram_reflection_in_memory_role_fixture_app, [
        InMemoryRoleFixture
      ])

      # No beam on the code path: the module is in the VM alone.
      assert :code.get_object_code(InMemoryRoleFixture) == :error
      assert InMemoryRoleFixture in list_roles()
    end

    test "asks the code server about no module" do
      assert count_calls({:code, :which, 1}, &list_roles/0) == 0
    end

    test "lists a role of an application that depends on Hologram through another one" do
      defmodule IndirectRoleFixture do
        use Hologram.Role
      end

      load_app_with_modules(:hologram_reflection_indirect_role_bridge_app, [])

      load_app_with_modules(
        :hologram_reflection_indirect_role_fixture_app,
        [IndirectRoleFixture],
        [:hologram_reflection_indirect_role_bridge_app]
      )

      assert IndirectRoleFixture in list_roles()
    end

    test "lists no role of an application that does not depend on Hologram" do
      defmodule UnrelatedAppRoleFixture do
        use Hologram.Role
      end

      load_app_with_modules(
        :hologram_reflection_unrelated_role_fixture_app,
        [UnrelatedAppRoleFixture],
        []
      )

      refute UnrelatedAppRoleFixture in list_roles()
    end
  end

  describe "list_roles/1" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "lists no module when the PLT records no role", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Entity.Module1, %{role?: false})

      assert list_roles(module_info_plt) == []
    end

    test "lists the roles the PLT records, sorted by name, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, [
        {Role.Module2, %{role?: true}},
        {Aaa.Bbb, %{role?: true}},
        {Entity.Module1, %{role?: false}},
        {Role.Module1, %{role?: true}}
      ])

      assert list_roles(module_info_plt) == [Aaa.Bbb, Role.Module1, Role.Module2]
    end
  end

  test "list_std_lib_elixir_modules/0" do
    result = list_std_lib_elixir_modules()

    assert Calendar.ISO in result
    assert DateTime in result
    assert Kernel in result

    refute :application in result
    refute :elixir in result
    refute :kernel in result

    refute BeamFile in result
    refute Hologram.Page in result

    refute Enumerable.Atom in result
    refute Kernel.SpecialForms in result
  end

  describe "module?/1" do
    test "existing Elixir module" do
      assert module?(Calendar.ISO)
    end

    test "atom that starts with an uppercase letter and is an alias of a non existing Elixir module" do
      refute module?(Aaa.Bbb)
    end

    test "atom that starts with an uppercase letter and is not an Elixir alias" do
      refute module?(:MyModule)
    end

    test "existing Erlang module" do
      assert module?(:maps)
    end

    test "atom that starts with a lowercase letter and is not an existing Erlang module" do
      refute module?(:my_module)
    end

    test "does not load the module" do
      module = Hologram.Test.Fixtures.Reflection.NotLoadedModule
      write_unloaded_module(module, "module_1", "")

      assert :code.is_loaded(module) == false
      assert module?(module)
      assert :code.is_loaded(module) == false
    end

    test "non-atom" do
      refute module?(123)
    end
  end

  test "max_write_batch_size_file_name/0" do
    assert max_write_batch_size_file_name() == "max_write_batch_size.txt"
  end

  test "module_info_plt_dump_file_name/0" do
    assert module_info_plt_dump_file_name() == "module_info.plt"
  end

  test "module_name/1" do
    assert module_name(Aaa.Bbb) == "Aaa.Bbb"
  end

  test "operation_ask_mfas/0" do
    assert operation_ask_mfas() == [{Hologram.Auth, :can?, 3}, {Hologram.Auth, :can?, 4}]
  end

  describe "otp_app/0" do
    test "single-app project" do
      assert otp_app() == :hologram
    end

    # Mix.Project.in_project/4 injects its app atom as the :app config default when it
    # serves a cached project, but a real umbrella root project has no :app - the
    # [app: nil] post-config forces that value in every load path.
    test "umbrella project with a single app depending on Hologram" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      load_app_depending_on_hologram(:otp_app_fixture_a)

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app()
        end)

      assert result == :otp_app_fixture_a
    end

    test "umbrella project with multiple apps depending on Hologram, one owning a Phoenix endpoint" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      load_app_depending_on_hologram(:otp_app_fixture_b)
      load_app_depending_on_hologram(:otp_app_fixture_c)
      put_env_with_cleanup(:otp_app_fixture_c, Module7, [])

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app()
        end)

      assert result == :otp_app_fixture_c
    end

    test "umbrella project with multiple apps depending on Hologram, none owning a Phoenix endpoint" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      load_app_depending_on_hologram(:otp_app_fixture_d)
      load_app_depending_on_hologram(:otp_app_fixture_e)

      assert_raise RuntimeError, ~r/none of them has a configured Phoenix endpoint/, fn ->
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app()
        end)
      end
    end

    test "umbrella project with multiple apps depending on Hologram, all owning Phoenix endpoints" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      load_app_depending_on_hologram(:otp_app_fixture_f)
      load_app_depending_on_hologram(:otp_app_fixture_g)
      put_env_with_cleanup(:otp_app_fixture_f, Module7, [])
      put_env_with_cleanup(:otp_app_fixture_g, Module7, [])

      assert_raise RuntimeError, ~r/one endpoint app per running BEAM instance/, fn ->
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app()
        end)
      end
    end

    test "umbrella project with no apps depending on Hologram" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")

      assert_raise RuntimeError, ~r/no loaded application depends on :hologram/, fn ->
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app()
        end)
      end
    end
  end

  describe "otp_app_dir/0" do
    test "single-app project" do
      assert otp_app_dir() == File.cwd!()
    end

    test "umbrella project root" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      load_app_depending_on_hologram(:app_a)

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          otp_app_dir()
        end)

      assert result == Path.join(umbrella_dir, "apps/app_a")
    end

    test "umbrella project child app" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      app_a_dir = Path.join(umbrella_dir, "apps/app_a")

      result =
        Mix.Project.in_project(:app_a, app_a_dir, fn _module ->
          otp_app_dir()
        end)

      assert result == app_a_dir
    end
  end

  test "otp_app_priv_dir/0" do
    assert otp_app_priv_dir() == File.cwd!() <> "/_build/test/lib/hologram/priv"
  end

  describe "otp_app_root/0" do
    test "is spelled the way the app's modules spell it" do
      load_app_with_modules(:my_api, [LibKanban.Task, MyAPI.Project])

      assert otp_app_root_in_app(:my_api) == "MyAPI"
    end

    test "is the conventional spelling when the app's modules use it" do
      load_app_with_modules(:my_api, [LibKanban.Task, MyApi.Project])

      assert otp_app_root_in_app(:my_api) == "MyApi"
    end

    test "is the conventional spelling when the app's modules use it beside another one" do
      load_app_with_modules(:my_api, [MyAPI.Project, MyApi.Project])

      assert otp_app_root_in_app(:my_api) == "MyApi"
    end

    test "is the first other spelling in sorted order when the app's modules use several" do
      load_app_with_modules(:my_api, [MyaPI.Project, MyAPI.Project])

      assert otp_app_root_in_app(:my_api) == "MyAPI"
    end

    test "is the conventional spelling when the app has no module under the root" do
      load_app_with_modules(:my_api, [LibKanban.Task, MyAPIClient.Project])

      assert otp_app_root_in_app(:my_api) == "MyApi"
    end
  end

  describe "otp_app_root?/1" do
    test "is the app's root module name" do
      assert otp_app_root?("Hologram")
    end

    test "is the app's root module name in other letter case" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: :my_api], fn _module ->
          otp_app_root?("MyAPI")
        end)

      assert result == true
    end

    test "is not the app's root module name" do
      refute otp_app_root?("HologramClient")
    end
  end

  test "otp_app_static_dir/0" do
    assert otp_app_static_dir() == File.cwd!() <> "/_build/test/lib/hologram/priv/static"
  end

  describe "page?" do
    test "is a page module" do
      assert page?(Module2)
    end

    test "is not a module" do
      refute page?(123)
    end

    test "is not a page module" do
      refute page?(__MODULE__)
    end
  end

  test "page_digest_plt_dump_file_name/0" do
    assert page_digest_plt_dump_file_name() == "page_digest.plt"
  end

  describe "phoenix_endpoint/0" do
    test "there is a config entry for the given Phoenix endpoint module" do
      put_env_with_cleanup(:hologram, Module7, [])

      assert phoenix_endpoint() == Module7
    end

    test "there is no config entry for the given Phoenix endpoint module" do
      assert phoenix_endpoint() == nil
    end

    test "ignores config entries whose keys are not Phoenix endpoint modules" do
      put_env_with_cleanup(:hologram, Module1, [])

      assert phoenix_endpoint() == nil
    end
  end

  describe "policy?/1" do
    test "is a policy module" do
      assert policy?(Policy.Shared.Module1)
    end

    test "is not a module" do
      refute policy?(123)
    end

    test "is not a policy module" do
      refute policy?(Entity.Module1)
    end
  end

  describe "policy?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{policy?: true})

      assert policy?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Policy.Shared.Module1, %{policy?: false})

      refute policy?(Policy.Shared.Module1, module_info_plt)
    end

    test "module the PLT does not hold is decided the policy?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert policy?(Policy.Shared.Module1, module_info_plt)
      refute policy?(Entity.Module1, module_info_plt)
    end

    test "entry without the flag is decided the policy?/1 way", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Policy.Shared.Module1, %{digest: 1})

      assert policy?(Policy.Shared.Module1, module_info_plt)
    end

    test "nil PLT decides the policy?/1 way" do
      assert policy?(Policy.Shared.Module1, nil)
      refute policy?(Entity.Module1, nil)
    end
  end

  describe "protocol?/1" do
    test "module which is a protocol" do
      assert protocol?(String.Chars)
    end

    test "module which is not a protocol" do
      refute protocol?(Calendar.ISO)
    end

    test "non-module" do
      refute protocol?(123)
    end
  end

  describe "protocol?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{protocol?: true})

      assert protocol?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, String.Chars, %{protocol?: false})

      refute protocol?(String.Chars, module_info_plt)
    end

    test "term the PLT does not hold is decided the protocol?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert protocol?(String.Chars, module_info_plt)
      refute protocol?(Calendar.ISO, module_info_plt)
      refute protocol?(123, module_info_plt)
    end

    test "nil PLT decides the protocol?/1 way" do
      assert protocol?(String.Chars, nil)
      refute protocol?(Calendar.ISO, nil)
    end
  end

  describe "protocol_implementation/1" do
    test "module that implements a protocol" do
      assert protocol_implementation(Enumerable.Function) == Enumerable
    end

    test "module that does not implement a protocol" do
      assert protocol_implementation(Calendar.ISO) == nil
    end
  end

  describe "protocol_implementation/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{implemented_protocol: String.Chars})

      assert protocol_implementation(Aaa.Bbb, module_info_plt) == String.Chars
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Enumerable.Function, %{implemented_protocol: nil})

      assert protocol_implementation(Enumerable.Function, module_info_plt) == nil
    end

    test "module the PLT does not hold is decided the protocol_implementation/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert protocol_implementation(Enumerable.Function, module_info_plt) == Enumerable
      assert protocol_implementation(Calendar.ISO, module_info_plt) == nil
    end

    test "nil PLT decides the protocol_implementation/1 way" do
      assert protocol_implementation(Enumerable.Function, nil) == Enumerable
      assert protocol_implementation(Calendar.ISO, nil) == nil
    end
  end

  describe "protocol_implementation?/1" do
    test "module that implements a protocol" do
      assert protocol_implementation?(Enumerable.Function)
    end

    test "module that does not implement a protocol" do
      refute protocol_implementation?(Calendar.ISO)
    end
  end

  test "index_needs_plt_dump_file_name/0" do
    assert index_needs_plt_dump_file_name() == "index_needs.plt"
  end

  test "queries_plt_dump_file_name/0" do
    assert queries_plt_dump_file_name() == "queries.plt"
  end

  test "put_env_with_cleanup/3 puts back the value the key had" do
    key = :put_env_with_cleanup_test_key
    Application.put_env(:hologram, key, :before)

    # Registered first, so it runs after the helper's cleanup: on_exit callbacks run in reverse order.
    on_exit(fn ->
      assert Application.fetch_env(:hologram, key) == {:ok, :before}
      Application.delete_env(:hologram, key)
    end)

    put_env_with_cleanup(:hologram, key, :during)

    assert Application.fetch_env!(:hologram, key) == :during
  end

  describe "root_dir/0" do
    test "single-app project" do
      assert root_dir() == File.cwd!()
    end

    test "umbrella project child app" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      app_a_dir = Path.join(umbrella_dir, "apps/app_a")

      result =
        Mix.Project.in_project(:app_a, app_a_dir, fn _module ->
          root_dir()
        end)

      assert result == umbrella_dir
    end
  end

  describe "role?/1" do
    test "is a global role module" do
      assert role?(Role.Module1)
    end

    test "is not a module" do
      refute role?(123)
    end

    test "is not a global role module" do
      refute role?(Entity.Module1)
    end
  end

  describe "role?/2" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "module the PLT holds is answered from it, without consulting the code path", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Aaa.Bbb, %{role?: true})

      assert role?(Aaa.Bbb, module_info_plt)
    end

    test "the PLT wins over the module", %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, Role.Module1, %{role?: false})

      refute role?(Role.Module1, module_info_plt)
    end

    test "module the PLT does not hold is decided the role?/1 way", %{
      module_info_plt: module_info_plt
    } do
      assert role?(Role.Module1, module_info_plt)
      refute role?(Entity.Module1, module_info_plt)
    end

    test "entry without the flag is decided the role?/1 way", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Role.Module1, %{digest: 1})

      assert role?(Role.Module1, module_info_plt)
    end

    test "nil PLT decides the role?/1 way" do
      assert role?(Role.Module1, nil)
      refute role?(Entity.Module1, nil)
    end
  end

  test "source_path/1" do
    assert source_path(__MODULE__) == __ENV__.file
  end

  describe "templatable?" do
    test "is a component module" do
      assert templatable?(Module3)
    end

    test "is a page module" do
      assert templatable?(Module2)
    end

    test "is not a module" do
      refute templatable?(123)
    end

    test "is not a component or page module" do
      refute templatable?(__MODULE__)
    end
  end

  test "tmp_dir/0" do
    assert tmp_dir() == File.cwd!() <> "/tmp"
  end

  # TODO: Remove this describe when Hologram.Reflection.umbrella?/0 goes (see the
  # removal note there).
  describe "umbrella?/0" do
    test "single-app project" do
      refute umbrella?()
    end

    test "umbrella project root" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: nil], fn _module ->
          umbrella?()
        end)

      assert result == true
    end
  end

  test "user_entity/0" do
    assert user_entity() == Entity.Module14
  end

  describe "user_entity/1" do
    setup do
      [module_info_plt: PLT.start()]
    end

    test "returns nil when the PLT records no user entity type", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, Entity.Module1, %{entity?: true, user_entity?: false})

      assert user_entity(module_info_plt) == nil
    end

    test "returns the entity type the PLT records as the user entity type, without consulting the code path",
         %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, [
        {Entity.Module1, %{entity?: true, user_entity?: false}},
        {Aaa.Bbb, %{entity?: true, user_entity?: true}}
      ])

      assert user_entity(module_info_plt) == Aaa.Bbb
    end

    test "returns the first by name when the PLT records more than one", %{
      module_info_plt: module_info_plt
    } do
      PLT.put(module_info_plt, [
        {Entity.Module14, %{entity?: true, user_entity?: true}},
        {Aaa.Bbb, %{entity?: true, user_entity?: true}}
      ])

      assert user_entity(module_info_plt) == Aaa.Bbb
    end
  end

  describe "user_entity?/1" do
    test "entity type designated as the user entity type" do
      assert user_entity?(Entity.Module14)
    end

    test "entity type not designated as the user entity type" do
      refute user_entity?(Entity.Module1)
    end

    test "module that is not an entity type" do
      refute user_entity?(Hologram.Reflection)
    end
  end
end
