defmodule Hologram.Compiler.Bytecode.LambdaMatchingTest do
  # Not async: the :debug_info compiler option the tests turn on is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode.LambdaMatching

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults

  # Compiles a module with the given functions, and an entity type it can name as Voucher, and
  # returns the module's functions that match after hiding, checking that hiding rewrites it.
  defp matching_after_hiding(functions) do
    base = random_module()
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat(base, "Subject")

    beams =
      compile_modules("""
      defmodule #{inspect(base)}.Voucher do
        use Hologram.Entity

        attribute :code, :string, server_only: true
        attribute :max_uses, :integer, default: 5, server_only: true
        attribute :name, :string
      end

      defmodule #{inspect(module)} do
        alias #{inspect(base)}.Voucher

        @opts [max: 1, server_only: true]

        def opts, do: @opts
        def voucher, do: %Voucher{}

        #{functions}
      end
      """)

    beam = beams[module]
    hidden_beam = ServerOnlyDefaults.hide(beam)
    assert hidden_beam != beam

    matching(
      BeamFile.read(beam),
      BeamFile.read(hidden_beam),
      ServerOnlyDefaults.list_hidden(beam)
    )
  end

  # The beams of the modules the code defines, by module, purged after the test. Code compiled inside
  # the test run carries no debug info unless asked for.
  defp compile_modules(code) do
    previous = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    {beams, _diagnostics} =
      try do
        Code.with_diagnostics(fn -> Code.compile_string(code) end)
      after
        Code.put_compiler_option(:debug_info, previous)
      end

    on_exit(fn ->
      for {module, _beam} <- beams do
        :code.purge(module)
        :code.delete(module)
      end
    end)

    Map.new(beams)
  end

  defp beam_file(functions),
    do: %BeamFile{module: :m, exports: MapSet.new(), functions: functions}

  defp function(name, body, opts \\ []) do
    entry = Keyword.get(opts, :entry, 2)

    %{name: name, arity: 1, entry: entry, fail: entry - 1, location: nil, body: body}
  end

  # The names of the lambdas in the set, without the functions around them.
  defp lambdas(functions) do
    functions
    |> Enum.map(fn {name, _arity} -> Atom.to_string(name) end)
    |> Enum.filter(&(&1 =~ ~r"-fun-\d+-$"))
    |> Enum.sort()
  end

  describe "matching/3, compiled code that doesn't match" do
    test "a lambda that captures other variables" do
      matching =
        matching_after_hiding("""
        def build(x, y) do
          a = case @opts do [{:max, _} | _] -> 1; _ -> x end
          b = case @opts do [{:max, _} | _] -> y; _ -> 2 end

          fn -> {a, b} end
        end
        """)

      assert lambdas(matching) == []
      refute MapSet.member?(matching, {:build, 2})
    end

    test "a lambda with a literal in place of a captured value" do
      matching =
        matching_after_hiding("""
        def build(x, y) do
          voucher = %Voucher{}
          a = case voucher do %{max_uses: 5} -> 1; _ -> x end
          b = case voucher do %{max_uses: 5} -> y; _ -> 2 end

          fn -> {a, b} end
        end
        """)

      assert lambdas(matching) == []
    end

    test "a lambda that calls a private function specialised for a literal" do
      matching =
        matching_after_hiding("""
        def build(y) do
          b = case @opts do [{:max, _} | _] -> y; _ -> 2 end

          fn z -> {z, wrap(b)} end
        end

        defp wrap(value) when is_integer(value), do: {:int, value}
        defp wrap(value), do: {:other, value}
        """)

      assert lambdas(matching) == []
      refute MapSet.member?(matching, {:wrap, 1})
    end

    test "a lambda that makes one that doesn't match" do
      matching =
        matching_after_hiding("""
        def build do
          fn x, y ->
            a = case @opts do [{:max, _} | _] -> 1; _ -> x end
            b = case @opts do [{:max, _} | _] -> y; _ -> 2 end

            fn -> {a, b} end
          end
        end
        """)

      assert lambdas(matching) == []
    end

    test "a lambda that reaches a private function whose branch changed" do
      matching =
        matching_after_hiding("""
        def direct, do: fn x -> [limit(x)] end
        def indirect, do: fn x -> [pass(x)] end
        def unrelated, do: fn x -> [x] end

        defp limit(x) do
          case @opts do [{:max, _} | _] -> x; _ -> 2 end
        end

        defp pass(x), do: {:ok, limit(x)}
        """)

      assert lambdas(matching) == ["-unrelated/0-fun-0-"]
      refute MapSet.member?(matching, {:limit, 1})
      refute MapSet.member?(matching, {:pass, 1})
    end

    test "a lambda with the changed result of a public function written into its code" do
      matching =
        matching_after_hiding("""
        def direct, do: fn x -> {kind(), x} end
        def indirect, do: fn x -> [pass(x)] end
        def unrelated, do: fn x -> [x] end

        def kind do
          case @opts do [{:max, _} | _] -> :limited; _ -> :unlimited end
        end

        defp pass(x), do: {kind(), x}
        """)

      assert lambdas(matching) == ["-unrelated/0-fun-0-"]
      refute MapSet.member?(matching, {:pass, 1})
    end
  end

  describe "matching/3, compiled code that matches" do
    test "a lambda that calls a public function whose branch changed" do
      matching =
        matching_after_hiding("""
        def applied, do: fn args -> apply(__MODULE__, :limit, args) end
        def local, do: fn x -> [limit(x)] end
        def remote, do: fn x -> [__MODULE__.limit(x)] end

        def limit(x) do
          case @opts do [{:max, _} | _] -> x; _ -> {:other, x} end
        end
        """)

      assert lambdas(matching) == ["-applied/0-fun-0-", "-local/0-fun-0-", "-remote/0-fun-0-"]
      refute MapSet.member?(matching, {:limit, 1})
    end

    test "a lambda that reaches a changed private function only through a public one" do
      matching =
        matching_after_hiding("""
        def build, do: fn x -> [pass(x)] end
        def pass(x), do: {:ok, limit(x)}

        defp limit(x) do
          case @opts do [{:max, _} | _] -> x; _ -> {:other, x} end
        end
        """)

      assert lambdas(matching) == ["-build/0-fun-0-"]
      refute MapSet.member?(matching, {:limit, 1})
      refute MapSet.member?(matching, {:pass, 1})
    end

    test "unchanged lambdas, also a nested one" do
      matching =
        matching_after_hiding("""
        def build(x), do: fn y -> fn z -> {x, y, z} end end
        """)

      assert MapSet.member?(matching, {:build, 1})
      assert [_inner, _outer] = lambdas(matching)
    end

    test "a lambda that calls a recursive function" do
      matching =
        matching_after_hiding("""
        def build, do: fn list -> {:ok, count(list, 0)} end

        defp count([], total), do: total
        defp count([_item | rest], total), do: count(rest, total + 1)
        """)

      assert lambdas(matching) == ["-build/0-fun-0-"]
      assert MapSet.member?(matching, {:count, 2})
    end

    test "lambdas that hold hidden values" do
      matching =
        matching_after_hiding("""
        def compared, do: fn n -> n == %Voucher{}.max_uses end
        def copied_opts, do: fn x -> {x, @opts} end
        def helper, do: fn x -> {x, make()} end
        def map_update, do: fn name -> %Voucher{name: name} end
        def opts_read, do: fn -> Keyword.get(@opts, :max) end
        def struct_literal, do: fn x -> {x, %Voucher{}} end

        defp make, do: %Voucher{name: "a"}
        """)

      assert lambdas(matching) == [
               "-compared/0-fun-0-",
               "-copied_opts/0-fun-0-",
               "-helper/0-fun-0-",
               "-map_update/0-fun-0-",
               "-opts_read/0-fun-0-",
               "-struct_literal/0-fun-0-"
             ]
    end
  end

  describe "matching/3, code built by hand" do
    test "ignores labels, lines, heap tests, type info, fun call tags and fun identities" do
      original =
        function(:a, [
          {:line, [{:location, ~c"a.ex", 1}]},
          {:test, :is_function, {:f, 3}, [{:x, 0}]},
          {:test, :is_nil, {:f, 1}, [{:x, 1}]},
          {:test_heap, 3, 1},
          {:make_fun3, {:m, :b, 1}, 0, 111, {:x, 1}, {:list, [{:x, 0}]}},
          {:call_fun2, {:atom, :safe}, 1, {:x, 1}},
          {:bif, :hd, {:f, 0}, [{:x, 0}], {:x, 0}},
          :return,
          {:label, 3},
          {:jump, {:f, 2}}
        ])

      rewritten =
        function(
          :a,
          [
            {:test, :is_function, {:f, 17}, [{:tr, {:x, 0}, :t_fun}]},
            {:test, :is_nil, {:f, 10}, [{:x, 1}]},
            {:executable_line, 1, 4},
            {:make_fun3, {:m, :b, 1}, 5, 222, {:x, 1}, {:list, [{:x, 0}]}},
            {:debug_line, 1, 2, 3, 4},
            {:call_fun2, {:f, 40}, 1, {:tr, {:x, 1}, :t_fun}},
            {:bif, :hd, {:f, 0}, [{:x, 0}], {:x, 0}},
            :return,
            {:label, 17},
            {:jump, {:f, 11}}
          ],
          entry: 11
        )

      b = function(:b, [:return])

      assert matching(beam_file([original, b]), beam_file([rewritten, b]), []) ==
               MapSet.new([{:a, 1}, {:b, 1}])
    end

    test "tells jumps to different labels apart" do
      body = fn target ->
        [{:jump, {:f, target}}, {:label, 3}, :return, {:label, 4}, :return]
      end

      refute_match(body.(3), body.(4))
      refute_match([{:jump, {:f, 1}}], [{:jump, {:f, 2}}])
      refute_match([{:bif, :hd, {:f, 0}, [], {:x, 0}}], [{:bif, :hd, {:f, 1}, [], {:x, 0}}])
    end

    test "tells constants, registers, numbers and instructions apart" do
      refute_match([{:move, {:integer, 1}, {:x, 0}}], [{:move, {:integer, 2}, {:x, 0}}])
      refute_match([{:move, {:integer, 1}, {:x, 0}}], [{:move, {:float, 1.0}, {:x, 0}}])
      refute_match([{:move, {:atom, nil}, {:x, 0}}], [{:move, nil, {:x, 0}}])
      refute_match([{:move, {:x, 1}, {:x, 0}}], [{:move, {:x, 2}, {:x, 0}}])
      refute_match([{:move, {:x, 1}, {:x, 0}}], [{:move, {:integer, 1}, {:x, 0}}])
      refute_match([{:call_fun, 1}], [{:call_fun, 2}])
      refute_match([:return], [:send])
      refute_match([:return], [:return, :return])
    end

    test "leaves out a function only one of the modules has" do
      a = function(:a, [:return])
      b = function(:b, [:return])

      assert matching(beam_file([a]), beam_file([a, b]), []) == MapSet.new([{:a, 1}])
      assert matching(beam_file([a, b]), beam_file([a]), []) == MapSet.new([{:a, 1}])
    end

    test "leaves out a function that refers to a private one only the rewritten module has" do
      for instruction <- [
            {:call, 1, {:m, :b, 1}},
            {:call_last, 1, {:m, :b, 1}, 0},
            {:call_only, 1, {:m, :b, 1}},
            {:make_fun3, {:m, :b, 1}, 0, 1, {:x, 0}, {:list, []}}
          ] do
        a = function(:a, [instruction])

        assert matching(beam_file([a]), beam_file([a, function(:b, [])]), []) == MapSet.new()
      end
    end

    test "doesn't follow calls to other modules" do
      a = function(:a, [{:call_ext, 1, {:extfunc, :other, :b, 1}}])

      assert matching(beam_file([a]), beam_file([a]), []) == MapSet.new([{:a, 1}])
    end
  end

  defp refute_match(original, rewritten) do
    assert matching(
             beam_file([function(:a, original)]),
             beam_file([function(:a, rewritten)]),
             []
           ) == MapSet.new()
  end
end
