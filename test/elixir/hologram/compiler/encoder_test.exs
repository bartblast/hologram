defmodule Hologram.Compiler.EncoderTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Encoder, except: [encode_ir: 2]

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])
  @fixtures_compiler_dir Path.join(@fixtures_dir, "compiler")

  defdelegate encode_ir(ir, context \\ %Context{}), to: Hologram.Compiler.Encoder

  # Encodes the heads of the given clauses, as those of a function.
  defp encode_clause_heads(clauses) do
    encode_elixir_function_clause_heads("Aaa.Bbb", :my_fun, 1, :public, clauses, %Context{
      module: Aaa.Bbb
    })
  end

  # Encodes the given guard, as the one of a function clause. The declarations of its literal sets
  # are left out.
  defp encode_guard(guard_ir) do
    clause = %IR.FunctionClause{
      params: [%IR.Variable{name: :x}],
      guards: [guard_ir],
      body: %IR.Block{expressions: [%IR.AtomType{value: :ok}]}
    }

    js = encode_clause_heads([clause])
    [_match, guard_js] = Regex.run(~r/guards: \[\(context\) => (.*)\]\}\]\);/, js)

    guard_js
  end

  # :erlang.orelse/2 calls nested to the left over the given operands, the way `or` and `in` nest
  defp orelse_chain_ir([first_ir | rest_irs]) do
    Enum.reduce(rest_irs, first_ir, fn operand_ir, acc ->
      %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [acc, operand_ir]
      }
    end)
  end

  # :erlang.=:=(left, right)
  defp strict_equality_ir(left_ir, right_ir) do
    %IR.RemoteFunctionCall{
      module: %IR.AtomType{value: :erlang},
      function: :"=:=",
      args: [left_ir, right_ir]
    }
  end

  describe "atom type" do
    test "nil" do
      # nil
      ir = %IR.AtomType{value: nil}

      assert encode_ir(ir) == ~s/Type.atom("nil")/
    end

    test "false" do
      # false
      ir = %IR.AtomType{value: false}

      assert encode_ir(ir) == ~s/Type.atom("false")/
    end

    test "true" do
      # true
      ir = %IR.AtomType{value: true}

      assert encode_ir(ir) == ~s/Type.atom("true")/
    end

    test "non-nil and non-boolean" do
      # :"aa\"bb\ncc"
      ir = %IR.AtomType{value: :"aa\"bb\ncc"}

      assert encode_ir(ir) == ~s/Type.atom("aa\\"bb\\ncc")/
    end
  end

  describe "bitstring pattern" do
    @context %Context{pattern?: true}

    test "no segments" do
      # <<>>
      ir = %IR.BitstringType{segments: []}

      assert encode_ir(ir, @context) == "Type.bitstringPattern([])"
    end

    test "single segment" do
      # <<1>>
      ir = %IR.BitstringType{
        segments: [
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 1},
            modifiers: [type: :integer]
          }
        ]
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.integer(1n), {type: "integer"})])/
    end

    test "multiple segments" do
      # <<1, 2>>
      ir = %IR.BitstringType{
        segments: [
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 1},
            modifiers: [type: :integer]
          },
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 2},
            modifiers: [type: :integer]
          }
        ]
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.integer(1n), {type: "integer"}), Type.bitstringSegment(Type.integer(2n), {type: "integer"})])/
    end
  end

  describe "bitstring type" do
    @context %Context{pattern?: false}

    test "no segments" do
      # <<>>
      ir = %IR.BitstringType{segments: []}

      assert encode_ir(ir, @context) == "Type.bitstring([])"
    end

    test "single segment" do
      # <<1>>
      ir = %IR.BitstringType{
        segments: [
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 1},
            modifiers: [type: :integer]
          }
        ]
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.bitstring([Type.bitstringSegment(Type.integer(1n), {type: "integer"})])/
    end

    test "multiple segments" do
      # <<1, 2>>
      ir = %IR.BitstringType{
        segments: [
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 1},
            modifiers: [type: :integer]
          },
          %IR.BitstringSegment{
            value: %IR.IntegerType{value: 2},
            modifiers: [type: :integer]
          }
        ]
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.bitstring([Type.bitstringSegment(Type.integer(1n), {type: "integer"}), Type.bitstringSegment(Type.integer(2n), {type: "integer"})])/
    end
  end

  describe "bitstring segment" do
    # If no type modifier is specified explicitely, a default one is given based on the value type
    test "only type modifier specified" do
      # <<123>>
      ir = %IR.BitstringSegment{
        value: %IR.IntegerType{value: 123},
        modifiers: [type: :integer]
      }

      assert encode_ir(ir) == ~s/Type.bitstringSegment(Type.integer(123n), {type: "integer"})/
    end

    test "all modifiers specified" do
      # <<123::integer-size(16)-unit(1)-signed-big>>
      ir = %IR.BitstringSegment{
        value: %IR.IntegerType{value: 123},
        modifiers: [
          type: :integer,
          size: %IR.IntegerType{value: 16},
          unit: 1,
          signedness: :signed,
          endianness: :big
        ]
      }

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.integer(123n), {type: "integer", size: Type.integer(16n), unit: 1n, signedness: "signed", endianness: "big"})/
    end

    test "single modifier specified" do
      # <<123::big>>
      ir = %IR.BitstringSegment{
        value: %IR.IntegerType{value: 123},
        modifiers: [type: :integer, endianness: :big]
      }

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.integer(123n), {type: "integer", endianness: "big"})/
    end

    test "from string type" do
      # <<"abc">>
      ir = %IR.BitstringSegment{value: %IR.StringType{value: "abc"}, modifiers: [type: "utf8"]}

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.string(\"abc\"), {type: "utf8"})/
    end

    test "from string type that is not valid UTF-8" do
      # <<255>> - the segment Macro.escape makes of the byte-aligned part of a bitstring.
      ir = %IR.BitstringSegment{
        value: %IR.StringType{value: <<255>>},
        modifiers: [type: :binary]
      }

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.bitstring("ff", "hex"), {type: "binary"})/
    end

    test "from non-string type" do
      # <<123::big>>
      ir = %IR.BitstringSegment{
        value: %IR.IntegerType{value: 123},
        modifiers: [type: :integer, endianness: :big]
      }

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.integer(123n), {type: "integer", endianness: "big"})/
    end
  end

  describe "bitstring segment, variable in a pattern" do
    defp clause_ir(segments, body_exprs) do
      %IR.FunctionClause{
        params: [%IR.BitstringType{segments: segments}],
        guards: [],
        body: %IR.Block{expressions: body_exprs}
      }
    end

    defp encode_clause_head(clause), do: encode_clause_heads([clause])

    defp segment_ir(value, modifiers \\ [type: :integer]) do
      %IR.BitstringSegment{value: value, modifiers: modifiers}
    end

    @x %IR.Variable{name: :x, version: 0}
    @x_js ~s/Type.bitstringSegment(Type.variablePattern("x_0"), {type: "integer"})/
    @placeholder_js ~s/Type.bitstringSegment(Type.matchPlaceholder(), {type: "integer"})/

    test "never read" do
      # (<<x>>) do :ok end
      js =
        [segment_ir(@x)]
        |> clause_ir([%IR.AtomType{value: :ok}])
        |> encode_clause_head()

      assert js =~ "Type.bitstringPattern([#{@placeholder_js}])"
    end

    test "never read, while another version of it is" do
      # (<<x>>) do x = 1; x end, where the second x has a version of its own
      other_x = %IR.Variable{name: :x, version: 1}
      match = %IR.MatchOperator{left: other_x, right: %IR.IntegerType{value: 1}}
      js = encode_clause_head(clause_ir([segment_ir(@x)], [match, other_x]))

      assert js =~ "Type.bitstringPattern([#{@placeholder_js}])"
    end

    test "read in the body" do
      # (<<x>>) do x end
      js = encode_clause_head(clause_ir([segment_ir(@x)], [@x]))

      assert js =~ "Type.bitstringPattern([#{@x_js}])"
    end

    test "read only in a nested anonymous function" do
      # (<<x>>) do fn -> x end end
      fun = %IR.AnonymousFunctionType{
        arity: 0,
        clauses: [
          %IR.FunctionClause{params: [], guards: [], body: %IR.Block{expressions: [@x]}}
        ]
      }

      js = encode_clause_head(clause_ir([segment_ir(@x)], [fun]))

      assert js =~ "Type.bitstringPattern([#{@x_js}])"
    end

    test "read as the size of a later segment" do
      # (<<x, _::binary-size(x)>>) do :ok end
      rest = segment_ir(%IR.MatchPlaceholder{}, type: :binary, size: @x)
      js = encode_clause_head(clause_ir([segment_ir(@x), rest], [%IR.AtomType{value: :ok}]))

      assert js =~ "Type.bitstringPattern([#{@x_js}, "
    end

    test "bound twice" do
      # (<<x, x>>) do :ok end
      js =
        encode_clause_head(
          clause_ir([segment_ir(@x), segment_ir(@x)], [%IR.AtomType{value: :ok}])
        )

      assert js =~ "Type.bitstringPattern([#{@x_js}, #{@x_js}])"
    end

    test "without a version" do
      # (<<x>>) do :ok end
      js =
        [segment_ir(%IR.Variable{name: :x})]
        |> clause_ir([%IR.AtomType{value: :ok}])
        |> encode_clause_head()

      assert js =~
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"})])/
    end

    test "never read, in a segment that isn't an integer one" do
      # (<<x::binary>>) do :ok end
      js =
        encode_clause_head(clause_ir([segment_ir(@x, type: :binary)], [%IR.AtomType{value: :ok}]))

      assert js =~
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern("x_0"), {type: "binary"})])/
    end

    test "in a compiled module" do
      source = """
      defmodule Hologram.Compiler.EncoderTest.UnusedVariables do
        @compile :debug_info

        def unused(<<x, r::binary>>), do: r
        def read(<<x, r::binary>>), do: {x, r}
        def read_in_guard(<<x, r::binary>>) when x > 1, do: r
        def rebound(<<x, r::binary>>), do: (x = r; x)
        def read_in_fn(<<x, _r::binary>>), do: fn -> x end
      end
      """

      {[{module, binary}], _diagnostics} =
        Code.with_diagnostics(fn -> Code.compile_string(source) end)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      functions =
        module
        |> IR.for_module(binary)
        |> IR.aggregate_module_funs()

      placeholder? =
        Map.new(functions, fn {{function, _arity}, {_visibility, clauses}} ->
          {function, encode_clause_heads(clauses) =~ @placeholder_js}
        end)

      assert %{
               unused: true,
               read: false,
               read_in_guard: false,
               rebound: true,
               read_in_fn: false
             } = placeholder?
    end

    test "outside a function clause" do
      # <<x>>
      ir = %IR.BitstringType{segments: [segment_ir(@x)]}

      assert encode_ir(ir, %Context{pattern?: true}) == "Type.bitstringPattern([#{@x_js}])"
    end
  end

  describe "cons operator" do
    # [1 | [2, 3]]
    @cons_operator_ir %IR.ConsOperator{
      head: %IR.IntegerType{value: 1},
      tail: %IR.ListType{data: [%IR.IntegerType{value: 2}, %IR.IntegerType{value: 3}]}
    }

    test "not inside pattern" do
      assert encode_ir(@cons_operator_ir, %Context{pattern?: false}) ==
               "Interpreter.consOperator(Type.integer(1n), Type.list([Type.integer(2n), Type.integer(3n)]))"
    end

    test "inside pattern" do
      assert encode_ir(@cons_operator_ir, %Context{pattern?: true}) ==
               "Type.consPattern(Type.integer(1n), Type.list([Type.integer(2n), Type.integer(3n)]))"
    end
  end

  test "dot operator" do
    # my_module.my_key
    ir = %IR.DotOperator{
      left: %IR.Variable{name: :my_module},
      right: %IR.AtomType{value: :my_key}
    }

    assert encode_ir(ir) ==
             "Interpreter.dotOperator(context.vars.my_module, Type.atom(\"my_key\"))"
  end

  describe "encode_module_metadata_registration/2" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      :ok
    end

    test "registers the metadata of each module the bundle defines" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Hologram.Reflection], nil) ==
               ~s/ERTS.registerModuleMetadata({"Hologram.Reflection": {app: "hologram", file: "lib\/hologram\/reflection.ex"}});/
    end

    test "registers nothing when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)

      assert encode_module_metadata_registration([Hologram.Reflection], nil) == ""
    end

    test "registers nothing for a module that can't be loaded" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Aaa.Bbb], nil) == ""
    end

    test "renders a module from the map without reading the module" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{Aaa.Bbb => %{app: :my_app, file: "lib/aaa/bbb.ex"}}

      assert encode_module_metadata_registration([Aaa.Bbb], module_metadata) ==
               ~s/ERTS.registerModuleMetadata({"Aaa.Bbb": {app: "my_app", file: "lib\/aaa\/bbb.ex"}});/
    end

    test "reads a module absent from the map from the loaded module" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Hologram.Reflection], %{}) ==
               encode_module_metadata_registration([Hologram.Reflection], nil)
    end

    test "omits an application the map does not know" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{Aaa.Bbb => %{app: nil, file: "x.ex"}}

      assert encode_module_metadata_registration([Aaa.Bbb], module_metadata) ==
               ~s/ERTS.registerModuleMetadata({"Aaa.Bbb": {file: "x.ex"}});/
    end

    test "escapes the module name" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{:"Elixir.Aaa\"Bbb\\Ccc" => %{app: nil, file: "x.ex"}}

      assert encode_module_metadata_registration([:"Elixir.Aaa\"Bbb\\Ccc"], module_metadata) ==
               ~S'ERTS.registerModuleMetadata({"Aaa\"Bbb\\Ccc": {file: "x.ex"}});'
    end

    test "registers nothing when client stacktraces are disabled, whatever the map holds" do
      Application.put_env(:hologram, :client_stacktraces, false)

      module_metadata = %{Aaa.Bbb => %{app: :my_app, file: "lib/aaa/bbb.ex"}}

      assert encode_module_metadata_registration([Aaa.Bbb], module_metadata) == ""
    end
  end

  describe "encode_elixir_function_clause_heads/6" do
    test "declares the literal sets of its guards in front of the registration" do
      # (x) when :erlang.orelse(:erlang.=:=(x, :a), :erlang.=:=(x, :b)) do
      #  :expr_1
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :b})
        ])

      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [guard_ir],
        body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]},
        line: 3,
        blame: %{params: ["x"], guards: [{:or, {:leaf, "x === :a"}, {:leaf, "x === :b"}}]}
      }

      result =
        encode_elixir_function_clause_heads("Aaa.Bbb", :my_fun, 1, :public, [clause], %Context{
          module: Aaa.Bbb
        })

      expected =
        normalize_newlines("""
        {
        const s0 = Interpreter.literalSet(() => [Type.atom("a"), Type.atom("b")]);
        Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], blame: {params: ["x"], guards: [{operator: "or", operands: [{source: "x === :a", test: (context) => Erlang["=:=/2"](context.vars.x, Type.atom("a"))}, {source: "x === :b", test: (context) => Erlang["=:=/2"](context.vars.x, Type.atom("b"))}]}]}}]);
        }\
        """)

      assert result == expected
    end

    test "declares one set for two guards that look up in the same literals" do
      # def my_fun(x) when x === :a or x === :b, do: :expr_1
      # def my_fun(x) when x === :a or x === :b, do: :expr_2
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :b})
        ])

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [guard_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
        },
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [guard_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_2}]}
        }
      ]

      expected =
        normalize_newlines("""
        {
        const s0 = Interpreter.literalSet(() => [Type.atom("a"), Type.atom("b")]);
        Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))]}, {params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))]}]);
        }\
        """)

      assert encode_clause_heads(clauses) == expected
    end

    test "declares the literal sets of its guards in the order they are used" do
      # def my_fun(x) when x === :a or x === "b", do: :expr_1
      # def my_fun(x) when x === 1 or x === 2.5, do: :expr_2
      first_guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.StringType{value: "b"})
        ])

      second_guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.FloatType{value: 2.5})
        ])

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [first_guard_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
        },
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [second_guard_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_2}]}
        }
      ]

      expected =
        normalize_newlines("""
        {
        const s0 = Interpreter.literalSet(() => [Type.atom("a"), Type.bitstring("b")]);
        const s1 = Interpreter.literalSet(() => [Type.integer(1n), Type.float(2.5)]);
        Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))]}, {params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s1.has(context.vars.x))]}]);
        }\
        """)

      assert encode_clause_heads(clauses) == expected
    end

    test "leaves nothing in the process dictionary" do
      # def my_fun(x) when x === :a or x === :b, do: :expr_1
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :b})
        ])

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [guard_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
        }
      ]

      keys_before = Process.get_keys()

      encode_clause_heads(clauses)

      assert Process.get_keys() == keys_before
    end

    test "numbers the sets of each function from zero" do
      # def my_fun(x) when x === :a or x === :b, do: :expr_1
      # def my_fun(x) when x === :c or x === :d, do: :expr_1
      clauses = fn first, second ->
        guard_ir =
          orelse_chain_ir([
            strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: first}),
            strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: second})
          ])

        [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [guard_ir],
            body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
          }
        ]
      end

      encode_clause_heads(clauses.(:a, :b))

      assert encode_clause_heads(clauses.(:c, :d)) =~
               ~s'const s0 = Interpreter.literalSet(() => [Type.atom("c"), Type.atom("d")]);'
    end

    test "leaves nothing in the process dictionary when encoding raises" do
      # def my_fun(x) when x === :a or x === :b when <IR the encoder has no clause for>, do: :expr_1
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :b})
        ])

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [guard_ir, :not_ir],
          body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
        }
      ]

      keys_before = Process.get_keys()

      assert_raise FunctionClauseError, fn ->
        encode_clause_heads(clauses)
      end

      assert Process.get_keys() == keys_before
    end

    test "encodes the clause heads without their bodies" do
      # (x) when :erlang.is_integer(x) do
      #  :expr_1
      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :x}]
          }
        ],
        body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]},
        line: 3,
        blame: %{params: ["x"], guards: [{:leaf, "is_integer(x)"}]}
      }

      result =
        encode_elixir_function_clause_heads("Aaa.Bbb", :my_fun, 1, :public, [clause], %Context{
          module: Aaa.Bbb
        })

      assert result ==
               ~s/Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Erlang["is_integer\/1"](context.vars.x)], blame: {params: ["x"], guards: [{source: "is_integer(x)", test: (context) => Erlang["is_integer\/1"](context.vars.x)}]}}]);/
    end

    test "omits the blame metadata when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # (x) do
      #  :expr_1
      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]},
        blame: %{params: ["x"], guards: []}
      }

      result =
        encode_elixir_function_clause_heads("Aaa.Bbb", :my_fun, 1, :public, [clause], %Context{
          module: Aaa.Bbb
        })

      assert result ==
               ~s/Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: []}]);/
    end

    test "escapes the module name" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # (x) do
      #  :expr_1
      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]},
        blame: %{params: ["x"], guards: []}
      }

      result =
        encode_elixir_function_clause_heads(
          ~S'Aaa"Bbb\Ccc',
          :my_fun,
          1,
          :public,
          [clause],
          %Context{module: Aaa.Bbb}
        )

      assert result ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa\"Bbb\\Ccc", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: []}]);'
    end

    test "escapes the function name" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # (x) do
      #  :expr_1
      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]},
        blame: %{params: ["x"], guards: []}
      }

      result =
        encode_elixir_function_clause_heads(
          "Aaa.Bbb",
          :"a\"b\\c\nd",
          1,
          :public,
          [clause],
          %Context{module: Aaa.Bbb}
        )

      assert result ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "a\"b\\c\nd", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: []}]);'
    end
  end

  describe "encode_async_erlang_function/4" do
    test "when function has an async version" do
      result =
        encode_async_erlang_function(:erlang_fixture, :with_async, 1, @fixtures_compiler_dir)

      expected =
        normalize_newlines("""
        Interpreter.defineAsyncErlangFunction("erlang_fixture", "with_async", 1, async (fun) => {
            return await fun(1);
          });\
        """)

      assert result == expected
    end

    test "when function has no async version" do
      assert_raise ArgumentError,
                   "no async version of :erlang_fixture.no_comments/1 in #{@fixtures_compiler_dir}",
                   fn ->
                     encode_async_erlang_function(
                       :erlang_fixture,
                       :no_comments,
                       1,
                       @fixtures_compiler_dir
                     )
                   end
    end

    test "escapes the function name" do
      result = encode_async_erlang_function(:erlang_fixture, :"a<b", 1, @fixtures_compiler_dir)

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineAsyncErlangFunction("erlang_fixture", "a\u{3C}b", 1, '
             )
    end
  end

  describe "encode_erlang_function/4" do
    test "when function is implemented" do
      result = encode_erlang_function(:erlang, :+, 2, @erlang_js_dir)

      expected =
        normalize_newlines("""
        Interpreter.defineErlangFunction("erlang", "+", 2, (left, right) => {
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
          });\
        """)

      assert result == expected
    end

    test "when function is not implemented" do
      result = encode_erlang_function(:erlang, :not_implemented, 2, @erlang_js_dir)

      assert result ==
               ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "not_implemented", 2);/
    end

    test "escapes the module name" do
      result = encode_erlang_function(:"aaa\"bbb\\ccc", :not_implemented, 2, @erlang_js_dir)

      assert result ==
               ~S'Interpreter.defineNotImplementedErlangFunction("aaa\"bbb\\ccc", "not_implemented", 2);'
    end

    test "escapes the function name when the function is implemented" do
      result = encode_erlang_function(:erlang, :<, 2, @erlang_js_dir)

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineErlangFunction("erlang", "\u{3C}", 2, '
             )
    end

    test "escapes the function name when the function is not implemented" do
      result = encode_erlang_function(:erlang, :"a\"b\\c\nd", 2, @erlang_js_dir)

      assert result ==
               ~S'Interpreter.defineNotImplementedErlangFunction("erlang", "a\"b\\c\nd", 2);'
    end
  end

  test "float type" do
    # 1.23
    assert encode_ir(%IR.FloatType{value: 1.23}) == "Type.float(1.23)"
  end

  describe "encode_waiting_remote_call/4" do
    test "awaits a function in the async set the plain way" do
      async_mfas = MapSet.new([{Aaa.Bbb, :my_fun, 1}])

      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :my_fun, 1}, "x", async_mfas) ==
               ~s'(await Ref["my_fun/1"](x))'
    end

    test "awaits an Erlang function in the async set the plain way" do
      async_mfas = MapSet.new([{:aaa_bbb, :my_fun, 1}])

      assert encode_waiting_remote_call("Ref", {:aaa_bbb, :my_fun, 1}, "x", async_mfas) ==
               ~s'(await Ref["my_fun/1"](x))'
    end

    test "awaits the waiting version of an Elixir function" do
      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :my_fun, 2}, "x, y", MapSet.new()) ==
               ~s'(await Ref["my_fun@async/2"](x, y))'
    end

    test "awaits the waiting version of an Erlang function with an async port" do
      assert encode_waiting_remote_call("Ref", {:lists, :map, 2}, "x, y", MapSet.new()) ==
               ~s'(await Ref["map@async/2"](x, y))'
    end

    test "awaits an Erlang function outside the :erlang module through what the interpreter finds" do
      assert encode_waiting_remote_call("Ref", {:lists, :reverse, 1}, "x", MapSet.new()) ==
               ~s'(await Interpreter.waitingFunction(Ref, "reverse", 1)(x))'
    end

    test "calls a manually ported Elixir function the plain way" do
      assert encode_waiting_remote_call("Ref", {Kernel, :inspect, 1}, "x", MapSet.new()) ==
               ~s'Ref["inspect/1"](x)'
    end

    test "calls an :erlang function without an async port the plain way" do
      assert encode_waiting_remote_call("Erlang", {:erlang, :+, 2}, "x, y", MapSet.new()) ==
               ~s'Erlang["+/2"](x, y)'
    end

    test "escapes the function name" do
      assert encode_waiting_remote_call("Ref", {:aaa_bbb, :"a\"b", 0}, "", MapSet.new()) ==
               ~S'(await Interpreter.waitingFunction(Ref, "a\"b", 0)())'

      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :"a\"b", 0}, "", MapSet.new()) ==
               ~S'(await Ref["a\"b@async/0"]())'
    end
  end

  describe "function clause" do
    test "without guard" do
      # (x, y) do
      #  :expr_1
      #  :expr_2
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}, %IR.AtomType{value: :expr_2}]
        }
      }

      assert encode_clause_heads([ir]) ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: []}]);'
    end

    test "with single guard" do
      # (x, y) when :erlang.is_integer(x) do
      #  :expr_1
      #  :expr_2
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :x}]
          }
        ],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}, %IR.AtomType{value: :expr_2}]
        }
      }

      assert encode_clause_heads([ir]) ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [(context) => Erlang["is_integer/1"](context.vars.x)]}]);'
    end

    test "with multiple guards" do
      # (x, y) when :erlang.is_integer(x) when :erlang.is_integer(y) do
      #  :expr_1
      #  :expr_2
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :x}]
          },
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :y}]
          }
        ],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}, %IR.AtomType{value: :expr_2}]
        }
      }

      assert encode_clause_heads([ir]) ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [(context) => Erlang["is_integer/1"](context.vars.x), (context) => Erlang["is_integer/1"](context.vars.y)]}]);'
    end

    test "with match operator in param" do
      # (x = 1 = y) do
      #  :ok
      ir = %IR.FunctionClause{
        params: [
          %IR.MatchOperator{
            left: %IR.Variable{name: :x},
            right: %IR.MatchOperator{
              left: %IR.IntegerType{value: 1},
              right: %IR.Variable{name: :y}
            }
          }
        ],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        }
      }

      assert encode_clause_heads([ir]) ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.matchPattern(Type.variablePattern("x"), Type.matchPattern(Type.integer(1n), Type.variablePattern("y")))], guards: []}]);'
    end

    test "with blame metadata for a chain nested on the right" do
      # (x) when :erlang.orelse(:erlang.=:=(x, 1), :erlang.orelse(:erlang.=:=(x, 2), :erlang.=:=(x, 3))) do
      #  :expr_1
      equals_ir = fn value ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :"=:=",
          args: [%IR.Variable{name: :x}, %IR.IntegerType{value: value}]
        }
      end

      orelse_ir = fn left, right ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :orelse,
          args: [left, right]
        }
      end

      first_ir = equals_ir.(1)
      second_ir = equals_ir.(2)
      third_ir = equals_ir.(3)

      right_ir = orelse_ir.(second_ir, third_ir)
      guard_ir = orelse_ir.(first_ir, right_ir)

      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [guard_ir],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{
          params: ["x"],
          guards: [{:or, {:leaf, "x === 1"}, {:or, {:leaf, "x === 2"}, {:leaf, "x === 3"}}}]
        }
      }

      assert encode_clause_heads([ir]) =~
               ~s/blame: {params: ["x"], guards: [{operator: "or", operands: [{source: "x === 1", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(1n))}, {operator: "or", operands: [{source: "x === 2", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(2n))}, {source: "x === 3", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(3n))}]}]}]}}/
    end

    test "with blame metadata for a chain of three operands" do
      # (x) when :erlang.orelse(:erlang.orelse(:erlang.=:=(x, 1), :erlang.=:=(x, 2)), :erlang.=:=(x, 3)) do
      #  :expr_1
      equals_ir = fn value ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :"=:=",
          args: [%IR.Variable{name: :x}, %IR.IntegerType{value: value}]
        }
      end

      orelse_ir = fn left, right ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :orelse,
          args: [left, right]
        }
      end

      first_ir = equals_ir.(1)
      second_ir = equals_ir.(2)
      third_ir = equals_ir.(3)

      left_ir = orelse_ir.(first_ir, second_ir)
      guard_ir = orelse_ir.(left_ir, third_ir)

      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [guard_ir],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{
          params: ["x"],
          guards: [{:or, {:or, {:leaf, "x === 1"}, {:leaf, "x === 2"}}, {:leaf, "x === 3"}}]
        }
      }

      assert encode_clause_heads([ir]) =~
               ~s/blame: {params: ["x"], guards: [{operator: "or", operands: [{source: "x === 1", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(1n))}, {source: "x === 2", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(2n))}, {source: "x === 3", test: (context) => Erlang["=:=\/2"](context.vars.x, Type.integer(3n))}]}]}}/
    end

    test "with blame metadata for a clause without guards" do
      # (x) do
      #  :expr_1
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{params: ["x"], guards: []}
      }

      assert encode_clause_heads([ir]) ==
               ~S'Interpreter.defineFunctionClauseHeads("Aaa.Bbb", "my_fun", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [], blame: {params: ["x"], guards: []}}]);'
    end

    test "with blame metadata for a guard split at its and/or operators" do
      # (x) when :erlang.is_integer(x) andalso :erlang.>(x, 1) do
      #  :expr_1
      left_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :is_integer,
        args: [%IR.Variable{name: :x}]
      }

      right_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :>,
        args: [%IR.Variable{name: :x}, %IR.IntegerType{value: 1}]
      }

      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [left_ir, right_ir]
          }
        ],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{
          params: ["x"],
          guards: [{:and, {:leaf, "is_integer(x)"}, {:leaf, "x > 1"}}]
        }
      }

      assert encode_clause_heads([ir]) =~
               ~s/blame: {params: ["x"], guards: [{operator: "and", operands: [{source: "is_integer(x)", test: (context) => Erlang["is_integer\/1"](context.vars.x)}, {source: "x > 1", test: (context) => Erlang[">\/2"](context.vars.x, Type.integer(1n))}]}]}}/
    end

    test "with blame metadata for a leaf that stands for a chain of the guard's operator" do
      # (x, y) when :erlang.andalso(struct_check, :erlang.>(y, 1)) do
      #  :expr_1
      #
      # where struct_check is :erlang.andalso(:erlang.is_map(x), :erlang.is_map_key(:__struct__, x)),
      # which the server renders as one expression, is_struct(x)
      is_map_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :is_map,
        args: [%IR.Variable{name: :x}]
      }

      is_map_key_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :is_map_key,
        args: [%IR.AtomType{value: :__struct__}, %IR.Variable{name: :x}]
      }

      greater_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :>,
        args: [%IR.Variable{name: :y}, %IR.IntegerType{value: 1}]
      }

      andalso_ir = fn left, right ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :andalso,
          args: [left, right]
        }
      end

      struct_check_ir = andalso_ir.(is_map_ir, is_map_key_ir)
      guard_ir = andalso_ir.(struct_check_ir, greater_ir)

      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
        guards: [guard_ir],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{
          params: ["x", "y"],
          guards: [{:and, {:leaf, "is_struct(x)"}, {:leaf, "y > 1"}}]
        }
      }

      assert encode_clause_heads([ir]) =~
               ~s/blame: {params: ["x", "y"], guards: [{operator: "and", operands: [{source: "is_struct(x)", test: (context) => (Interpreter.toBoolean(Erlang["is_map\/1"](context.vars.x)) ? Erlang["is_map_key\/2"](Type.atom("__struct__"), context.vars.x) : Type.boolean(false))}, {source: "y > 1", test: (context) => Erlang[">\/2"](context.vars.y, Type.integer(1n))}]}]}}/
    end
  end

  test "integer type" do
    # 123
    assert encode_ir(%IR.IntegerType{value: 123}) == "Type.integer(123n)"
  end

  describe "list type" do
    test "empty" do
      # []
      assert encode_ir(%IR.ListType{data: []}) == "Type.list([])"
    end

    test "non-empty" do
      # [1, :abc]
      ir = %IR.ListType{
        data: [
          %IR.IntegerType{value: 1},
          %IR.AtomType{value: :abc}
        ]
      }

      assert encode_ir(ir) == ~s/Type.list([Type.integer(1n), Type.atom("abc")])/
    end
  end

  describe "literal run" do
    test "a call as the subject makes a run in a guard" do
      # elem(t, 0) === 1 or elem(t, 0) === 2
      subject_ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :element,
        args: [%IR.IntegerType{value: 1}, %IR.Variable{name: :t}]
      }

      ir =
        orelse_chain_ir([
          strict_equality_ir(subject_ir, %IR.IntegerType{value: 1}),
          strict_equality_ir(subject_ir, %IR.IntegerType{value: 2})
        ])

      assert encode_guard(ir) ==
               ~s'Type.boolean(s0.has(Erlang["element/2"](Type.integer(1n), context.vars.t)))'
    end

    test "a chain that is one run" do
      # x === 1 or x === 2 or x === 3
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 3})
        ])

      assert encode_guard(ir) ==
               ~s'Type.boolean(s0.has(context.vars.x))'
    end

    test "a comparison with a term that is not a literal ends a run" do
      # x === 1 or x === 2 or x === y or x === 3
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.Variable{name: :y}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 3})
        ])

      assert encode_guard(ir) ==
               ~s'(s0.has(context.vars.x) || Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, context.vars.y)) ? Type.boolean(true) : Erlang["=:=/2"](context.vars.x, Type.integer(3n)))'
    end

    test "a list or a tuple holding a term that is not a literal is not a literal" do
      # x === [y] or x === {1, y}
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.ListType{data: [%IR.Variable{name: :y}]}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.TupleType{
            data: [%IR.IntegerType{value: 1}, %IR.Variable{name: :y}]
          })
        ])

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.list([context.vars.y]))) ? Type.boolean(true) : Erlang["=:=/2"](context.vars.x, Type.tuple([Type.integer(1n), context.vars.y])))'
    end

    test "a literal on the left of a comparison makes no run" do
      # 1 === x or 2 === x
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.IntegerType{value: 1}, %IR.Variable{name: :x}),
          strict_equality_ir(%IR.IntegerType{value: 2}, %IR.Variable{name: :x})
        ])

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](Type.integer(1n), context.vars.x)) ? Type.boolean(true) : Erlang["=:=/2"](Type.integer(2n), context.vars.x))'
    end

    test "a run after another operand" do
      # is_atom(x) or x === 1 or x === 2
      ir =
        orelse_chain_ir([
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_atom,
            args: [%IR.Variable{name: :x}]
          },
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
        ])

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["is_atom/1"](context.vars.x)) ? Type.boolean(true) : Type.boolean(s0.has(context.vars.x)))'
    end

    test "a run as a tested operand of an :erlang.andalso/2 chain" do
      # (x === 1 or x === 2) and is_integer(x)
      ir =
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :andalso,
          args: [
            orelse_chain_ir([
              strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
              strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
            ]),
            %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :is_integer,
              args: [%IR.Variable{name: :x}]
            }
          ]
        }

      assert encode_guard(ir) ==
               ~s'((s0.has(context.vars.x)) ? Erlang["is_integer/1"](context.vars.x) : Type.boolean(false))'
    end

    test "a run as the last operand of an :erlang.andalso/2 chain" do
      # is_integer(x) and (x === 1 or x === 2)
      ir =
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :andalso,
          args: [
            %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :is_integer,
              args: [%IR.Variable{name: :x}]
            },
            orelse_chain_ir([
              strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
              strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
            ])
          ]
        }

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["is_integer/1"](context.vars.x)) ? Type.boolean(s0.has(context.vars.x)) : Type.boolean(false))'
    end

    test "a run before another operand" do
      # x === 1 or x === 2 or is_atom(x)
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_atom,
            args: [%IR.Variable{name: :x}]
          }
        ])

      assert encode_guard(ir) ==
               ~s'(s0.has(context.vars.x) ? Type.boolean(true) : Erlang["is_atom/1"](context.vars.x))'
    end

    test "a single comparison is not a run" do
      # x === 1 or is_atom(x)
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_atom,
            args: [%IR.Variable{name: :x}]
          }
        ])

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.integer(1n))) ? Type.boolean(true) : Erlang["is_atom/1"](context.vars.x))'
    end

    test "an :erlang.andalso/2 chain of comparisons is not a run" do
      # x === 1 and x === 2
      ir =
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :andalso,
          args: [
            strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
            strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
          ]
        }

      assert encode_guard(ir) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.integer(1n))) ? Erlang["=:=/2"](context.vars.x, Type.integer(2n)) : Type.boolean(false))'
    end

    test "literals of every kind make a run" do
      # x === :a or x === 1.5 or x === 1 or x === [1, :a] or x === "abc" or x === {1, :a}
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.FloatType{value: 1.5}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.ListType{
            data: [%IR.IntegerType{value: 1}, %IR.AtomType{value: :a}]
          }),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.StringType{value: "abc"}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.TupleType{
            data: [%IR.IntegerType{value: 1}, %IR.AtomType{value: :a}]
          })
        ])

      clause = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [ir],
        body: %IR.Block{expressions: [%IR.AtomType{value: :ok}]}
      }

      js = encode_clause_heads([clause])

      assert js =~
               ~s'const s0 = Interpreter.literalSet(() => [Type.atom("a"), Type.float(1.5), Type.integer(1n), Type.list([Type.integer(1n), Type.atom("a")]), Type.bitstring("abc"), Type.tuple([Type.integer(1n), Type.atom("a")])]);'

      assert js =~ "guards: [(context) => Type.boolean(s0.has(context.vars.x))]"
    end

    test "runs of different literals get sets numbered in the order they are used" do
      # x === 1 or x === 2 or y === 3 or y === 4
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          strict_equality_ir(%IR.Variable{name: :y}, %IR.IntegerType{value: 3}),
          strict_equality_ir(%IR.Variable{name: :y}, %IR.IntegerType{value: 4})
        ])

      assert encode_guard(ir) ==
               ~s'(s0.has(context.vars.x) ? Type.boolean(true) : Type.boolean(s1.has(context.vars.y)))'
    end

    test "runs of the same literals share a set" do
      # x === 1 or x === 2 or y === 1 or y === 2
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          strict_equality_ir(%IR.Variable{name: :y}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :y}, %IR.IntegerType{value: 2})
        ])

      assert encode_guard(ir) ==
               ~s'(s0.has(context.vars.x) ? Type.boolean(true) : Type.boolean(s0.has(context.vars.y)))'
    end
  end

  describe "map type" do
    test "empty" do
      # %{}
      assert encode_ir(%IR.MapType{data: []}) == "Type.map([])"
    end

    test "single key" do
      # %{a: 1}
      ir = %IR.MapType{
        data: [
          {
            %IR.AtomType{value: :a},
            %IR.IntegerType{value: 1}
          }
        ]
      }

      assert encode_ir(ir) == ~s/Type.map([[Type.atom("a"), Type.integer(1n)]])/
    end

    test "multiple keys" do
      # %{a: 1, b: 2}
      ir = %IR.MapType{
        data: [
          {%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}},
          {%IR.AtomType{value: :b}, %IR.IntegerType{value: 2}}
        ]
      }

      assert encode_ir(ir) ==
               ~s/Type.map([[Type.atom("a"), Type.integer(1n)], [Type.atom("b"), Type.integer(2n)]])/
    end

    test "keys are sorted" do
      # %{x: 9, b: 1, a: 2, y: 8}
      ir = %IR.MapType{
        data: [
          {%IR.AtomType{value: :x}, %IR.IntegerType{value: 9}},
          {%IR.AtomType{value: :b}, %IR.IntegerType{value: 1}},
          {%IR.AtomType{value: :a}, %IR.IntegerType{value: 2}},
          {%IR.AtomType{value: :y}, %IR.IntegerType{value: 8}}
        ]
      }

      assert encode_ir(ir) ==
               ~s/Type.map([[Type.atom("a"), Type.integer(2n)], [Type.atom("b"), Type.integer(1n)], [Type.atom("x"), Type.integer(9n)], [Type.atom("y"), Type.integer(8n)]])/
    end
  end

  describe "match operator" do
    @context %Context{pattern?: true}

    test "variable on the left" do
      # (x = 1)
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.IntegerType{value: 1}
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.matchPattern(Type.variablePattern("x"), Type.integer(1n))/
    end

    test "variable on the right" do
      # (1 = x)
      ir = %IR.MatchOperator{
        left: %IR.IntegerType{value: 1},
        right: %IR.Variable{name: :x}
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.matchPattern(Type.integer(1n), Type.variablePattern("x"))/
    end

    test "nested" do
      # (x = 1 = y)
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.MatchOperator{
          left: %IR.IntegerType{value: 1},
          right: %IR.Variable{name: :y}
        }
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.matchPattern(Type.variablePattern("x"), Type.matchPattern(Type.integer(1n), Type.variablePattern("y")))/
    end

    test "inside tuples" do
      # ({a = b, 2} = {1, c = d})
      ir = %IR.MatchOperator{
        left: %IR.TupleType{
          data: [
            %IR.MatchOperator{left: %IR.Variable{name: :a}, right: %IR.Variable{name: :b}},
            %IR.IntegerType{value: 2}
          ]
        },
        right: %IR.TupleType{
          data: [
            %IR.IntegerType{value: 1},
            %IR.MatchOperator{left: %IR.Variable{name: :c}, right: %IR.Variable{name: :d}}
          ]
        }
      }

      assert encode_ir(ir, @context) ==
               ~s/Type.matchPattern(Type.tuple([Type.matchPattern(Type.variablePattern("a"), Type.variablePattern("b")), Type.integer(2n)]), Type.tuple([Type.integer(1n), Type.matchPattern(Type.variablePattern("c"), Type.variablePattern("d"))]))/
    end
  end

  test "match placeholder" do
    # _abc
    assert encode_ir(%IR.MatchPlaceholder{}) == "Type.matchPlaceholder()"
  end

  describe "remote function call" do
    test "called on a module alias" do
      # Aaa.Bbb.Ccc.my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb.Ccc},
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      assert encode_ir(ir) ==
               "(globalThis.Elixir_Aaa_Bbb_Ccc ?? Interpreter.missingModule(\"Elixir.Aaa.Bbb.Ccc\"))[\"my_fun!/2\"](Type.integer(1n), Type.integer(2n))"
    end

    test "called on the :erlang module, which the client always has" do
      # :erlang.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{module: Aaa.Bbb}) == ~s'Erlang["my_fun/1"](Type.integer(1n))'
    end

    test "called on the module being compiled, which the client always has" do
      # Aaa.Bbb.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{module: Aaa.Bbb}) ==
               ~s'Elixir_Aaa_Bbb["my_fun/1"](Type.integer(1n))'
    end

    test "called on an Erlang module" do
      # :aaa_bbb.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :aaa_bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{module: Aaa.Bbb}) ==
               ~s'(globalThis.Erlang_Aaa_Bbb ?? Interpreter.missingModule("aaa_bbb"))["my_fun/1"](Type.integer(1n))'
    end

    test ":erlang.andalso/2 call" do
      # :erlang.andalso(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :andalso,
        args: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) ? Type.integer(2n) : Type.boolean(false))"
    end

    test ":erlang.andalso/2 chain" do
      # :erlang.andalso(:erlang.andalso(1, 2), 3)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :andalso,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
          },
          %IR.IntegerType{value: 3}
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) && Interpreter.toBoolean(Type.integer(2n)) ? Type.integer(3n) : Type.boolean(false))"
    end

    test ":erlang.andalso/2 with an :erlang.orelse/2 chain as a tested operand" do
      # :erlang.andalso(:erlang.orelse(1, 2), 3)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :andalso,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
          },
          %IR.IntegerType{value: 3}
        ]
      }

      assert encode_ir(ir) ==
               "((Interpreter.toBoolean(Type.integer(1n)) || Interpreter.toBoolean(Type.integer(2n))) ? Type.integer(3n) : Type.boolean(false))"
    end

    test ":erlang.orelse/2 call" do
      # :erlang.orelse(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) ? Type.boolean(true) : Type.integer(2n))"
    end

    test ":erlang.orelse/2 chain nested to the left" do
      # :erlang.orelse(:erlang.orelse(1, 2), 3)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
          },
          %IR.IntegerType{value: 3}
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) || Interpreter.toBoolean(Type.integer(2n)) ? Type.boolean(true) : Type.integer(3n))"
    end

    test ":erlang.orelse/2 chain nested to the right" do
      # :erlang.orelse(1, :erlang.orelse(2, 3))
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.IntegerType{value: 1},
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 2}, %IR.IntegerType{value: 3}]
          }
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) || Interpreter.toBoolean(Type.integer(2n)) ? Type.boolean(true) : Type.integer(3n))"
    end

    test ":erlang.orelse/2 with an :erlang.andalso/2 chain as a tested operand" do
      # :erlang.orelse(:erlang.andalso(1, 2), 3)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
          },
          %IR.IntegerType{value: 3}
        ]
      }

      assert encode_ir(ir) ==
               "((Interpreter.toBoolean(Type.integer(1n)) && Interpreter.toBoolean(Type.integer(2n))) ? Type.boolean(true) : Type.integer(3n))"
    end

    test ":erlang.orelse/2 with an :erlang.andalso/2 chain as the last operand" do
      # :erlang.orelse(1, :erlang.andalso(2, 3))
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.IntegerType{value: 1},
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [%IR.IntegerType{value: 2}, %IR.IntegerType{value: 3}]
          }
        ]
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) ? Type.boolean(true) : (Interpreter.toBoolean(Type.integer(2n)) ? Type.integer(3n) : Type.boolean(false)))"
    end

    test "escapes the function name" do
      # Aaa.Bbb."a\"b\\c\nd"()
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :"a\"b\\c\nd",
        args: []
      }

      assert encode_ir(ir) ==
               ~S'(globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["a\"b\\c\nd/0"]()'
    end

    test "names a function called nil" do
      # Aaa.Bbb.nil()
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: nil,
        args: []
      }

      assert encode_ir(ir) ==
               ~S'(globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["nil/0"]()'
    end
  end

  describe "string type" do
    test "printable ASCII char" do
      # "a"
      ir = %IR.StringType{value: "a"}

      assert encode_ir(ir) == ~s/Type.bitstring("a")/
    end

    test "printable Unicode char" do
      # "全"
      ir = %IR.StringType{value: "全"}

      assert encode_ir(ir) == ~s/Type.bitstring("全")/
    end

    test "multiple printable chars" do
      # "abc全息图"
      ir = %IR.StringType{value: "abc全息图"}

      assert encode_ir(ir) == ~s/Type.bitstring("abc全息图")/
    end

    test "backslash char" do
      # "\\"
      ir = %IR.StringType{value: "\\"}

      assert encode_ir(ir) == ~s/Type.bitstring("\\\\")/
    end

    test "double quote char" do
      # "\""
      ir = %IR.StringType{value: "\""}

      assert encode_ir(ir) == ~s/Type.bitstring("\\\"")/
    end

    test "line feed char" do
      # "\n"
      ir = %IR.StringType{value: "\n"}

      assert encode_ir(ir) == ~s/Type.bitstring("\\n")/
    end

    test "carriage return char" do
      # "\r"
      ir = %IR.StringType{value: "\r"}

      assert encode_ir(ir) == ~s/Type.bitstring("\\r")/
    end

    test "null char" do
      # <<0>>
      ir = %IR.StringType{value: <<0>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\\u{0}")/
    end

    test "less-than char" do
      # "<"
      ir = %IR.StringType{value: "<"}

      assert encode_ir(ir) == ~s/Type.bitstring("\\u{3C}")/
    end

    test "closing script tag" do
      # An unescaped "<" would end the script element the encoded term is printed into,
      # cutting the page's inline script short and spilling the rest onto the page.
      ir = %IR.StringType{value: "</script>"}

      assert encode_ir(ir) == ~s|Type.bitstring("\\u{3C}/script>")|
    end

    test "greater-than char travels as itself" do
      # ">"
      ir = %IR.StringType{value: ">"}

      assert encode_ir(ir) == ~s/Type.bitstring(">")/
    end

    test "beep char travels as itself" do
      # "\a"
      ir = %IR.StringType{value: "\a"}

      assert encode_ir(ir) == ~s/Type.bitstring("\a")/
    end

    test "backspace char travels as itself" do
      # "\b"
      ir = %IR.StringType{value: "\b"}

      assert encode_ir(ir) == ~s/Type.bitstring("\b")/
    end

    test "form feed char travels as itself" do
      # "\f"
      ir = %IR.StringType{value: "\f"}

      assert encode_ir(ir) == ~s/Type.bitstring("\f")/
    end

    test "horizontal tab char travels as itself" do
      # "\t"
      ir = %IR.StringType{value: "\t"}

      assert encode_ir(ir) == ~s/Type.bitstring("\t")/
    end

    test "vertical tab char travels as itself" do
      # "\v"
      ir = %IR.StringType{value: "\v"}

      assert encode_ir(ir) == ~s/Type.bitstring("\v")/
    end

    test "escape char travels as itself" do
      # "\e"
      ir = %IR.StringType{value: "\e"}

      assert encode_ir(ir) == ~s/Type.bitstring("\e")/
    end

    test "delete char travels as itself" do
      # <<127>>
      ir = %IR.StringType{value: <<127>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\d")/
    end

    test "line separator char travels as itself" do
      # <<0x2028::utf8>>
      ir = %IR.StringType{value: <<0x2028::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u2028")/
    end

    test "paragraph separator char travels as itself" do
      # <<0x2029::utf8>>
      ir = %IR.StringType{value: <<0x2029::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u2029")/
    end

    test "C1 control char travels as itself" do
      # <<0x85::utf8>> (equivalent to <<194, 133>>)
      ir = %IR.StringType{value: <<0x85::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u0085")/
    end

    test "multiple C1 control chars travel as themselves" do
      # <<0x85::utf8, 0x86::utf8, 0x87::utf8>>
      ir = %IR.StringType{value: <<0x85::utf8, 0x86::utf8, 0x87::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u0085\u0086\u0087")/
    end

    test "last char before the printable Unicode range travels as itself" do
      # <<0x9F::utf8>> (equivalent to <<194, 159>>)
      ir = %IR.StringType{value: <<0x9F::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u009F")/
    end

    test "first printable char after the C1 range" do
      # <<0xA0::utf8>> (equivalent to <<194, 160>>)
      ir = %IR.StringType{value: <<0xA0::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u00A0")/
    end

    test "last printable char before the noncharacters" do
      # <<0xFFFD::utf8>>
      ir = %IR.StringType{value: <<0xFFFD::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\uFFFD")/
    end

    test "noncharacter U+FFFE travels as itself" do
      # <<0xFFFE::utf8>>
      ir = %IR.StringType{value: <<0xFFFE::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\uFFFE")/
    end

    test "noncharacter U+FFFF travels as itself" do
      # <<0xFFFF::utf8>>
      ir = %IR.StringType{value: <<0xFFFF::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\uFFFF")/
    end

    test "printable char above the BMP" do
      # "\u{1F600}"
      ir = %IR.StringType{value: <<0x1F600::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("\u{1F600}")/
    end

    test "a byte that is not valid UTF-8 travels as hex" do
      ir = %IR.StringType{value: <<240>>}

      assert encode_ir(ir) == ~s/Type.bitstring("f0", "hex")/
    end

    test "bytes that are not valid UTF-8 travel as hex" do
      ir = %IR.StringType{value: <<240, 145, 163>>}

      assert encode_ir(ir) == ~s/Type.bitstring("f091a3", "hex")/
    end

    test "escapable chars next to a byte that is not valid UTF-8 travel as hex with it" do
      # Nothing is escaped in hex, since hex holds none of the chars that have to be escaped.
      ir = %IR.StringType{value: "a" <> <<240>> <> "\"<\n"}

      assert encode_ir(ir) == ~s/Type.bitstring("61f0223c0a", "hex")/
    end

    test "text next to a byte that is not valid UTF-8 travels as hex with it" do
      # A binary is text or it is not - a string literal cannot say which of its chars are bytes.
      ir = %IR.StringType{value: "全" <> <<240>>}

      assert encode_ir(ir) == ~s/Type.bitstring("e585a8f0", "hex")/
    end

    test "the UTF-8 spelling of a surrogate is not text" do
      # A JavaScript string can hold a lone surrogate and TextEncoder turns one into U+FFFD, so
      # these bytes must never travel as text. String.valid?/1 rejects them.
      ir = %IR.StringType{value: <<237, 160, 128>>}

      assert encode_ir(ir) == ~s/Type.bitstring("eda080", "hex")/
    end

    test "multiple chars that travel as themselves and chars that do not" do
      # "abc\n全息图\t" <> <<0x85::utf8>>
      ir = %IR.StringType{value: "abc\n全息图\t" <> <<0x85::utf8>>}

      assert encode_ir(ir) == ~s/Type.bitstring("abc\\n全息图\t\u0085")/
    end

    test "long string" do
      # 25 KB, mixing plain chars with escapes so the result is assembled from many parts
      ir = %IR.StringType{value: String.duplicate("ab\"c\n", 5_000)}

      expected = ~s/Type.bitstring("/ <> String.duplicate(~S|ab\"c\n|, 5_000) <> ~s/")/

      assert encode_ir(ir) == expected
    end
  end

  describe "string type (property)" do
    # Text escaping is a native scan over the chars that have to be escaped, and a binary that is
    # not text is not escaped at all but spelled as hex. Nothing else in the suite would notice
    # either drifting from the rule it implements, so both are checked here against the rule
    # written out directly.

    test "text escapes the same as walking it char by char" do
      # Seeded so a failure reproduces.
      :rand.seed(:exsss, {1, 2, 3})

      for _index <- 1..2_000 do
        value = random_text(40)

        assert encode_ir(%IR.StringType{value: value}) ==
                 ~s/Type.bitstring("/ <> reference_escape(value) <> ~s/")/,
               "failed for #{inspect(value, binaries: :as_binaries)}"
      end
    end

    test "a binary that is not text travels as the hex of its bytes" do
      # Seeded so a failure reproduces.
      :rand.seed(:exsss, {4, 5, 6})

      for _index <- 1..2_000 do
        # 0xFF is valid UTF-8 nowhere, so whatever surrounds it the binary is not text.
        value = random_bytes(30) <> <<0xFF>> <> random_bytes(30)

        assert encode_ir(%IR.StringType{value: value}) ==
                 ~s/Type.bitstring("/ <> reference_hex(value) <> ~s/", "hex")/,
               "failed for #{inspect(value, binaries: :as_binaries)}"
      end
    end
  end

  describe "tuple type" do
    test "empty" do
      # {}
      assert encode_ir(%IR.TupleType{data: []}) == "Type.tuple([])"
    end

    test "non-empty" do
      # {1, :abc}
      ir = %IR.TupleType{
        data: [
          %IR.IntegerType{value: 1},
          %IR.AtomType{value: :abc}
        ]
      }

      assert encode_ir(ir) == ~s/Type.tuple([Type.integer(1n), Type.atom("abc")])/
    end
  end

  describe "variable" do
    test "not inside pattern, without special characters, non-versioned" do
      # my_var
      assert encode_ir(%IR.Variable{name: :my_var, version: nil}, %Context{pattern?: false}) ==
               "context.vars.my_var"
    end

    test "not inside pattern, with special characters, non-versioned" do
      # my_var?
      assert encode_ir(%IR.Variable{name: :my_var?, version: nil}, %Context{pattern?: false}) ==
               ~s'context.vars["my_var?"]'
    end

    test "inside pattern, without special characters, non-versioned" do
      # my_var
      assert encode_ir(%IR.Variable{name: :my_var, version: nil}, %Context{pattern?: true}) ==
               ~s/Type.variablePattern("my_var")/
    end

    test "inside pattern, with special characters, non-versioned" do
      # my_var?
      assert encode_ir(%IR.Variable{name: :my_var?, version: nil}, %Context{pattern?: true}) ==
               ~s/Type.variablePattern("my_var?")/
    end

    test "not inside pattern, without special characters, versioned" do
      # my_var
      assert encode_ir(%IR.Variable{name: :my_var, version: 3}, %Context{pattern?: false}) ==
               "context.vars.my_var_3"
    end

    test "not inside pattern, with special characters, versioned" do
      # my_var?
      assert encode_ir(%IR.Variable{name: :my_var?, version: 3}, %Context{pattern?: false}) ==
               ~s'context.vars["my_var?_3"]'
    end

    test "inside pattern, without special characters, versioned" do
      # my_var
      assert encode_ir(%IR.Variable{name: :my_var, version: 3}, %Context{pattern?: true}) ==
               ~s/Type.variablePattern("my_var_3")/
    end

    test "inside pattern, with special characters, versioned" do
      # my_var?
      assert encode_ir(%IR.Variable{name: :my_var?, version: 3}, %Context{pattern?: true}) ==
               ~s/Type.variablePattern("my_var?_3")/
    end
  end

  describe "encode_as_class_name/1" do
    test "Elixir module alias without camel case segments" do
      assert encode_as_class_name(Aaa.Bbb.Ccc) == "Elixir_Aaa_Bbb_Ccc"
    end

    test "Elixir module alias with camel case segments" do
      assert encode_as_class_name(AaaBbb.CccDdd) == "Elixir_AaaBbb_CccDdd"
    end

    test ":erlang alias" do
      assert encode_as_class_name(:erlang) == "Erlang"
    end

    test "single-segment Erlang module alias" do
      assert encode_as_class_name(:aaa) == "Erlang_Aaa"
    end

    test "multiple-segment Erlang module alias" do
      assert encode_as_class_name(:aaa_bbb) == "Erlang_Aaa_Bbb"
    end

    test "Erlang module alias with a segment starting with a digit" do
      assert encode_as_class_name(:aaa1_2bb) == "Erlang_Aaa1_2bb"
    end

    test "name with a char that isn't valid in a JS identifier" do
      assert encode_as_class_name(:"my-mod") == "Erlang$my$2d$mod"
    end

    test "Erlang names with an underscore and with a dot" do
      assert encode_as_class_name(:a_b) == "Erlang_A_B"
      assert encode_as_class_name(:"a.b") == "Erlang$a$2e$b"
    end

    test "Elixir names with an underscore and with a dot" do
      assert encode_as_class_name(Aaa.Bbb_Ccc) == "Elixir$Aaa$2e$Bbb_Ccc"
      assert encode_as_class_name(Aaa.Bbb.Ccc) == "Elixir_Aaa_Bbb_Ccc"
    end

    test "Erlang name with an uppercase letter" do
      assert encode_as_class_name(:Aaa) == "Erlang$Aaa"
    end

    test "Erlang names with an empty segment between underscores" do
      assert encode_as_class_name(:a__b) == "Erlang$a__b"
      assert encode_as_class_name(:_a) == "Erlang$_a"
      assert encode_as_class_name(:a_) == "Erlang$a_"
    end

    test "Erlang name shaped like an Elixir name" do
      assert encode_as_class_name(:Elixir_Aaa) == "Erlang$Elixir_Aaa"
    end

    test "Elixir name with a lowercase segment" do
      assert encode_as_class_name(:"Elixir.aaa") == "Elixir$aaa"
    end

    test "non-ASCII names" do
      assert encode_as_class_name(:ßx) == "Erlang$$df$x"
      assert encode_as_class_name(:"ǆx") == "Erlang$$1c6$x"
    end

    test "name with a code point outside the Basic Multilingual Plane" do
      assert encode_as_class_name(:"a😀") == "Erlang$a$1f600$"
    end

    test "name with a trailing newline" do
      assert encode_as_class_name(:"aaa\n") == "Erlang$aaa$a$"
    end

    test "empty name" do
      assert encode_as_class_name(:"") == "Erlang$"
    end
  end

  describe "encode_as_string/1" do
    test "wraps the text in double quotes" do
      assert encode_as_string("abc") == ~s/"abc"/
    end

    # The per-char rules are pinned under "string type" - this pins that the public function
    # applies them and quotes the result.
    test "escapes what a script element cannot carry raw" do
      assert encode_as_string(~S|a"b\c</script>| <> "\n\r" <> <<0>>) ==
               ~S|"a\"b\\c\u{3C}/script>\n\r\u{0}"|
    end
  end

  describe "parse_reference_binary/1" do
    test "NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT (tag 119)" do
      binary = <<131, 90, 3::16, 119, 13::8, "nonode@nohost", 0::32, 1::32, 2::32, 3::32>>

      assert parse_reference_binary(binary) == {"nonode@nohost", 0, [1, 2, 3]}
    end

    test "the binary a reference serializes to" do
      reference = ref("0.1.2.3")
      binary = :erlang.term_to_binary(reference, minor_version: 2)

      assert parse_reference_binary(binary) == {"nonode@nohost", 0, [3, 2, 1]}
    end

    test "reference of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      reference =
        :erlang.binary_to_term(
          <<131, 90, 3::16, 118, byte_size(node)::16, node::binary, 7::32, 1::32, 2::32, 3::32>>
        )

      binary = :erlang.term_to_binary(reference, minor_version: 2)

      assert parse_reference_binary(binary) == {node, 7, [1, 2, 3]}
    end
  end

  describe "pid_fields/1" do
    test "local PID" do
      assert pid_fields(pid("0.11.222")) == [11, 222, 0]
    end

    test "PID of another node" do
      pid =
        :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 11::32, 222::32, 3_000_000_000::32>>)

      assert pid_fields(pid) == [11, 222, 3_000_000_000]
    end

    test "PID of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      pid =
        :erlang.binary_to_term(
          <<131, 88, 118, byte_size(node)::16, node::binary, 11::32, 222::32, 3::32>>
        )

      assert pid_fields(pid) == [11, 222, 3]
    end
  end

  describe "port_fields/1" do
    test "local port" do
      assert port_fields(port("0.11")) == [11, 0]
    end

    test "port of another node with a 64-bit id" do
      port =
        :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5_000_000_000::64, 7::32>>)

      assert port_fields(port) == [5_000_000_000, 7]
    end

    test "port of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      port =
        :erlang.binary_to_term(
          <<131, 120, 118, byte_size(node)::16, node::binary, 11::64, 7::32>>
        )

      assert port_fields(port) == [11, 7]
    end
  end

  defp random_bytes(max_length) do
    for _index <- 1..:rand.uniform(max_length), into: <<>>, do: <<:rand.uniform(256) - 1>>
  end

  defp random_text(max_length) do
    for _index <- 1..:rand.uniform(max_length), into: <<>> do
      code =
        case :rand.uniform(6) do
          # the chars that have to be escaped
          1 -> Enum.random([0, ?\n, ?\r, ?", ?<, ?\\])
          # printable ASCII
          2 -> 0x20 + :rand.uniform(0x5F) - 1
          # the rest of the control chars
          3 -> :rand.uniform(0x20) - 1
          # the C1 range, two bytes behind the same lead byte
          4 -> 0x80 + :rand.uniform(0x20) - 1
          # chars an earlier escaping treated specially, and one above the BMP
          5 -> Enum.random([0x2028, 0x2029, 0xFFFD, 0xFFFE, 0xFFFF, 0x1F600])
          # anything else in the BMP
          6 -> :rand.uniform(0xD7FF)
        end

      <<code::utf8>>
    end
  end

  # The escaping rules, written out as a plain walk. Deliberately not the implementation's
  # shape - this is what the implementation is checked against.
  defp reference_escape(str) do
    str
    |> reference_escape_parts()
    |> IO.iodata_to_binary()
  end

  defp reference_escape_parts(<<0, rest::binary>>), do: ["\\u{0}" | reference_escape_parts(rest)]
  defp reference_escape_parts("\n" <> rest), do: ["\\n" | reference_escape_parts(rest)]
  defp reference_escape_parts("\r" <> rest), do: ["\\r" | reference_escape_parts(rest)]
  defp reference_escape_parts("\"" <> rest), do: ["\\\"" | reference_escape_parts(rest)]
  defp reference_escape_parts("<" <> rest), do: ["\\u{3C}" | reference_escape_parts(rest)]
  defp reference_escape_parts("\\" <> rest), do: ["\\\\" | reference_escape_parts(rest)]

  defp reference_escape_parts(<<char::utf8, rest::binary>>) do
    [<<char::utf8>> | reference_escape_parts(rest)]
  end

  defp reference_escape_parts(""), do: []

  # The hex spelling, written out as a plain walk: two lowercase digits per byte, in order.
  defp reference_hex(binary) do
    for <<byte <- binary>>, into: "" do
      byte
      |> Integer.to_string(16)
      |> String.downcase()
      |> String.pad_leading(2, "0")
    end
  end
end
