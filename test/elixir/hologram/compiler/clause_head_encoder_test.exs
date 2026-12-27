defmodule Hologram.Compiler.ClauseHeadEncoderTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.ClauseHeadEncoder, except: [encode_ir: 2]

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR

  defdelegate encode_ir(ir, context \\ %Context{}), to: Hologram.Compiler.ClauseHeadEncoder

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

    test "variable size in a pattern" do
      # <<data::binary-size(x)>>
      ir = %IR.BitstringSegment{
        value: %IR.Variable{name: :data, version: 1},
        modifiers: [type: :binary, size: %IR.Variable{name: :x, version: 0}]
      }

      assert encode_ir(ir, %Context{pattern?: true}) ==
               ~s/Type.bitstringSegment(Type.variablePattern("data_1"), {type: "binary", size: (context) => context.vars.x_0})/
    end

    for {name, pattern?, prefix} <- [
          {"in a pattern", true, "(context) => "},
          {"outside a pattern", false, ""}
        ] do
      test "expression size #{name}" do
        # <<1::size(x + 2)>>
        ir = %IR.BitstringSegment{
          value: %IR.IntegerType{value: 1},
          modifiers: [
            type: :integer,
            size: %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :+,
              args: [%IR.Variable{name: :x, version: 0}, %IR.IntegerType{value: 2}]
            }
          ]
        }

        assert encode_ir(ir, %Context{pattern?: unquote(pattern?)}) ==
                 ~s/Type.bitstringSegment(Type.integer(1n), {type: "integer", size: #{unquote(prefix)}Erlang["+\/2"](context.vars.x_0, Type.integer(2n))})/
      end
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
      ir = %IR.BitstringSegment{value: %IR.StringType{value: "abc"}, modifiers: [type: :binary]}

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.string("abc"), {type: "binary"})/
    end

    test "from string type, utf8" do
      # <<"aé"::utf8>>
      ir = %IR.BitstringSegment{value: %IR.StringType{value: "aé"}, modifiers: [type: :utf8]}

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.string("aé"), {type: "binary"})/
    end

    for {type, endianness, hex} <- [
          {:utf16, nil, "006100e9"},
          {:utf16, :big, "006100e9"},
          {:utf16, :little, "6100e900"},
          {:utf16, :native, "6100e900"},
          {:utf32, nil, "00000061000000e9"},
          {:utf32, :big, "00000061000000e9"},
          {:utf32, :little, "61000000e9000000"},
          {:utf32, :native, "61000000e9000000"}
        ] do
      test "from string type, #{type}, #{endianness || "default"} endianness" do
        # <<"aé"::utf16>> and the like
        endianness_modifiers =
          if unquote(endianness), do: [endianness: unquote(endianness)], else: []

        ir = %IR.BitstringSegment{
          value: %IR.StringType{value: "aé"},
          modifiers: [{:type, unquote(type)} | endianness_modifiers]
        }

        assert encode_ir(ir) ==
                 ~s/Type.bitstringSegment(Type.bitstring("#{unquote(hex)}", "hex"), {type: "binary"})/
      end
    end

    test "native endianness" do
      # <<123::native>>
      ir = %IR.BitstringSegment{
        value: %IR.IntegerType{value: 123},
        modifiers: [type: :integer, endianness: :native]
      }

      assert encode_ir(ir) ==
               ~s/Type.bitstringSegment(Type.integer(123n), {type: "integer", endianness: "little"})/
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
      defmodule Hologram.Compiler.ClauseHeadEncoderTest.UnusedVariables do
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

  test "float type" do
    # 1.23
    assert encode_ir(%IR.FloatType{value: 1.23}) == "Type.float(1.23)"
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
    test "multiple printable chars" do
      # "abc全息图"
      ir = %IR.StringType{value: "abc全息图"}

      assert encode_ir(ir) == ~s/Type.bitstring("abc全息图")/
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
  end

  describe "string type (property)" do
    # Nothing else in the suite would notice the hex of a binary that is not text drifting from the
    # rule it implements, so it is checked here against the rule written out directly.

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

  defp random_bytes(max_length) do
    for _index <- 1..:rand.uniform(max_length), into: <<>>, do: <<:rand.uniform(256) - 1>>
  end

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
