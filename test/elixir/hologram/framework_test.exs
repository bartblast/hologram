defmodule Hologram.FrameworkTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Framework

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @tmp_dir Reflection.tmp_dir()

  # The call graph takes seconds to build, and far longer on a busy machine, so every build is here:
  # a test's setup and body share its 60 s limit, while setup_all has none.
  setup_all do
    [
      client_runtime_status: client_runtime_status(@erlang_js_dir),
      erlang_funs_availability: erlang_funs_availability(@erlang_js_dir),
      erlang_funs_availability_with_removed_ports:
        erlang_funs_availability(
          copy_erlang_js_dir_without_ports(
            "with_removed_ports",
            erlang: [binary_to_atom: 2, binary_part: 3]
          )
        ),
      stdlib_call_graph: build_stdlib_call_graph(),
      stdlib_deps: elixir_stdlib_erlang_deps(),
      stdlib_refused_deps: elixir_stdlib_refused_deps()
    ]
  end

  describe "build_stdlib_call_graph/0" do
    test "returns a Digraph struct", %{stdlib_call_graph: result} do
      assert %Digraph{} = result
    end

    test "graph contains Elixir stdlib functions as vertices", %{stdlib_call_graph: result} do
      # Check some known Elixir stdlib functions are vertices
      assert Map.has_key?(result.vertices, {Kernel, :hd, 1})
      assert Map.has_key?(result.vertices, {Kernel, :+, 2})
      assert Map.has_key?(result.vertices, {Atom, :to_string, 1})
      assert Map.has_key?(result.vertices, {String, :length, 1})
    end

    test "graph contains Erlang functions as vertices", %{stdlib_call_graph: result} do
      # Check some known Erlang functions are vertices
      assert Map.has_key?(result.vertices, {:erlang, :hd, 1})
      assert Map.has_key?(result.vertices, {:erlang, :+, 2})
      assert Map.has_key?(result.vertices, {:erlang, :tl, 1})
    end

    test "removes manually ported Elixir MFAs from graph", %{stdlib_call_graph: result} do
      # Get list of manually ported Elixir functions that should be removed
      manually_ported = CallGraph.manually_ported_elixir_mfas()

      # Verify that manually ported Elixir functions are not in the graph
      # (they should have been removed by remove_manually_ported_mfas/1)
      for mfa <- manually_ported do
        refute Map.has_key?(result.vertices, mfa),
               "Expected #{inspect(mfa)} to be removed as it's manually ported"
      end
    end

    test "builds the modules from their BEAM files", %{stdlib_call_graph: result} do
      # erlc makes functions of the anonymous ones, which the IR doesn't have.
      erlc_made_vertices =
        for {{Enum, fun, _arity} = vertex, _value} <- result.vertices,
            name = Atom.to_string(fun),
            String.contains?(name, "-fun-"),
            do: vertex

      assert erlc_made_vertices != []
    end

    test "function the bytecode compiler refuses has a vertex with no outgoing edges", %{
      stdlib_call_graph: result
    } do
      assert Map.has_key?(result.vertices, {Process, :sleep, 1})
      refute Map.has_key?(result.outgoing_edges, {Process, :sleep, 1})
    end

    test "graph only includes Elixir stdlib modules", %{stdlib_call_graph: result} do
      # Filter to only Elixir module vertices (exclude Erlang vertices and non-module vertices)
      elixir_module_vertices =
        result.vertices
        |> Map.keys()
        |> Enum.filter(fn
          {module, _fun, _arity} -> Reflection.elixir_module?(module)
          _mfa -> false
        end)

      # All Elixir vertices should be from the :elixir OTP application
      for {module, _fun, _arity} <- elixir_module_vertices do
        {:ok, app} = :application.get_application(module)

        assert app == :elixir,
               "Expected #{inspect(module)} to be from :elixir app, got #{inspect(app)}"
      end
    end
  end

  describe "client_runtime_status/1" do
    test "returns the status with all its keys", %{client_runtime_status: {status, _warnings}} do
      keys =
        status
        |> Map.keys()
        |> Enum.sort()

      assert keys == [
               :elixir_funs_info,
               :elixir_modules_info,
               :elixir_overview_stats,
               :erlang_funs_info,
               :erlang_overview_stats,
               :module_groups
             ]

      assert status.module_groups == elixir_stdlib_module_groups()
      assert %{status: _status, dependencies: _deps} = status.elixir_funs_info[{Kernel, :hd, 1}]
      assert %{group: "Core"} = status.elixir_modules_info[Kernel]
      assert %{done_module_count: _count} = status.elixir_overview_stats
      assert %{dependents: _dependents} = status.erlang_funs_info[{:erlang, :hd, 1}]
      assert %{done_fun_count: _count} = status.erlang_overview_stats
    end

    test "sorts the dependencies and dependents", %{client_runtime_status: {status, _warnings}} do
      for {_mfa, %{dependencies: dependencies}} <- status.elixir_funs_info do
        assert dependencies == Enum.sort(dependencies)
      end

      for {_mfa, %{dependents: dependents}} <- status.erlang_funs_info do
        assert dependents == Enum.sort(dependents)
      end
    end

    test "every macro without an override is done", %{
      client_runtime_status: {status, _warnings}
    } do
      overrides = Keyword.fetch!(stdlib_status_opts(), :overrides)

      not_done_macros =
        for {{module, fun, arity} = mfa, info} <- status.elixir_funs_info,
            macro_exported?(module, fun, arity),
            not Map.has_key?(overrides, mfa),
            {info.status, info.progress, info.dependencies} != {:done, 100, []},
            do: mfa

      assert not_done_macros == []
    end

    test "uses the hand-written labels", %{client_runtime_status: {status, _warnings}} do
      # Without the overrides they would be done, as macros have no Erlang dependencies.
      assert %{status: :todo, progress: 0, dependencies: []} =
               status.elixir_funs_info[{Kernel.SpecialForms, :receive, 1}]

      assert %{status: :todo, progress: 0, dependencies: []} =
               status.elixir_funs_info[{Kernel, :dbg, 2}]

      # Without the override it would be done, as :erlang.hibernate/3 is ported.
      assert %{status: :todo, progress: 0} = status.elixir_funs_info[{Process, :hibernate, 3}]
      assert status.erlang_funs_info[{:erlang, :hibernate, 3}].status == :done
    end

    test "a function the bytecode compiler refuses lowers its callers", %{
      client_runtime_status: {status, _warnings}
    } do
      assert %{status: :todo, progress: 0} = status.elixir_funs_info[{Task, :shutdown, 2}]
      assert %{status: :in_progress} = status.elixir_funs_info[{Task, :yield, 2}]
    end

    test "has the method of each Erlang function", %{client_runtime_status: {status, _warnings}} do
      for {_mfa, %{method: method}} <- status.erlang_funs_info do
        assert method in [:auto, :manual]
      end

      assert status.erlang_funs_info[{:elixir_aliases, :concat, 1}].method == :auto
      assert status.erlang_funs_info[{:lists, :keyfind, 3}].method == :manual
      assert %{method: :manual, status: :todo} = status.erlang_funs_info[{:ets, :info, 2}]
    end

    test "returns the warnings about the labels", %{client_runtime_status: {_status, warnings}} do
      assert warnings == []
    end
  end

  describe "elixir_funs_info/3" do
    setup do
      [
        opts: [
          in_progress_erlang_funs: [],
          overrides: %{},
          refused_deps: %{}
        ]
      ]
    end

    test "returns correct structure with status, progress, dependencies, and dependencies_count",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      result = elixir_funs_info(availability, stdlib_deps, opts)

      assert is_map(result)
      refute Enum.empty?(result)

      # Check structure of each entry
      Enum.each(result, fn {elixir_mfa, info} ->
        # Verify MFA structure
        assert match?(
                 {module, fun, arity} when is_atom(module) and is_atom(fun) and is_integer(arity),
                 elixir_mfa
               )

        # Verify info map has all required fields
        assert is_map(info)
        assert Map.has_key?(info, :status)
        assert Map.has_key?(info, :progress)
        assert Map.has_key?(info, :method)
        assert Map.has_key?(info, :dependencies)
        assert Map.has_key?(info, :dependencies_count)

        # Verify field types and constraints
        assert info.status in [:done, :in_progress, :todo]
        assert is_integer(info.progress)
        assert info.progress >= 0 and info.progress <= 100
        assert info.method in [:auto, :manual]
        assert is_list(info.dependencies)
        assert is_integer(info.dependencies_count)
        assert info.dependencies_count >= 0

        # Verify dependencies_count matches dependencies list length
        assert info.dependencies_count == length(info.dependencies)
      end)
    end

    test "calculates status with precedence: done > in_progress > todo",
         %{stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available,
          {:erlang, :+, 2} => :available
        })

      # Test all precedence scenarios:
      # - Kernel.hd/1: all deps done -> should be :done (highest priority)
      # - Kernel.length/1: unported + in_progress -> should be :in_progress (2nd priority)
      # - Kernel.elem/2: some deps done (+/2) but not all (element/2) -> should be :in_progress
      # - Kernel.abs/1: unported -> should be :todo (lowest priority)
      opts = [
        in_progress_erlang_funs: [{:erlang, :length, 1}],
        overrides: %{},
        refused_deps: %{}
      ]

      result = elixir_funs_info(availability, stdlib_deps, opts)

      # :done when all deps are :done (and progress should be 100%)
      assert result[{Kernel, :hd, 1}].status == :done
      assert result[{Kernel, :hd, 1}].progress == 100

      # :in_progress when any dep is :in_progress (none :done)
      assert result[{Kernel, :length, 1}].status == :in_progress

      # :in_progress when some (but not all) deps are :done (none :in_progress)
      assert result[{Kernel, :elem, 2}].status == :in_progress
      assert result[{Kernel, :elem, 2}].progress == 50

      # :todo is the default when none of the above apply (and progress should be 0%))
      assert result[{Kernel, :abs, 1}].status == :todo
      assert result[{Kernel, :abs, 1}].progress == 0
    end

    test "calculates 0% progress when no dependencies are ported", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      assert stdlib_deps[Kernel][{:elem, 2}] == [{:erlang, :+, 2}, {:erlang, :element, 2}]

      availability = build_availability(stdlib_deps)

      result = elixir_funs_info(availability, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 0
      assert kernel_elem.dependencies_count == 2
    end

    test "calculates 50% progress when half of dependencies are ported", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      assert stdlib_deps[Kernel][{:elem, 2}] == [{:erlang, :+, 2}, {:erlang, :element, 2}]

      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :+, 2} => :available
        })

      result = elixir_funs_info(availability, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 50
      assert kernel_elem.dependencies_count == 2
    end

    test "calculates 100% progress when all dependencies are ported",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      assert stdlib_deps[Kernel][{:elem, 2}] == [{:erlang, :+, 2}, {:erlang, :element, 2}]

      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :+, 2} => :available,
          {:erlang, :element, 2} => :available
        })

      result = elixir_funs_info(availability, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 100
      assert kernel_elem.dependencies_count == 2
    end

    test "includes all Elixir stdlib functions and macros", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = elixir_funs_info(availability, stdlib_deps, opts)

      # Verify some known functions are present
      assert Map.has_key?(result, {Kernel, :hd, 1})
      assert Map.has_key?(result, {Kernel, :+, 2})
      assert Map.has_key?(result, {Atom, :to_string, 1})
      assert Map.has_key?(result, {String, :length, 1})

      # Verify some known macros are present
      assert Map.has_key?(result, {Kernel, :def, 2})
      assert Map.has_key?(result, {Kernel, :if, 2})
      assert Map.has_key?(result, {Integer, :is_even, 1})
      assert Map.has_key?(result, {Record, :is_record, 1})
    end

    test "correctly identifies manual vs auto porting method", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = elixir_funs_info(availability, stdlib_deps, opts)

      # Kernel.+/2 is auto-transpiled
      assert result[{Kernel, :+, 2}].method == :auto

      # String.downcase/2 is manually ported
      assert result[{String, :downcase, 2}].method == :manual
    end

    test "applies overrides opt to override calculated status and progress", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      # Without overrides, Kernel.hd/1 should be :done (all deps ported)
      # and Kernel.tl/1 should be :todo (no deps ported)
      result_without_overrides = elixir_funs_info(availability, stdlib_deps, opts)
      assert result_without_overrides[{Kernel, :hd, 1}].status == :done
      assert result_without_overrides[{Kernel, :hd, 1}].progress == 100
      assert result_without_overrides[{Kernel, :tl, 1}].status == :todo
      assert result_without_overrides[{Kernel, :tl, 1}].progress == 0

      # With overrides, we can change both status and progress
      opts_with_overrides =
        Keyword.put(opts, :overrides, %{
          {Kernel, :hd, 1} => {:in_progress, 75},
          {Kernel, :tl, 1} => {:done, 100}
        })

      result_with_overrides = elixir_funs_info(availability, stdlib_deps, opts_with_overrides)
      assert result_with_overrides[{Kernel, :hd, 1}].status == :in_progress
      assert result_with_overrides[{Kernel, :hd, 1}].progress == 75
      assert result_with_overrides[{Kernel, :tl, 1}].status == :done
      assert result_with_overrides[{Kernel, :tl, 1}].progress == 100
    end

    test "refused dependencies lower the status and the progress", %{opts: opts} do
      stdlib_deps = %{
        Kernel => %{{:hd, 1} => [{:erlang, :hd, 1}], {:tl, 1} => [{:erlang, :tl, 1}]},
        Process => %{{:sleep, 1} => []}
      }

      availability = %{{:erlang, :hd, 1} => :available, {:erlang, :tl, 1} => :missing}

      refused_deps = %{
        {Kernel, :hd, 1} => [{Process, :sleep, 1}],
        {Kernel, :tl, 1} => [{Process, :sleep, 1}],
        {Process, :sleep, 1} => [{Process, :sleep, 1}]
      }

      result =
        elixir_funs_info(
          availability,
          stdlib_deps,
          Keyword.put(opts, :refused_deps, refused_deps)
        )

      assert %{status: :in_progress, progress: 50, dependencies: [{:erlang, :hd, 1}]} =
               result[{Kernel, :hd, 1}]

      assert %{status: :todo, progress: 0} = result[{Kernel, :tl, 1}]
      assert %{status: :todo, progress: 0} = result[{Process, :sleep, 1}]
    end

    test "macro whose expansion calls unported functions is done with no dependencies", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      # The macro expands to a call of String.Chars.to_string/1, which needs missing Erlang functions.
      availability = build_availability(stdlib_deps)

      result = elixir_funs_info(availability, stdlib_deps, opts)

      assert result[{String.Chars, :to_string, 1}].status == :todo

      assert %{status: :done, progress: 100, dependencies: [], dependencies_count: 0} =
               result[{Kernel, :to_string, 1}]
    end

    test "override of a macro wins over its done status", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability = build_availability(stdlib_deps)

      opts_with_overrides =
        Keyword.put(opts, :overrides, %{{Kernel, :to_string, 1} => {:todo, 0}})

      result = elixir_funs_info(availability, stdlib_deps, opts_with_overrides)

      assert %{status: :todo, progress: 0} = result[{Kernel, :to_string, 1}]
    end

    test "overrides does not affect functions not in the override map", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available,
          {:erlang, :+, 2} => :available
        })

      # Override only Kernel.hd/1
      opts_with_overrides =
        Keyword.put(opts, :overrides, %{
          {Kernel, :hd, 1} => {:in_progress, 50}
        })

      result = elixir_funs_info(availability, stdlib_deps, opts_with_overrides)

      # Kernel.hd/1 should have the override status and progress
      assert result[{Kernel, :hd, 1}].status == :in_progress
      assert result[{Kernel, :hd, 1}].progress == 50

      # Kernel.tl/1 should have its calculated status and progress (not affected by override)
      assert result[{Kernel, :tl, 1}].status == :todo
      assert result[{Kernel, :tl, 1}].progress == 0
    end

    test "overrides works with empty map", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      # With empty override map, should behave like no overrides
      result = elixir_funs_info(availability, stdlib_deps, opts)

      # All functions should have their calculated status and progress
      assert result[{Kernel, :hd, 1}].status == :done
      assert result[{Kernel, :hd, 1}].progress == 100
      assert result[{Kernel, :tl, 1}].status == :todo
      assert result[{Kernel, :tl, 1}].progress == 0
    end
  end

  describe "elixir_modules_info/3" do
    setup do
      [
        opts: [
          in_progress_erlang_funs: [],
          overrides: %{},
          refused_deps: %{}
        ]
      ]
    end

    test "returns correct structure with group, status, progress, functions, all_fun_count, and status counts",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      result = elixir_modules_info(availability, stdlib_deps, opts)

      assert is_map(result)
      refute Enum.empty?(result)

      # Check structure of each entry
      Enum.each(result, fn {module, info} ->
        # Verify module is an atom
        assert is_atom(module)

        # Verify info map has all required fields
        assert is_map(info)
        assert Map.has_key?(info, :group)
        assert Map.has_key?(info, :status)
        assert Map.has_key?(info, :progress)
        assert Map.has_key?(info, :functions)
        assert Map.has_key?(info, :all_fun_count)
        assert Map.has_key?(info, :done_fun_count)
        assert Map.has_key?(info, :in_progress_fun_count)
        assert Map.has_key?(info, :todo_fun_count)

        # Verify field types and constraints
        assert is_binary(info.group)
        assert info.status in [:done, :in_progress, :todo]
        assert is_integer(info.progress)
        assert info.progress >= 0 and info.progress <= 100
        assert is_list(info.functions)
        assert is_integer(info.all_fun_count)
        assert info.all_fun_count >= 0
        assert is_integer(info.done_fun_count)
        assert info.done_fun_count >= 0
        assert is_integer(info.in_progress_fun_count)
        assert info.in_progress_fun_count >= 0
        assert is_integer(info.todo_fun_count)
        assert info.todo_fun_count >= 0

        # Verify all_fun_count matches functions list length
        assert info.all_fun_count == length(info.functions)

        # Verify sum of status counts equals all_fun_count
        total_counted =
          info.done_fun_count + info.in_progress_fun_count + info.todo_fun_count

        assert total_counted == info.all_fun_count

        # Verify each function is a {name, arity} tuple
        Enum.each(info.functions, fn fun_tuple ->
          assert match?(
                   {fun, arity} when is_atom(fun) and is_integer(arity) and arity >= 0,
                   fun_tuple
                 )
        end)
      end)
    end

    test "assigns correct group to each module", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      # Verify specific modules are assigned to their correct groups
      assert result[Kernel].group == "Core"
      assert result[Atom].group == "Data Types"
      assert result[String].group == "Data Types"
      assert result[Enum].group == "Collections & Enumerables"
      assert result[List].group == "Collections & Enumerables"
      assert result[File].group == "IO & System"
      assert result[Calendar].group == "Calendar"
      assert result[Agent].group == "Processes & Applications"
      assert result[Enumerable].group == "Protocols"
      assert result[Code].group == "Code & Macros"
      assert result[ArgumentError].group == "Exceptions"
    end

    test "calculates status with precedence: done > in_progress > todo",
         %{stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :atom_to_list, 1} => :available,
          {:erlang, :atom_to_binary, 1} => :available,
          {:erlang, :atom_to_binary, 2} => :available,
          {:erlang, :hd, 1} => :available
        })

      # Test precedence:
      # - Atom: all functions done (all deps available) -> should be :done (highest priority)
      # - Base: any function in_progress -> should be :in_progress (Base depends on {:erlang, :==, 2})
      # - Kernel: any function done (but not all) -> should be :in_progress (Kernel.hd/1 deps are ported)
      # - Port: default case -> should be :todo
      opts = [
        in_progress_erlang_funs: [{:erlang, :==, 2}],
        overrides: %{},
        refused_deps: %{}
      ]

      result = elixir_modules_info(availability, stdlib_deps, opts)

      # All functions done (Atom has only simple deps, all available)
      assert result[Atom].status == :done

      # Any function in progress (Base depends on {:erlang, :==, 2})
      assert result[Base].status == :in_progress

      # Any function done (but not all) - Kernel.hd/1 has all deps done, but Kernel has many other functions
      assert result[Kernel].status == :in_progress

      # Default case should be :todo (Port doesn't depend on
      # {:erlang, :==, 2}, {:erlang, :atom_to_list, 1}, {:erlang, :atom_to_binary, 1}, or {:erlang, :hd, 1})
      assert result[Port].status == :todo
    end

    test "module with no functions is done", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      assert result[File.Stream].functions == []
      assert result[File.Stream].status == :done
      assert result[File.Stream].progress == 100
    end

    test "ensures progress is within 0-100 range", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      result = elixir_modules_info(availability, stdlib_deps, opts)

      Enum.each(result, fn {_module, info} ->
        assert info.progress >= 0 and info.progress <= 100
      end)
    end

    test "includes all Elixir stdlib modules", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      # Verify a few key modules are present
      assert Map.has_key?(result, Kernel)
      assert Map.has_key?(result, Atom)
      assert Map.has_key?(result, Base)
      assert Map.has_key?(result, String)
    end

    test "functions list matches module.__info__(:functions) ++ module.__info__(:macros) with internal functions filtered out",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      modules_to_check = [Kernel, Atom, Base, String]

      for module <- modules_to_check do
        expected_functions = module.__info__(:functions)
        expected_macros = module.__info__(:macros)

        # Filter out internal functions/macros (those starting with "__")
        expected_all =
          Enum.reject(expected_functions ++ expected_macros, fn {fun, _arity} ->
            fun
            |> to_string()
            |> String.starts_with?("__")
          end)

        actual_functions = result[module].functions

        assert Enum.sort(actual_functions) == Enum.sort(expected_all),
               "Expected functions for #{module} to match filtered __info__(:functions) ++ __info__(:macros)"

        assert result[module].all_fun_count == length(expected_all)
      end
    end

    test "functions list is sorted", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      for {module, info} <- result do
        assert info.functions == Enum.sort(info.functions),
               "Expected functions for #{module} to be sorted"
      end
    end

    test "filters out internal functions/macros (starting with '__')", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = elixir_modules_info(availability, stdlib_deps, opts)

      # Verify that Agent.__using__/1 is filtered out from the functions list
      refute {:__using__, 1} in result[Agent].functions,
             "Expected Agent.__using__/1 to be filtered out from functions list"

      # Verify that GenServer.__before_compile__/1 is filtered out from the functions list
      refute {:__before_compile__, 1} in result[GenServer].functions,
             "Expected GenServer.__before_compile__/1 to be filtered out from functions list"

      # Verify that Inspect.__deriving__/2 is filtered out from the functions list
      refute {:__deriving__, 2} in result[Inspect].functions,
             "Expected Inspect.__deriving__/2 to be filtered out from functions list"

      # Verify that no functions or macros starting with "__" are in any module's function list
      for {module, info} <- result, {fun, _arity} <- info.functions do
        refute fun
               |> to_string()
               |> String.starts_with?("__"),
               "Expected #{module}.#{fun} not to start with '__'"
      end
    end

    test "overrides affects module-level status, progress, and count aggregations", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :atom_to_list, 1} => :available,
          {:erlang, :atom_to_binary, 1} => :available,
          {:erlang, :atom_to_binary, 2} => :available
        })

      # Without overrides, Atom module should be :done (all deps ported)
      result_without_overrides = elixir_modules_info(availability, stdlib_deps, opts)
      assert result_without_overrides[Atom].status == :done
      assert result_without_overrides[Atom].progress == 100

      assert result_without_overrides[Atom].in_progress_fun_count == 0
      initial_done_count = result_without_overrides[Atom].done_fun_count
      assert initial_done_count > 0

      # Override one Atom function to :in_progress with 60% progress
      opts_with_overrides =
        Keyword.put(opts, :overrides, %{
          {Atom, :to_string, 1} => {:in_progress, 60}
        })

      # Module status should change to :in_progress
      result_with_overrides = elixir_modules_info(availability, stdlib_deps, opts_with_overrides)
      assert result_with_overrides[Atom].status == :in_progress

      # Module progress should be recalculated based on new function progress values
      assert result_with_overrides[Atom].progress < 100

      # Function counts should be updated
      assert result_with_overrides[Atom].done_fun_count == initial_done_count - 1
      assert result_with_overrides[Atom].in_progress_fun_count == 1
    end
  end

  describe "elixir_overview_stats/3" do
    setup do
      [
        opts: [
          in_progress_erlang_funs: [],
          overrides: %{},
          refused_deps: %{}
        ]
      ]
    end

    test "returns correct structure with all count fields and progress percentage", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :atom_to_list, 1} => :available,
          {:erlang, :atom_to_binary, 1} => :available
        })

      result = elixir_overview_stats(availability, stdlib_deps, opts)

      # Verify result structure
      assert is_map(result)
      assert Map.has_key?(result, :done_fun_count)
      assert Map.has_key?(result, :in_progress_fun_count)
      assert Map.has_key?(result, :todo_fun_count)
      assert Map.has_key?(result, :done_module_count)
      assert Map.has_key?(result, :in_progress_module_count)
      assert Map.has_key?(result, :todo_module_count)
      assert Map.has_key?(result, :progress)

      # Verify field types
      assert is_integer(result.done_fun_count)
      assert is_integer(result.in_progress_fun_count)
      assert is_integer(result.todo_fun_count)
      assert is_integer(result.done_module_count)
      assert is_integer(result.in_progress_module_count)
      assert is_integer(result.todo_module_count)
      assert is_integer(result.progress)

      # Verify field constraints
      assert result.done_fun_count >= 0
      assert result.in_progress_fun_count >= 0
      assert result.todo_fun_count >= 0
      assert result.done_module_count >= 0
      assert result.in_progress_module_count >= 0
      assert result.todo_module_count >= 0
      assert result.progress >= 0 and result.progress <= 100
    end

    test "aggregates counts correctly and calculates progress from average of function progresses",
         %{stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :atom_to_list, 1} => :available,
          {:erlang, :atom_to_binary, 1} => :available
        })

      opts = [
        in_progress_erlang_funs: [{:erlang, :==, 2}],
        overrides: %{},
        refused_deps: %{}
      ]

      result = elixir_overview_stats(availability, stdlib_deps, opts)

      # Verify function counts are accurate
      assert result.done_fun_count > 0, "Expected at least one done function"
      assert result.in_progress_fun_count > 0, "Expected at least one in_progress function"
      assert result.todo_fun_count > 0, "Expected at least one todo function"

      # Verify module counts are accurate
      assert result.done_module_count >= 0, "Expected zero or more done modules"
      assert result.in_progress_module_count > 0, "Expected at least one in_progress module"
      assert result.todo_module_count >= 0, "Expected zero or more todo modules"

      elixir_funs_info = elixir_funs_info(availability, stdlib_deps, opts)
      elixir_modules_info = elixir_modules_info(availability, stdlib_deps, opts)

      elixir_fun_count = map_size(elixir_funs_info)
      elixir_module_count = map_size(elixir_modules_info)

      total_funs =
        result.done_fun_count + result.in_progress_fun_count + result.todo_fun_count

      total_modules =
        result.done_module_count + result.in_progress_module_count + result.todo_module_count

      # Totals should match the number of Elixir functions and modules
      assert total_funs == elixir_fun_count
      assert total_modules == elixir_module_count

      total_fun_progress =
        Enum.reduce(elixir_funs_info, 0, fn {_elixir_mfa, info}, acc ->
          acc + info.progress
        end)

      expected_progress = round(total_fun_progress / elixir_fun_count)

      # Progress should be average of function progresses
      assert result.progress == expected_progress
    end

    test "calculates progress using all functions, whatever their status", %{
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      # Use overrides to set all functions to specific progress values
      # Get the list of all functions first
      tmp_info =
        elixir_funs_info(availability, stdlib_deps,
          in_progress_erlang_funs: [],
          overrides: %{},
          refused_deps: %{}
        )

      # Give each third of the functions a different status and progress
      overrides =
        tmp_info
        |> Map.keys()
        |> Enum.with_index()
        |> Map.new(fn {fun, index} ->
          {fun, Enum.at([{:done, 90}, {:todo, 30}, {:in_progress, 60}], rem(index, 3))}
        end)

      result =
        elixir_overview_stats(availability, stdlib_deps,
          in_progress_erlang_funs: [],
          overrides: overrides,
          refused_deps: %{}
        )

      # Expected progress is the average of all the functions: (90 + 30 + 60) / 3 = 60
      assert result.progress == 60
    end
  end

  describe "elixir_stdlib_erlang_deps/0" do
    test "returns expected modules", %{stdlib_deps: result} do
      assert is_map(result)

      module_names = Map.keys(result)
      assert Kernel in module_names
      assert Atom in module_names
      assert Base in module_names
    end

    test "has correct two-level nested structure: modules -> functions -> Erlang MFAs",
         %{stdlib_deps: result} do
      # Level 1: Modules (atom keys)
      assert is_map(result)
      refute Enum.empty?(result)

      Enum.each(result, fn {module, module_map} ->
        assert is_atom(module)

        # Level 2: Functions ({name, arity} tuple keys)
        assert is_map(module_map)

        if module not in [Calendar.TimeZoneDatabase, Date.Range, File.Stream, IO.Stream] do
          refute Enum.empty?(module_map)
        end

        Enum.each(module_map, fn {function_key, erlang_mfas} ->
          # Function keys are {name, arity} tuples
          assert match?({fun, arity} when is_atom(fun) and is_integer(arity), function_key)
          {_fun, arity} = function_key
          assert arity >= 0

          # Values are lists of Erlang MFAs
          assert is_list(erlang_mfas)

          # Each Erlang MFA is a {module, fun, arity} tuple
          Enum.each(erlang_mfas, fn erlang_mfa ->
            assert match?(
                     {module, fun, arity}
                     when is_atom(module) and is_atom(fun) and is_integer(arity),
                     erlang_mfa
                   )
          end)
        end)
      end)
    end

    test "includes all public functions and macros from each module (excluding internal functions starting with '__')",
         %{
           stdlib_deps: result
         } do
      # Verify for Atom and Base modules
      for module <- [Atom, Base] do
        module_map = Map.get(result, module)
        expected_functions = module.__info__(:functions)
        expected_macros = module.__info__(:macros)

        # Filter out internal functions/macros (those starting with "__")
        expected_all =
          Enum.reject(expected_functions ++ expected_macros, fn {fun, _arity} ->
            fun
            |> to_string()
            |> String.starts_with?("__")
          end)

        refute Enum.empty?(expected_all)

        Enum.each(expected_all, fn {fun, arity} ->
          assert Map.has_key?(module_map, {fun, arity}),
                 "Expected function/macro #{fun}/#{arity} to be present in #{module} module map"

          erlang_mfas = Map.get(module_map, {fun, arity})
          assert is_list(erlang_mfas)
        end)
      end
    end

    test "all dependency MFAs are from Erlang modules only", %{stdlib_deps: result} do
      Enum.each(result, fn {_module, module_map} ->
        Enum.each(module_map, fn {_function_key, erlang_mfas} ->
          Enum.each(erlang_mfas, fn {module, _fun, _arity} ->
            assert Reflection.erlang_module?(module),
                   "Expected #{inspect(module)} to be an Erlang module"

            refute Reflection.elixir_module?(module),
                   "Expected #{inspect(module)} not to be an Elixir module"

            # Erlang modules start with lowercase letters
            module_str = Atom.to_string(module)
            first_char = String.first(module_str)

            assert first_char >= "a" and first_char <= "z",
                   "Expected Erlang module #{inspect(module)} to start with lowercase letter"
          end)
        end)
      end)
    end

    test "Kernel module has many functions and macros", %{stdlib_deps: result} do
      kernel_module_map = Map.get(result, Kernel)

      # Kernel is a large module with many functions and macros
      assert Enum.count(kernel_module_map) > 100
    end

    test "macros have no dependencies", %{stdlib_deps: result} do
      macros_with_deps =
        for {module, module_map} <- result,
            {{fun, arity}, [_mfa | _rest]} <- module_map,
            macro_exported?(module, fun, arity),
            do: {module, fun, arity}

      assert macros_with_deps == []
      assert result[Kernel][{:to_string, 1}] == []
    end

    test "filters out internal functions/macros (starting with '__')", %{
      stdlib_deps: result
    } do
      # Verify that Agent.__using__/1 is filtered out
      refute Map.has_key?(result[Agent], {:__using__, 1}),
             "Expected Agent.__using__/1 to be filtered out"

      # Verify that GenServer.__before_compile__/1 is filtered out
      refute Map.has_key?(result[GenServer], {:__before_compile__, 1}),
             "Expected GenServer.__before_compile__/1 to be filtered out"

      # Verify that Inspect.__deriving__/2 is filtered out
      refute Map.has_key?(result[Inspect], {:__deriving__, 2}),
             "Expected Inspect.__deriving__/2 to be filtered out"

      # Verify that no functions or macros starting with "__" are in any module's function map
      for {module, module_map} <- result, {{fun, _arity}, _erlang_mfas} <- module_map do
        refute fun
               |> to_string()
               |> String.starts_with?("__"),
               "Expected #{module}.#{fun} not to start with '__'"
      end
    end
  end

  describe "elixir_stdlib_refused_deps/0" do
    test "function the bytecode compiler refuses depends on itself", %{
      stdlib_refused_deps: result
    } do
      assert result[{Task, :shutdown, 2}] == [{Task, :shutdown, 2}]
    end

    test "function that calls a refused one depends on it", %{stdlib_refused_deps: result} do
      assert {Task, :yield_receive, 3} in result[{Task, :yield, 2}]
    end

    test "leaves out functions with no refused dependency", %{stdlib_refused_deps: result} do
      refute Map.has_key?(result, {Kernel, :hd, 1})
    end

    test "leaves out hand-ported functions", %{stdlib_refused_deps: result} do
      # The bytecode compiler skips it too, but it runs on the client.
      assert {Task, :await, 1} in CallGraph.manually_ported_elixir_mfas()
      refute Map.has_key?(result, {Task, :await, 1})
    end

    test "counts what a protocol can dispatch to", %{stdlib_refused_deps: result} do
      # The implementation of Enumerable for GenEvent.Stream uses receive.
      assert {Enumerable.GenEvent.Stream, :next, 2} in result[{Enum, :map, 2}]
    end
  end

  describe "elixir_stdlib_module_groups/0" do
    test "returns list of {group_name, modules} with correct types" do
      groups = elixir_stdlib_module_groups()

      assert is_list(groups)
      refute Enum.empty?(groups)

      Enum.each(groups, fn {group_name, modules} ->
        assert is_binary(group_name)
        assert is_list(modules)
        Enum.each(modules, &assert(is_atom(&1)))
      end)
    end

    test "includes known modules in expected groups" do
      groups = elixir_stdlib_module_groups()

      core =
        groups
        |> Enum.find(fn {name, _modules} -> name == "Core" end)
        |> elem(1)

      data_types =
        groups
        |> Enum.find(fn {name, _modules} -> name == "Data Types" end)
        |> elem(1)

      collections =
        groups
        |> Enum.find(fn {name, _modules} -> name == "Collections & Enumerables" end)
        |> elem(1)

      protocols =
        groups
        |> Enum.find(fn {name, _modules} -> name == "Protocols" end)
        |> elem(1)

      assert Kernel in core
      assert Atom in data_types
      assert Enum in collections
      assert JSON.Encoder in protocols
    end
  end

  describe "erlang_funs_availability/1" do
    test "hand-ported function with no edges is available", %{
      erlang_funs_availability: availability
    } do
      assert availability[{:erlang, :+, 2}] == :available
    end

    test "compiled function with no missing function in its closure is available", %{
      erlang_funs_availability: availability
    } do
      assert availability[{:elixir_aliases, :concat, 1}] == :available
    end

    test "function that is neither hand-ported nor compiled is missing", %{
      erlang_funs_availability_with_removed_ports: availability
    } do
      assert availability[{:erlang, :binary_to_atom, 2}] == :missing
    end

    test "compiled function calling a missing function is partial", %{
      erlang_funs_availability_with_removed_ports: availability
    } do
      assert availability[{:elixir_aliases, :concat, 1}] == :partial
    end

    test "hand-ported function whose non-discoverable edge target is missing is partial", %{
      erlang_funs_availability: availability,
      erlang_funs_availability_with_removed_ports: availability_with_removed_ports
    } do
      assert {{:binary, :part, 2}, {:erlang, :binary_part, 3}} in CallGraph.erlang_mfa_edges()

      assert availability[{:binary, :part, 2}] == :available
      assert availability_with_removed_ports[{:erlang, :binary_part, 3}] == :missing
      assert availability_with_removed_ports[{:binary, :part, 2}] == :partial
    end

    test "function reached only through another Erlang function is included", %{
      erlang_funs_availability: availability
    } do
      # do_concat/2 is private, so only the module's own Erlang code reaches it.
      refute function_exported?(:elixir_aliases, :do_concat, 2)
      assert availability[{:elixir_aliases, :do_concat, 2}] == :available
    end

    test "no key is an Elixir function", %{erlang_funs_availability: availability} do
      refute availability
             |> Map.keys()
             |> Enum.any?(fn {module, _fun, _arity} -> Reflection.alias?(module) end)
    end

    test "callback call vertex is not a key", %{
      stdlib_call_graph: graph,
      erlang_funs_availability: availability
    } do
      callback_call_vertex = CallGraph.callback_call_vertex()

      assert Digraph.has_edge?(graph, {:erlang, :apply, 2}, callback_call_vertex)
      assert Map.has_key?(availability, {:erlang, :apply, 2})
      refute Map.has_key?(availability, callback_call_vertex)
    end
  end

  describe "erlang_funs_info/3" do
    setup do
      [opts: [in_progress_erlang_funs: []]]
    end

    test "returns correct structure with status, dependents, and dependents_count", %{
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available,
          {:erlang, :+, 2} => :available,
          {:erlang, :*, 2} => :available,
          {:lists, :reverse, 1} => :available
        })

      opts = [in_progress_erlang_funs: [{:erlang, :-, 2}, {:erlang, :/, 2}]]

      result = erlang_funs_info(availability, stdlib_deps, opts)

      assert is_map(result)
      refute Enum.empty?(result)

      # Verify we have examples of all three statuses
      statuses =
        result
        |> Map.values()
        |> Enum.map(& &1.status)
        |> Enum.uniq()
        |> Enum.sort()

      assert :done in statuses, "Expected at least one :done status"
      assert :in_progress in statuses, "Expected at least one :in_progress status"
      assert :todo in statuses, "Expected at least one :todo status"

      # Check that ALL entries have the correct structure
      Enum.each(result, fn {erlang_mfa, info} ->
        # Verify MFA structure
        assert match?(
                 {module, fun, arity} when is_atom(module) and is_atom(fun) and is_integer(arity),
                 erlang_mfa
               )

        # Verify info map structure
        assert is_map(info)
        assert Map.has_key?(info, :status)
        assert Map.has_key?(info, :dependents)
        assert Map.has_key?(info, :dependents_count)

        # Verify field types and constraints
        assert info.status in [:done, :in_progress, :todo]
        assert is_list(info.dependents)
        assert is_integer(info.dependents_count)
        assert info.dependents_count >= 0

        # Verify dependents_count matches dependents list
        assert info.dependents_count == length(info.dependents)
      end)
    end

    test "marks partial and missing functions as :todo", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability = build_availability(stdlib_deps, %{{:erlang, :+, 2} => :partial})

      result = erlang_funs_info(availability, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :todo
      assert result[{:erlang, :hd, 1}].status == :todo
    end

    test "marks functions in in_progress list as :in_progress", %{
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      opts = [in_progress_erlang_funs: [{:erlang, :+, 2}, {:erlang, :hd, 1}]]

      result = erlang_funs_info(availability, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :in_progress
      assert result[{:erlang, :hd, 1}].status == :in_progress
    end

    test "marks available functions as :done", %{opts: opts, stdlib_deps: stdlib_deps} do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :+, 2} => :available,
          {:erlang, :hd, 1} => :available
        })

      result = erlang_funs_info(availability, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :done
      assert result[{:erlang, :hd, 1}].status == :done
    end

    test "correctly aggregates dependents and counts them", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability = build_availability(stdlib_deps)

      result = erlang_funs_info(availability, stdlib_deps, opts)

      Enum.each(result, fn {_erlang_mfa, info} ->
        # dependents_count should match the length of unique dependents
        assert info.dependents_count == length(info.dependents),
               "Expected dependents_count to equal length of dependents list"

        # All dependents should be valid Elixir MFAs
        Enum.each(info.dependents, fn dependent ->
          assert match?(
                   {module, fun, arity}
                   when is_atom(module) and is_atom(fun) and is_integer(arity),
                   dependent
                 ),
                 "Expected dependent to be a valid MFA tuple"
        end)

        # Dependents list should not have duplicates
        assert length(info.dependents) == length(Enum.uniq(info.dependents)),
               "Expected dependents list to contain only unique entries"
      end)
    end

    test "prioritizes status in correct order: done > in_progress > todo", %{
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available,
          {:erlang, :tl, 1} => :partial,
          {:erlang, :*, 2} => :partial
        })

      # Test all precedence levels:
      # - hd/1 is available AND in in_progress -> should be :done
      # - tl/1 is partial AND in in_progress -> should be :in_progress
      # - */2 is partial and not in in_progress -> should be :todo
      opts = [in_progress_erlang_funs: [{:erlang, :hd, 1}, {:erlang, :tl, 1}]]

      result = erlang_funs_info(availability, stdlib_deps, opts)

      # :done when available, even when in progress
      assert result[{:erlang, :hd, 1}].status == :done
      # :in_progress when not available and in progress
      assert result[{:erlang, :tl, 1}].status == :in_progress
      # :todo when not available and not in progress
      assert result[{:erlang, :*, 2}].status == :todo
    end

    test "works with the availability of the running Elixir and OTP", %{
      erlang_funs_availability: availability,
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      result = erlang_funs_info(availability, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :done
    end

    test "raises when the availability lacks an Erlang function of the stdlib deps", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        stdlib_deps
        |> build_availability()
        |> Map.delete({:erlang, :hd, 1})

      assert_raise KeyError, fn -> erlang_funs_info(availability, stdlib_deps, opts) end
    end
  end

  describe "erlang_funs_methods/2" do
    test "returns :manual for a function ported by hand" do
      mfa = {:lists, :keyfind, 3}

      assert erlang_funs_methods([mfa], @erlang_js_dir) == %{mfa => :manual}
    end

    test "returns :auto for a compiled function" do
      mfa = {:elixir_aliases, :concat, 1}

      assert erlang_funs_methods([mfa], @erlang_js_dir) == %{mfa => :auto}
    end

    test "returns :auto for a compiled function that calls a missing one", %{
      erlang_funs_availability: availability
    } do
      mfa = {:elixir_config, :put, 2}

      assert availability[mfa] == :partial
      assert erlang_funs_methods([mfa], @erlang_js_dir) == %{mfa => :auto}
    end

    test "returns :manual for a function neither ported by hand nor compiled", %{
      erlang_funs_availability: availability
    } do
      mfa = {:ets, :info, 2}

      assert availability[mfa] == :missing
      assert erlang_funs_methods([mfa], @erlang_js_dir) == %{mfa => :manual}
    end

    test "returns the method of each function of the same and of different modules" do
      mfas = [{:lists, :keyfind, 3}, {:elixir_config, :get, 2}, {:elixir_config, :get, 1}]

      assert erlang_funs_methods(mfas, @erlang_js_dir) == %{
               {:lists, :keyfind, 3} => :manual,
               {:elixir_config, :get, 2} => :auto,
               {:elixir_config, :get, 1} => :auto
             }
    end
  end

  describe "erlang_overview_stats/3" do
    setup do
      [opts: [in_progress_erlang_funs: []]]
    end

    test "returns correct structure with all count fields and progress percentage", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      result = erlang_overview_stats(availability, stdlib_deps, opts)

      # Verify result structure
      assert is_map(result)
      assert Map.has_key?(result, :done_fun_count)
      assert Map.has_key?(result, :in_progress_fun_count)
      assert Map.has_key?(result, :todo_fun_count)
      assert Map.has_key?(result, :progress)

      # Verify field types and constraints
      assert is_integer(result.done_fun_count)
      assert is_integer(result.in_progress_fun_count)
      assert is_integer(result.todo_fun_count)
      assert is_integer(result.progress)

      assert result.done_fun_count >= 0
      assert result.in_progress_fun_count >= 0
      assert result.todo_fun_count >= 0
      assert result.progress >= 0 and result.progress <= 100
    end

    test "aggregates counts correctly and calculates progress from all functions", %{
      stdlib_deps: stdlib_deps
    } do
      availability =
        build_availability(stdlib_deps, %{
          {:erlang, :hd, 1} => :available
        })

      opts = [in_progress_erlang_funs: [{:erlang, :+, 2}]]

      result = erlang_overview_stats(availability, stdlib_deps, opts)

      # Verify counts are accurate
      assert result.done_fun_count > 0, "Expected at least one done function"
      assert result.in_progress_fun_count == 1, "Expected exactly one in_progress function"
      assert result.todo_fun_count > 0, "Expected at least one todo function"

      # Total should match the number of unique Erlang functions
      erlang_fun_count =
        availability
        |> erlang_funs_info(stdlib_deps, opts)
        |> Map.keys()
        |> length()

      total =
        result.done_fun_count + result.in_progress_fun_count + result.todo_fun_count

      assert total == erlang_fun_count

      expected_progress = round(result.done_fun_count * 100 / erlang_fun_count)
      assert result.progress == expected_progress
    end
  end

  describe "list_ported_erlang_funs/1" do
    test "handles multiple module files" do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "list_ported_erlang_funs_1",
          "multiple_modules"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start div/2
        "div/2": (left, right) => {
          return left / right;
        },
        // End div/2
        // Deps: []
      };
      """

      lists_content = """
      const Erlang_Lists = {
        // Start flatten/1
        "flatten/1": (list) => {
          return list;
        },
        // End flatten/1
        // Deps: []

        // Start reverse/1
        "reverse/1": (list) => {
          return list.reverse();
        },
        // End reverse/1
        // Deps: []
      };
      """

      maps_content = """
      const Erlang_Maps = {
        // Start get/2
        "get/2": (key, map) => {
          return map[key];
        },
        // End get/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      test_dir
      |> Path.join("lists.mjs")
      |> File.write!(lists_content)

      test_dir
      |> Path.join("maps.mjs")
      |> File.write!(maps_content)

      result = list_ported_erlang_funs(test_dir)

      assert length(result) == 4
      assert {:erlang, :div, 2} in result
      assert {:lists, :flatten, 1} in result
      assert {:lists, :reverse, 1} in result
      assert {:maps, :get, 2} in result
    end

    test "handles special characters in function names" do
      test_dir =
        Path.join([@tmp_dir, "tests", "framework", "list_ported_erlang_funs_1", "special_chars"])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start ==/2
        "==/2": (left, right) => {
          return left == right;
        },
        // End ==/2
        // Deps: []

        // Start /=/2
        "/=/2": (left, right) => {
          return left != right;
        },
        // End /=/2
        // Deps: []

        // Start =:=/2
        "=:=/2": (left, right) => {
          return left === right;
        },
        // End =:=/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = list_ported_erlang_funs(test_dir)

      assert length(result) == 3
      assert {:erlang, :==, 2} in result
      assert {:erlang, :"/=", 2} in result
      assert {:erlang, :"=:=", 2} in result
    end

    test "doesn't count async versions as ported functions" do
      test_dir =
        Path.join([@tmp_dir, "tests", "framework", "list_ported_erlang_funs_1", "async_versions"])

      clean_dir(test_dir)

      content = """
      const Erlang_Lists = {
        // Start map/2
        "map/2": (fun, list) => {
          return list.map(fun);
        },
        // End map/2
        // Deps: []

        // Start async map/2
        "map@async/2": async (fun, list) => {
          return list.map(fun);
        },
        // End async map/2
      };
      """

      test_dir
      |> Path.join("lists.mjs")
      |> File.write!(content)

      result = list_ported_erlang_funs(test_dir)

      assert result == [{:lists, :map, 2}]
    end

    test "returns empty list for files without ported functions" do
      test_dir =
        Path.join([@tmp_dir, "tests", "framework", "list_ported_erlang_funs_1", "no_functions"])

      clean_dir(test_dir)

      content = """
      const Erlang = {
        // This is just a comment
        // No actual function markers
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(content)

      result = list_ported_erlang_funs(test_dir)

      assert result == []
    end
  end

  describe "stdlib_status_opts/0" do
    test "returns the in progress Erlang functions and the overrides" do
      assert [in_progress_erlang_funs: in_progress_erlang_funs, overrides: overrides] =
               stdlib_status_opts()

      assert in_progress_erlang_funs == []
      assert overrides[{Kernel, :dbg, 2}] == {:todo, 0}
    end

    test "dbg overrides are needed, as :io.put_chars/2 doesn't run on the client", %{
      erlang_funs_availability: availability
    } do
      # The code dbg expands to prints with IO.write/1, which calls it.
      assert availability[{:io, :put_chars, 2}] in [:partial, :missing],
             ":io.put_chars/2 runs on the client now, so check that dbg works there and remove its " <>
               "overrides from Hologram.Framework"
    end

    test "receive override is needed, as the compiler doesn't support it", %{
      stdlib_refused_deps: refused_deps
    } do
      assert refused_deps[{Process, :sleep, 1}] == [{Process, :sleep, 1}],
             "The compiler supports receive now, so remove the override of " <>
               "Kernel.SpecialForms.receive/1 from Hologram.Framework"
    end
  end

  describe "stdlib_status_warnings/3" do
    setup do
      [
        small_stdlib_deps: %{
          Kernel => %{{:hd, 1} => [{:erlang, :hd, 1}], {:tl, 1} => [{:erlang, :tl, 1}]}
        }
      ]
    end

    test "returns no warnings for labels that are needed", %{small_stdlib_deps: stdlib_deps} do
      availability = %{{:erlang, :hd, 1} => :partial, {:erlang, :tl, 1} => :missing}

      opts = [
        in_progress_erlang_funs: [{:erlang, :hd, 1}, {:erlang, :tl, 1}],
        overrides: %{{Kernel, :hd, 1} => {:todo, 0}}
      ]

      assert stdlib_status_warnings(availability, stdlib_deps, opts) == []
    end

    test "warns about an in progress function that no Elixir function depends on", %{
      small_stdlib_deps: stdlib_deps
    } do
      # The function is also available, but only the first warning applies.
      availability = %{{:erlang, :abs, 1} => :available}
      opts = [in_progress_erlang_funs: [{:erlang, :abs, 1}], overrides: %{}]

      assert stdlib_status_warnings(availability, stdlib_deps, opts) == [
               ":erlang.abs/1 is labeled in progress but no Elixir function depends on it"
             ]
    end

    test "warns about an in progress function that is available", %{
      small_stdlib_deps: stdlib_deps
    } do
      availability = %{{:erlang, :hd, 1} => :available, {:erlang, :tl, 1} => :missing}
      opts = [in_progress_erlang_funs: [{:erlang, :hd, 1}], overrides: %{}]

      assert stdlib_status_warnings(availability, stdlib_deps, opts) == [
               ":erlang.hd/1 is labeled in progress but is done, as it runs on the client"
             ]
    end

    test "warns about an override of a function that doesn't exist", %{
      small_stdlib_deps: stdlib_deps
    } do
      opts = [
        in_progress_erlang_funs: [],
        overrides: %{
          {Kernel, :hd, 1} => {:todo, 0},
          {Kernel, :hd, 2} => {:todo, 0},
          {MissingModule, :run, 0} => {:todo, 0}
        }
      ]

      warnings = stdlib_status_warnings(%{}, stdlib_deps, opts)

      assert Enum.sort(warnings) == [
               "Kernel.hd/2 has an override but doesn't exist",
               "MissingModule.run/0 has an override but doesn't exist"
             ]
    end

    test "returns no warnings for the real labels on the running Elixir and OTP", %{
      erlang_funs_availability: availability,
      stdlib_deps: stdlib_deps
    } do
      assert stdlib_status_warnings(availability, stdlib_deps, stdlib_status_opts()) == []
    end
  end

  # An availability map with every Erlang function of the given stdlib deps, missing unless given.
  defp build_availability(stdlib_deps, given_availability \\ %{}) do
    for {_module, funs} <- stdlib_deps,
        {_fun_arity, erlang_mfas} <- funs,
        erlang_mfa <- erlang_mfas,
        into: %{} do
      {erlang_mfa, Map.get(given_availability, erlang_mfa, :missing)}
    end
  end

  # A copy of the Erlang JS dir with the hand ports of the given functions removed, by module.
  defp copy_erlang_js_dir_without_ports(name, removed_ports) do
    dir = Path.join([@tmp_dir, "tests", "framework", "erlang_funs_availability_1", name])

    clean_dir(dir)
    File.cp_r!(@erlang_js_dir, dir)

    for {module, funs} <- removed_ports, {fun, arity} <- funs do
      path = Path.join(dir, "#{module}.mjs")
      label = Regex.escape("#{fun}/#{arity}")
      block_regex = ~r"\n *// Start #{label}\n.*?// End #{label}\n *// Deps: [^\n]*"s

      # A Windows checkout has CRLF line breaks
      content =
        path
        |> File.read!()
        |> StringUtils.normalize_newlines()

      assert Regex.match?(block_regex, content)

      File.write!(path, Regex.replace(block_regex, content, ""))
    end

    dir
  end
end
