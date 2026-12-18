defmodule Hologram.FrameworkTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Framework

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

  @macro_deps %{
    {Integer, :is_even, 1} => [
      {Bitwise, :&&&, 2},
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_integer, 1}
    ],
    {Kernel, :and, 2} => [
      {:erlang, :error, 1}
    ]
  }

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # :erl_tar.table/1 is reached by no Elixir stdlib function.
  @availability_macro_deps %{
    {Kernel, :and, 2} => [
      {:erl_tar, :table, 1},
      {:framework_test_module_without_beam, :run, 0}
    ]
  }

  @tmp_dir Reflection.tmp_dir()

  # The call graph takes seconds to build, and far longer on a busy machine, so every build is here:
  # a test's setup and body share its 60 s limit, while setup_all has none.
  setup_all do
    [
      erlang_funs_availability: erlang_funs_availability(@erlang_js_dir, %{}),
      erlang_funs_availability_with_removed_ports:
        erlang_funs_availability(
          copy_erlang_js_dir_without_ports(
            "with_removed_ports",
            erlang: [binary_to_atom: 2, binary_part: 3]
          ),
          @availability_macro_deps
        ),
      stdlib_call_graph: build_stdlib_call_graph(@macro_deps),
      stdlib_call_graph_without_macro_deps: build_stdlib_call_graph(%{}),
      stdlib_deps: elixir_stdlib_erlang_deps(@macro_deps),
      stdlib_deps_without_macro_deps: elixir_stdlib_erlang_deps(%{})
    ]
  end

  describe "build_stdlib_call_graph/1" do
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

    test "includes edges from macro dependencies", %{stdlib_call_graph: result} do
      # Verify Kernel.and/2 -> :erlang.error/1 edge exists
      # (from macro_deps: {Kernel, :and, 2} => [{:erlang, :error, 1}])
      kernel_and_targets = Map.get(result.outgoing_edges, {Kernel, :and, 2}, %{})
      assert Map.has_key?(kernel_and_targets, {:erlang, :error, 1})

      # Verify Integer.is_even/1 has edges to its dependencies
      # (from macro_deps: {Integer, :is_even, 1} =>
      # [{Bitwise, :&&&, 2}, {Kernel, :==, 2}, {Kernel, :and, 2}, {Kernel, :is_integer, 1}])
      integer_is_even_targets = Map.get(result.outgoing_edges, {Integer, :is_even, 1}, %{})
      assert Map.has_key?(integer_is_even_targets, {Bitwise, :&&&, 2})
      assert Map.has_key?(integer_is_even_targets, {Kernel, :==, 2})
      assert Map.has_key?(integer_is_even_targets, {Kernel, :and, 2})
      assert Map.has_key?(integer_is_even_targets, {Kernel, :is_integer, 1})
    end

    test "works with empty macro dependencies", %{
      stdlib_call_graph_without_macro_deps: result
    } do
      assert %Digraph{} = result

      assert map_size(result.vertices) > 0,
             "Expected graph to have vertices even with empty macro_deps"

      # Verify Kernel.and/2 does NOT have edges to Erlang functions when macro_deps is empty
      kernel_and_targets = Map.get(result.outgoing_edges, {Kernel, :and, 2}, %{})
      refute Map.has_key?(kernel_and_targets, {:erlang, :error, 1})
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

    test "macro dependencies create transitive edges in graph", %{stdlib_call_graph: result} do
      # Integer.is_even/1 depends on Kernel.and/2 (via macro_deps)
      # Kernel.and/2 depends on :erlang.error/1 (via macro_deps)
      # So Integer.is_even/1 should transitively reach :erlang.error/1
      reachable_from_is_even =
        CallGraph.unbounded_reachable_mfas(result, [{Integer, :is_even, 1}])

      assert {:erlang, :error, 1} in reachable_from_is_even,
             "Expected Integer.is_even/1 to transitively reach :erlang.error/1 through Kernel.and/2"
    end
  end

  describe "elixir_funs_info/3" do
    setup do
      [
        opts: [
          deferred_elixir_funs: [],
          in_progress_erlang_funs: [],
          deferred_erlang_funs: [],
          overrides: %{}
        ]
      ]
    end

    test "returns correct structure with status, progress, dependencies, and dependencies_count",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "basic_structure"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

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
        assert info.status in [:done, :in_progress, :todo, :deferred]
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

    test "calculates status with precedence: done > deferred > in_progress > todo",
         %{stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "status_calculation"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []

        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Test all precedence scenarios:
      # - Kernel.hd/1: all deps done + deferred + in_progress -> should be :done (highest priority)
      # - Kernel.tl/1: unported + deferred + in_progress -> should be :deferred (2nd priority)
      # - Kernel.length/1: unported + in_progress -> should be :in_progress (3rd priority)
      # - Kernel.elem/2: some deps done (+/2) but not all (element/2) -> should be :in_progress
      # - Kernel.abs/1: unported -> should be :todo (lowest priority)
      opts = [
        deferred_elixir_funs: [{Kernel, :hd, 1}, {Kernel, :tl, 1}],
        in_progress_erlang_funs: [{:erlang, :hd, 1}, {:erlang, :tl, 1}, {:erlang, :length, 1}],
        deferred_erlang_funs: [],
        overrides: %{}
      ]

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

      # :done takes precedence over everything (and progress should be 100%)
      assert result[{Kernel, :hd, 1}].status == :done
      assert result[{Kernel, :hd, 1}].progress == 100

      # :deferred takes precedence over :in_progress and :todo
      assert result[{Kernel, :tl, 1}].status == :deferred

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

      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "progress_0"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 0
      assert kernel_elem.dependencies_count == 2
    end

    test "calculates 50% progress when half of dependencies are ported", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      assert stdlib_deps[Kernel][{:elem, 2}] == [{:erlang, :+, 2}, {:erlang, :element, 2}]

      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "progress_50"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 50
      assert kernel_elem.dependencies_count == 2
    end

    test "calculates 100% progress when all dependencies are ported",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      assert stdlib_deps[Kernel][{:elem, 2}] == [{:erlang, :+, 2}, {:erlang, :element, 2}]

      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "progress_100"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []

        // Start element/2
        "element/2": (n, tuple) => tuple[n - 1],
        // End element/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

      kernel_elem = result[{Kernel, :elem, 2}]
      assert kernel_elem.progress == 100
      assert kernel_elem.dependencies_count == 2
    end

    test "includes all Elixir stdlib functions and macros", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "all_functions"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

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
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "method_identification"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_funs_info(test_dir, stdlib_deps, opts)

      # Kernel.+/2 is auto-transpiled
      assert result[{Kernel, :+, 2}].method == :auto

      # String.downcase/2 is manually ported
      assert result[{String, :downcase, 2}].method == :manual
    end

    test "applies overrides opt to override calculated status and progress", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "overrides"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Without overrides, Kernel.hd/1 should be :done (all deps ported)
      # and Kernel.tl/1 should be :todo (no deps ported)
      result_without_overrides = elixir_funs_info(test_dir, stdlib_deps, opts)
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

      result_with_overrides = elixir_funs_info(test_dir, stdlib_deps, opts_with_overrides)
      assert result_with_overrides[{Kernel, :hd, 1}].status == :in_progress
      assert result_with_overrides[{Kernel, :hd, 1}].progress == 75
      assert result_with_overrides[{Kernel, :tl, 1}].status == :done
      assert result_with_overrides[{Kernel, :tl, 1}].progress == 100
    end

    test "overrides takes precedence over deferred_elixir_funs", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "overrides_precedence"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      # Mark Kernel.hd/1 as deferred
      opts_with_deferred = Keyword.put(opts, :deferred_elixir_funs, [{Kernel, :hd, 1}])

      # Without override, it should be :deferred
      result_without_override = elixir_funs_info(test_dir, stdlib_deps, opts_with_deferred)
      assert result_without_override[{Kernel, :hd, 1}].status == :deferred

      # With override, it should use the override status and progress
      opts_with_override =
        Keyword.put(opts_with_deferred, :overrides, %{{Kernel, :hd, 1} => {:done, 100}})

      result_with_override = elixir_funs_info(test_dir, stdlib_deps, opts_with_override)
      assert result_with_override[{Kernel, :hd, 1}].status == :done
      assert result_with_override[{Kernel, :hd, 1}].progress == 100
    end

    test "overrides does not affect functions not in the override map", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "overrides_selective"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []

        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Override only Kernel.hd/1
      opts_with_overrides =
        Keyword.put(opts, :overrides, %{
          {Kernel, :hd, 1} => {:in_progress, 50}
        })

      result = elixir_funs_info(test_dir, stdlib_deps, opts_with_overrides)

      # Kernel.hd/1 should have the override status and progress
      assert result[{Kernel, :hd, 1}].status == :in_progress
      assert result[{Kernel, :hd, 1}].progress == 50

      # Kernel.tl/1 should have its calculated status and progress (not affected by override)
      assert result[{Kernel, :tl, 1}].status == :todo
      assert result[{Kernel, :tl, 1}].progress == 0
    end

    test "overrides works with empty map", %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_funs_info_2",
          "overrides_empty"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # With empty override map, should behave like no overrides
      result = elixir_funs_info(test_dir, stdlib_deps, opts)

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
          deferred_elixir_modules: [],
          deferred_elixir_funs: [],
          in_progress_erlang_funs: [],
          deferred_erlang_funs: [],
          overrides: %{}
        ]
      ]
    end

    test "returns correct structure with group, status, progress, functions, all_fun_count, and status counts",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "basic_structure"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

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
        assert Map.has_key?(info, :deferred_fun_count)

        # Verify field types and constraints
        assert is_binary(info.group)
        assert info.status in [:done, :in_progress, :todo, :deferred]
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
        assert is_integer(info.deferred_fun_count)
        assert info.deferred_fun_count >= 0

        # Verify all_fun_count matches functions list length
        assert info.all_fun_count == length(info.functions)

        # Verify sum of status counts equals all_fun_count
        total_counted =
          info.done_fun_count + info.in_progress_fun_count + info.todo_fun_count +
            info.deferred_fun_count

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
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "module_groups"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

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

    test "calculates status with precedence: done > deferred > in_progress > todo",
         %{stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "status_calculation"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start atom_to_list/1
        "atom_to_list/1": (atom) => atom.toString().split(''),
        // End atom_to_list/1
        // Deps: []

        // Start atom_to_binary/1
        "atom_to_binary/1": (atom) => atom.toString(),
        // End atom_to_binary/1
        // Deps: []

        // Start atom_to_binary/2
        "atom_to_binary/2": (atom, _encoding) => atom.toString(),
        // End atom_to_binary/2
        // Deps: []

        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Test precedence:
      # - Atom: all functions done (all deps ported) -> should be :done (highest priority, even if deferred)
      # - Bitwise: explicitly deferred module -> should be :deferred (2nd priority)
      # - Base: any function in_progress -> should be :in_progress (Base depends on {:erlang, :==, 2})
      # - Kernel: any function done (but not all) -> should be :in_progress (Kernel.hd/1 deps are ported)
      # - Port: default case -> should be :todo
      opts = [
        deferred_elixir_modules: [Atom, Bitwise],
        deferred_elixir_funs: [],
        in_progress_erlang_funs: [{:erlang, :==, 2}],
        deferred_erlang_funs: [],
        overrides: %{}
      ]

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

      # All functions done takes precedence over deferred (Atom has only 2 simple deps, both ported)
      assert result[Atom].status == :done

      # Module explicitly deferred (and not all functions done)
      assert result[Bitwise].status == :deferred

      # Any function in progress (Base depends on {:erlang, :==, 2})
      assert result[Base].status == :in_progress

      # Any function done (but not all) - Kernel.hd/1 has all deps done, but Kernel has many other functions
      assert result[Kernel].status == :in_progress

      # Default case should be :todo (Port doesn't depend on
      # {:erlang, :==, 2}, {:erlang, :atom_to_list, 1}, {:erlang, :atom_to_binary, 1}, or {:erlang, :hd, 1})
      assert result[Port].status == :todo
    end

    test "ensures progress is within 0-100 range", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "progress_calculation"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

      Enum.each(result, fn {_module, info} ->
        assert info.progress >= 0 and info.progress <= 100
      end)
    end

    test "includes all Elixir stdlib modules", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "all_modules"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

      # Verify a few key modules are present
      assert Map.has_key?(result, Kernel)
      assert Map.has_key?(result, Atom)
      assert Map.has_key?(result, Base)
      assert Map.has_key?(result, String)
    end

    test "functions list matches module.__info__(:functions) ++ module.__info__(:macros) with internal functions filtered out",
         %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "functions_match"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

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
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "functions_sorted"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

      for {module, info} <- result do
        assert info.functions == Enum.sort(info.functions),
               "Expected functions for #{module} to be sorted"
      end
    end

    test "filters out internal functions/macros (starting with '__')", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "filter_internal"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = elixir_modules_info(test_dir, stdlib_deps, opts)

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
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_modules_info_2",
          "overrides_integration"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start atom_to_list/1
        "atom_to_list/1": (atom) => atom.toString().split(''),
        // End atom_to_list/1
        // Deps: []

        // Start atom_to_binary/1
        "atom_to_binary/1": (atom) => atom.toString(),
        // End atom_to_binary/1
        // Deps: []

        // Start atom_to_binary/2
        "atom_to_binary/2": (atom, _encoding) => atom.toString(),
        // End atom_to_binary/2
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Without overrides, Atom module should be :done (all deps ported)
      result_without_overrides = elixir_modules_info(test_dir, stdlib_deps, opts)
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
      result_with_overrides = elixir_modules_info(test_dir, stdlib_deps, opts_with_overrides)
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
          deferred_elixir_modules: [],
          deferred_elixir_funs: [],
          in_progress_erlang_funs: [],
          deferred_erlang_funs: [],
          overrides: %{}
        ]
      ]
    end

    test "returns correct structure with all count fields and progress percentage", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_overview_stats_2",
          "basic_structure"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start atom_to_list/1
        "atom_to_list/1": (atom) => atom.toString().split(''),
        // End atom_to_list/1
        // Deps: []

        // Start atom_to_binary/1
        "atom_to_binary/1": (atom) => atom.toString(),
        // End atom_to_binary/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = elixir_overview_stats(test_dir, stdlib_deps, opts)

      # Verify result structure
      assert is_map(result)
      assert Map.has_key?(result, :done_fun_count)
      assert Map.has_key?(result, :in_progress_fun_count)
      assert Map.has_key?(result, :todo_fun_count)
      assert Map.has_key?(result, :deferred_fun_count)
      assert Map.has_key?(result, :done_module_count)
      assert Map.has_key?(result, :in_progress_module_count)
      assert Map.has_key?(result, :todo_module_count)
      assert Map.has_key?(result, :deferred_module_count)
      assert Map.has_key?(result, :progress)

      # Verify field types
      assert is_integer(result.done_fun_count)
      assert is_integer(result.in_progress_fun_count)
      assert is_integer(result.todo_fun_count)
      assert is_integer(result.deferred_fun_count)
      assert is_integer(result.done_module_count)
      assert is_integer(result.in_progress_module_count)
      assert is_integer(result.todo_module_count)
      assert is_integer(result.deferred_module_count)
      assert is_integer(result.progress)

      # Verify field constraints
      assert result.done_fun_count >= 0
      assert result.in_progress_fun_count >= 0
      assert result.todo_fun_count >= 0
      assert result.deferred_fun_count >= 0
      assert result.done_module_count >= 0
      assert result.in_progress_module_count >= 0
      assert result.todo_module_count >= 0
      assert result.deferred_module_count >= 0
      assert result.progress >= 0 and result.progress <= 100
    end

    test "aggregates counts correctly and calculates progress from average of non-deferred function progresses",
         %{stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_overview_stats_2",
          "aggregation_and_progress"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start atom_to_list/1
        "atom_to_list/1": (atom) => atom.toString().split(''),
        // End atom_to_list/1
        // Deps: []

        // Start atom_to_binary/1
        "atom_to_binary/1": (atom) => atom.toString(),
        // End atom_to_binary/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      opts = [
        deferred_elixir_modules: [Bitwise],
        deferred_elixir_funs: [{Kernel, :+, 2}],
        in_progress_erlang_funs: [{:erlang, :==, 2}],
        deferred_erlang_funs: [],
        overrides: %{}
      ]

      result = elixir_overview_stats(test_dir, stdlib_deps, opts)

      # Verify function counts are accurate
      assert result.done_fun_count > 0, "Expected at least one done function"
      assert result.in_progress_fun_count > 0, "Expected at least one in_progress function"
      assert result.todo_fun_count > 0, "Expected at least one todo function"
      assert result.deferred_fun_count == 1, "Expected exactly one deferred function"

      # Verify module counts are accurate
      assert result.done_module_count >= 0, "Expected zero or more done modules"
      assert result.in_progress_module_count > 0, "Expected at least one in_progress module"
      assert result.todo_module_count >= 0, "Expected zero or more todo modules"
      assert result.deferred_module_count == 1, "Expected exactly one deferred module (Bitwise)"

      elixir_funs_info = elixir_funs_info(test_dir, stdlib_deps, opts)
      elixir_modules_info = elixir_modules_info(test_dir, stdlib_deps, opts)

      elixir_fun_count = map_size(elixir_funs_info)
      elixir_module_count = map_size(elixir_modules_info)

      total_funs =
        result.done_fun_count + result.in_progress_fun_count + result.todo_fun_count +
          result.deferred_fun_count

      total_modules =
        result.done_module_count + result.in_progress_module_count + result.todo_module_count +
          result.deferred_module_count

      # Totals should match the number of Elixir functions and modules
      assert total_funs == elixir_fun_count
      assert total_modules == elixir_module_count

      non_deferred_funs =
        Enum.filter(elixir_funs_info, fn {_elixir_mfa, info} -> info.status != :deferred end)

      total_fun_progress =
        Enum.reduce(non_deferred_funs, 0, fn {_elixir_mfa, info}, acc ->
          acc + info.progress
        end)

      expected_progress = round(total_fun_progress / length(non_deferred_funs))

      # Progress should be average of non-deferred function progresses
      assert result.progress == expected_progress
    end

    test "calculates progress using only non-deferred functions", %{
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "elixir_overview_stats_2",
          "deferred_exclusion_test"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      # Use overrides to set all functions to specific progress values
      # Get the list of all functions first
      tmp_info =
        elixir_funs_info(test_dir, stdlib_deps,
          deferred_elixir_funs: [],
          in_progress_erlang_funs: [],
          deferred_erlang_funs: [],
          overrides: %{}
        )

      all_funs = Map.keys(tmp_info)

      # Create overrides: set first 3 functions to specific values, rest to deferred
      [fun1, fun2, fun3 | rest] = all_funs

      overrides =
        rest
        |> Map.new(fn fun -> {fun, {:deferred, 100}} end)
        |> Map.merge(%{
          fun1 => {:done, 90},
          fun2 => {:todo, 30},
          fun3 => {:in_progress, 60}
        })

      opts = [
        deferred_elixir_modules: [],
        deferred_elixir_funs: [],
        in_progress_erlang_funs: [],
        deferred_erlang_funs: [],
        overrides: overrides
      ]

      result = elixir_overview_stats(test_dir, stdlib_deps, opts)

      # Verify deferred count
      assert result.deferred_fun_count == length(rest)

      # Expected progress is average of the 3 non-deferred functions:
      # (90 + 30 + 60) / 3 = 60
      assert result.progress == 60
    end
  end

  describe "elixir_stdlib_erlang_deps/1" do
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

    test "injects macro dependencies into call graph", %{stdlib_deps: result} do
      # Test that Kernel.and/2 includes the directly specified Erlang dependency
      kernel_and_deps = result[Kernel][{:and, 2}]
      assert {:erlang, :error, 1} in kernel_and_deps

      # Test that Integer.is_even/1 includes transitive dependencies through Kernel.and/2
      integer_is_even_deps = result[Integer][{:is_even, 1}]
      assert {:erlang, :error, 1} in integer_is_even_deps
    end

    test "does not inject macro dependencies into call graph when macro_deps is empty", %{
      stdlib_deps_without_macro_deps: result
    } do
      kernel_and_deps = result[Kernel][{:and, 2}]
      refute {:erlang, :error, 1} in kernel_and_deps

      integer_is_even_deps = result[Integer][{:is_even, 1}]
      refute {:erlang, :error, 1} in integer_is_even_deps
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

      assert Kernel in core
      assert Atom in data_types
      assert Enum in collections
    end
  end

  describe "erlang_funs_availability/2" do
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

    test "function reached only through a macro dep is included", %{
      erlang_funs_availability: availability,
      erlang_funs_availability_with_removed_ports: availability_with_macro_deps
    } do
      # The other build also lacks two hand ports, but both are C functions, which are never
      # compiled, so their removal adds no edge.
      refute Map.has_key?(availability, {:erl_tar, :table, 1})
      assert Map.has_key?(availability_with_macro_deps, {:erl_tar, :table, 1})
    end

    test "function of a module with no BEAM file is missing", %{
      erlang_funs_availability_with_removed_ports: availability
    } do
      refute Reflection.module?(:framework_test_module_without_beam)
      assert availability[{:framework_test_module_without_beam, :run, 0}] == :missing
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
      [opts: [in_progress_erlang_funs: [], deferred_erlang_funs: []]]
    end

    test "returns correct structure with status, dependents, and dependents_count", %{
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "basic_structure"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
        
        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []
        
        // Start */2
        "*/2": (a, b) => a * b,
        // End */2
        // Deps: []
      };
      """

      lists_content = """
      const Erlang_Lists = {
        // Start reverse/1
        "reverse/1": (list) => list.reverse(),
        // End reverse/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      test_dir
      |> Path.join("lists.mjs")
      |> File.write!(lists_content)

      opts = [
        in_progress_erlang_funs: [{:erlang, :-, 2}, {:erlang, :/, 2}],
        deferred_erlang_funs: [{:erlang, :div, 2}]
      ]

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      assert is_map(result)
      refute Enum.empty?(result)

      # Verify we have examples of all four statuses
      statuses =
        result
        |> Map.values()
        |> Enum.map(& &1.status)
        |> Enum.uniq()
        |> Enum.sort()

      assert :done in statuses, "Expected at least one :done status"
      assert :in_progress in statuses, "Expected at least one :in_progress status"
      assert :todo in statuses, "Expected at least one :todo status"
      assert :deferred in statuses, "Expected at least one :deferred status"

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
        assert info.status in [:done, :in_progress, :todo, :deferred]
        assert is_list(info.dependents)
        assert is_integer(info.dependents_count)
        assert info.dependents_count >= 0

        # Verify dependents_count matches dependents list
        assert info.dependents_count == length(info.dependents)
      end)
    end

    test "marks unported functions as :todo", %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "todo_functions"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :todo
      assert result[{:erlang, :hd, 1}].status == :todo
    end

    test "marks functions in in_progress list as :in_progress", %{
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "in_progress_functions"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      opts = [
        in_progress_erlang_funs: [{:erlang, :+, 2}, {:erlang, :hd, 1}],
        deferred_erlang_funs: []
      ]

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :in_progress
      assert result[{:erlang, :hd, 1}].status == :in_progress
    end

    test "marks functions in deferred list as :deferred", %{stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "deferred_functions"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      opts = [
        in_progress_erlang_funs: [],
        deferred_erlang_funs: [{:erlang, :+, 2}, {:erlang, :hd, 1}]
      ]

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :deferred
      assert result[{:erlang, :hd, 1}].status == :deferred
    end

    test "marks ported functions as :done", %{opts: opts, stdlib_deps: stdlib_deps} do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "done_functions"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start +/2
        "+/2": (a, b) => a + b,
        // End +/2
        // Deps: []
                
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      assert result[{:erlang, :+, 2}].status == :done
      assert result[{:erlang, :hd, 1}].status == :done
    end

    test "correctly aggregates dependents and counts them", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "dependents_aggregation"
        ])

      clean_dir(test_dir)

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!("const Erlang = {};")

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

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

    test "prioritizes status in correct order: done > in_progress > deferred > todo", %{
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_funs_info_2",
          "status_priority"
        ])

      clean_dir(test_dir)

      # Port hd/1 to test that :done has highest priority
      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      # Test all precedence levels:
      # - hd/1 is ported AND in both in_progress and deferred -> should be :done
      # - +/2 is in both in_progress and deferred -> should be :in_progress
      # - -/2 is only in deferred -> should be :deferred
      # - //2 is in none of the lists -> should be :todo
      opts = [
        in_progress_erlang_funs: [{:erlang, :hd, 1}, {:erlang, :+, 2}],
        deferred_erlang_funs: [{:erlang, :hd, 1}, {:erlang, :+, 2}, {:erlang, :-, 2}]
      ]

      result = erlang_funs_info(test_dir, stdlib_deps, opts)

      # :done takes precedence over in_progress and deferred
      assert result[{:erlang, :hd, 1}].status == :done
      # :in_progress takes precedence over deferred
      assert result[{:erlang, :+, 2}].status == :in_progress
      # :deferred when not ported or in_progress
      assert result[{:erlang, :-, 2}].status == :deferred
      # :todo when not in any special category
      assert result[{:erlang, :/, 2}].status == :todo
    end
  end

  describe "erlang_overview_stats/3" do
    setup do
      [
        opts: [
          in_progress_erlang_funs: [],
          deferred_erlang_funs: []
        ]
      ]
    end

    test "returns correct structure with all count fields and progress percentage", %{
      opts: opts,
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_overview_stats_2",
          "basic_structure"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      result = erlang_overview_stats(test_dir, stdlib_deps, opts)

      # Verify result structure
      assert is_map(result)
      assert Map.has_key?(result, :done_fun_count)
      assert Map.has_key?(result, :in_progress_fun_count)
      assert Map.has_key?(result, :todo_fun_count)
      assert Map.has_key?(result, :deferred_fun_count)
      assert Map.has_key?(result, :progress)

      # Verify field types and constraints
      assert is_integer(result.done_fun_count)
      assert is_integer(result.in_progress_fun_count)
      assert is_integer(result.deferred_fun_count)
      assert is_integer(result.todo_fun_count)
      assert is_integer(result.progress)

      assert result.done_fun_count >= 0
      assert result.in_progress_fun_count >= 0
      assert result.todo_fun_count >= 0
      assert result.deferred_fun_count >= 0
      assert result.progress >= 0 and result.progress <= 100
    end

    test "aggregates counts correctly and excludes deferred from progress calculation", %{
      stdlib_deps: stdlib_deps
    } do
      test_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "framework",
          "erlang_overview_stats_2",
          "aggregation_and_progress"
        ])

      clean_dir(test_dir)

      erlang_content = """
      const Erlang = {
        // Start hd/1
        "hd/1": (list) => list[0],
        // End hd/1
        // Deps: []
      };
      """

      test_dir
      |> Path.join("erlang.mjs")
      |> File.write!(erlang_content)

      opts = [
        in_progress_erlang_funs: [{:erlang, :+, 2}],
        deferred_erlang_funs: [{:erlang, :div, 2}]
      ]

      result = erlang_overview_stats(test_dir, stdlib_deps, opts)

      # Verify counts are accurate
      assert result.done_fun_count > 0, "Expected at least one done function"
      assert result.in_progress_fun_count == 1, "Expected exactly one in_progress function"
      assert result.todo_fun_count > 0, "Expected at least one todo function"
      assert result.deferred_fun_count == 1, "Expected exactly one deferred function"

      # Total should match the number of unique Erlang functions
      erlang_fun_count =
        test_dir
        |> erlang_funs_info(stdlib_deps, opts)
        |> Map.keys()
        |> length()

      total =
        result.done_fun_count + result.in_progress_fun_count + result.todo_fun_count +
          result.deferred_fun_count

      assert total == erlang_fun_count

      # Progress should only consider done, todo, and in_progress (excluding deferred)
      total_for_progress =
        result.done_fun_count + result.in_progress_fun_count + result.todo_fun_count

      expected_progress = round(result.done_fun_count * 100 / total_for_progress)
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

  # A copy of the Erlang JS dir with the hand ports of the given functions removed, by module.
  defp copy_erlang_js_dir_without_ports(name, removed_ports) do
    dir = Path.join([@tmp_dir, "tests", "framework", "erlang_funs_availability_2", name])

    clean_dir(dir)
    File.cp_r!(@erlang_js_dir, dir)

    for {module, funs} <- removed_ports, {fun, arity} <- funs do
      path = Path.join(dir, "#{module}.mjs")
      label = Regex.escape("#{fun}/#{arity}")
      block_regex = ~r"\n *// Start #{label}\n.*?// End #{label}\n *// Deps: [^\n]*"s

      content = File.read!(path)
      assert Regex.match?(block_regex, content)

      File.write!(path, Regex.replace(block_regex, content, ""))
    end

    dir
  end
end
