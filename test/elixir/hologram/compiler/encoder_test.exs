defmodule Hologram.Compiler.EncoderTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Encoder, except: [encode_ir: 2]

  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.DB
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Entity.Module15

  # for <<x <- <<1, 2>>>>, do: x
  @bitstring_generator_comprehension_ir %IR.Comprehension{
    qualifiers: [
      %IR.ComprehensionBitstringGenerator{
        match: %IR.BitstringType{
          segments: [
            %IR.BitstringSegment{
              value: %IR.Variable{name: :x},
              modifiers: [type: :integer]
            }
          ]
        },
        body: %IR.BitstringType{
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
      }
    ],
    collectable: %IR.ListType{data: []},
    unique: %IR.AtomType{value: false},
    mapper: %IR.Variable{name: :x}
  }

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])
  @fixtures_compiler_dir Path.join(@fixtures_dir, "compiler")

  defdelegate encode_ir(ir, context \\ %Context{}), to: Hologram.Compiler.Encoder

  # fn x -> {x, y, z} end
  defp outer_variables_fun_ir do
    %IR.AnonymousFunctionType{
      arity: 1,
      captured_function: nil,
      captured_module: nil,
      clauses: [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x, version: 2}],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.TupleType{
                data: [
                  %IR.Variable{name: :x, version: 2},
                  %IR.Variable{name: :y, version: 0},
                  %IR.Variable{name: :z, version: 1}
                ]
              }
            ]
          }
        }
      ]
    }
  end

  # Params for the given args of a call, in code
  defp called_function_params(""), do: ""
  defp called_function_params("y, " <> _rest), do: "a, b"
  defp called_function_params(_args), do: "a"

  # Encodes the given code, where raiser(x) stands for a call that raises an error whose message
  # names the function it's in.
  defp encode_raiser_code(code, context) do
    code
    |> String.replace("raiser()", ":erlang.error(:function_clause)")
    |> String.replace("raiser(", ":erlang.error(:function_clause, ")
    |> encode_code(context)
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

  # The arity of the generated function that the raiser call in the given code is in.
  defp raiser_arity(code, context) do
    js = encode_raiser_code(code, context)

    assert [[_match, arity]] =
             ~r/\["Elixir\.Aaa\.Bbb", "-my_fun\/2-fun-0-", (\d+)\]/
             |> Regex.scan(js)
             |> Enum.uniq()

    String.to_integer(arity)
  end

  describe "anonymous function call" do
    setup do
      # my_fun.(1, 2)
      ir = %IR.AnonymousFunctionCall{
        function: %IR.Variable{name: :my_fun},
        args: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      [ir: ir]
    end

    test "sync", %{ir: ir} do
      assert encode_ir(ir) ==
               "Interpreter.callAnonymousFunctionSync(context.vars.my_fun, [Type.integer(1n), Type.integer(2n)])"
    end

    test "async", %{ir: ir} do
      assert encode_ir(ir, %Context{async?: true}) ==
               "(await Interpreter.asyncCallAnonymousFunction(context.vars.my_fun, [Type.integer(1n), Type.integer(2n)]))"
    end

    test "records the line it is called on", %{ir: ir} do
      assert encode_ir(%{ir | line: 123}) ==
               "(Interpreter.setFrameLine(123), Interpreter.callAnonymousFunctionSync(context.vars.my_fun, [Type.integer(1n), Type.integer(2n)]))"
    end

    test "records the line before awaiting an async call", %{ir: ir} do
      assert encode_ir(%{ir | line: 123}, %Context{async?: true}) ==
               "(Interpreter.setFrameLine(123), (await Interpreter.asyncCallAnonymousFunction(context.vars.my_fun, [Type.integer(1n), Type.integer(2n)])))"
    end
  end

  describe "call of an anonymous function right where it's written" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # (fn x -> {x, y, z} end).(1)
      ir = %IR.AnonymousFunctionCall{
        function: outer_variables_fun_ir(),
        args: [%IR.IntegerType{value: 1}]
      }

      [context: %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}, ir: ir]
    end

    test "carries null as the frame arity", %{context: context, ir: ir} do
      Application.put_env(:hologram, :client_stacktraces, true)

      expected =
        normalize_newlines("""
        Interpreter.callAnonymousFunctionSync(Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], context, "-my_fun/2-fun-0-", null, null), [Type.integer(1n)])\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "in waiting code carries null after the waiting body", %{context: context, ir: ir} do
      Application.put_env(:hologram, :client_stacktraces, true)

      expected =
        normalize_newlines("""
        (await Interpreter.asyncCallAnonymousFunction(Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], context, "-my_fun/2-fun-0-", [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: async (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], null), [Type.integer(1n)]))\
        """)

      assert encode_ir(ir, %{context | async?: true, copy?: true}) == expected
    end

    test "carries the arity with the outer variables when an arg isn't simple", %{
      context: context,
      ir: ir
    } do
      Application.put_env(:hologram, :client_stacktraces, true)

      # (fn x -> {x, y, z} end).(my_fun())
      call_ir = %{ir | args: [%IR.LocalFunctionCall{function: :my_fun, args: []}]}

      assert encode_ir(call_ir, context) =~ ~s'}}], context, "-my_fun/2-fun-0-", null, 3), ['
    end

    test "carries null for a capture with the module in a variable, whatever the args" do
      Application.put_env(:hologram, :client_stacktraces, true)
      context = %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}

      assert encode_code("(&mod.my_fun/1).(other_fun(y))", context) =~
               ~s'}], context, "-my_fun/2-fun-0-", null, null), ['

      # These only look similar.
      codes = [
        "(fn x -> mod.my_fun(x) end).(other_fun(y))",
        "(& &1.my_fun(&1)).(other_fun(y))",
        "(& &1.mod.my_fun(&1)).(other_fun(y))",
        "(&other_fun(y).my_fun/1).(other_fun(y))"
      ]

      for code <- codes do
        js = encode_code(code, context)

        assert js =~ ~s'context, "-my_fun/2-fun-0-"'
        refute js =~ "null, null), ["
      end
    end

    test "carries no frame arity when client stacktraces are disabled", %{
      context: context,
      ir: ir
    } do
      Application.put_env(:hologram, :client_stacktraces, false)

      assert encode_ir(ir, context) =~
               ~r/}}\], context, "-my_fun\/2-fun-0-"\), \[Type\.integer\(1n\)\]\)$/
    end

    test "carries no frame arity outside a definition", %{ir: ir} do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_ir(ir, %Context{module: Aaa.Bbb}) =~
               ~r/}}\], context\), \[Type\.integer\(1n\)\]\)$/
    end
  end

  describe "anonymous function type" do
    test "with single clause" do
      # fn x -> :expr end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :expr}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with multiple clauses" do
      # fn
      #   x -> :expr_a
      #   y -> :expr_b
      # end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :expr_a}]
            }
          },
          %IR.FunctionClause{
            params: [%IR.Variable{name: :y}],
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :expr_b}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr_a");
        }}, {params: (context) => [Type.variablePattern("y")], guards: [], body: (context) => {
        return Type.atom("expr_b");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with Elixir module/function capture info" do
      # credo:disable-for-lines:27 Credo.Check.Design.DuplicatedCode
      # &Calendar.ISO.parse_date/2
      ir = %IR.AnonymousFunctionType{
        arity: 2,
        captured_module: Calendar.ISO,
        captured_function: :parse_date,
        clauses: [
          %IR.FunctionClause{
            params: [
              %IR.Variable{name: :"$1"},
              %IR.Variable{name: :"$2"}
            ],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Calendar.ISO},
                  function: :parse_date,
                  args: [
                    %IR.Variable{name: :"$1"},
                    %IR.Variable{name: :"$2"}
                  ]
                }
              ]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.functionCapture("Calendar.ISO", "parse_date", 2, [{params: (context) => [Type.variablePattern("$1"), Type.variablePattern("$2")], guards: [], body: (context) => {
        return (globalThis.Elixir_Calendar_ISO ?? Interpreter.missingModule("Elixir.Calendar.ISO"))["parse_date/2"](context.vars["$1"], context.vars["$2"]);
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with an Elixir module whose name starts with a colon" do
      # &:"Elixir.:foo".bar/0
      ir = %IR.AnonymousFunctionType{
        arity: 0,
        captured_module: :"Elixir.:foo",
        captured_function: :bar,
        clauses: [
          %IR.FunctionClause{
            params: [],
            guards: [],
            body: %IR.Block{expressions: [%IR.AtomType{value: :ok}]}
          }
        ]
      }

      assert encode_ir(ir) =~ ~s'Type.functionCapture(":Elixir.:foo", "bar", 0, '
    end

    test "in waiting code, a capture has a plain body and no waiting body" do
      # &Calendar.ISO.parse_date/2
      ir = %IR.AnonymousFunctionType{
        arity: 2,
        captured_module: Calendar.ISO,
        captured_function: :parse_date,
        clauses: [
          %IR.FunctionClause{
            params: [
              %IR.Variable{name: :"$1"},
              %IR.Variable{name: :"$2"}
            ],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Calendar.ISO},
                  function: :parse_date,
                  args: [
                    %IR.Variable{name: :"$1"},
                    %IR.Variable{name: :"$2"}
                  ]
                }
              ]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.functionCapture("Calendar.ISO", "parse_date", 2, [{params: (context) => [Type.variablePattern("$1"), Type.variablePattern("$2")], guards: [], body: (context) => {
        return (globalThis.Elixir_Calendar_ISO ?? Interpreter.missingModule("Elixir.Calendar.ISO"))["parse_date/2"](context.vars["$1"], context.vars["$2"]);
        }}], context)\
        """)

      assert encode_ir(ir, %Context{async?: true, copy?: true}) == expected
    end

    test "with capture info of an Elixir module that doesn't exist" do
      # &Aaa.Bbb.fun/0
      ir = %IR.AnonymousFunctionType{
        arity: 0,
        captured_module: Aaa.Bbb,
        captured_function: :fun,
        clauses: [
          %IR.FunctionClause{
            params: [],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Aaa.Bbb},
                  function: :fun,
                  args: []
                }
              ]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.functionCapture("Aaa.Bbb", "fun", 0, [{params: (context) => [], guards: [], body: (context) => {
        return (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["fun/0"]();
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with Erlang module/function capture info" do
      # &:persistent_term.get/2
      ir = %IR.AnonymousFunctionType{
        arity: 2,
        captured_module: :persistent_term,
        captured_function: :get,
        clauses: [
          %IR.FunctionClause{
            params: [
              %IR.Variable{name: :"$1"},
              %IR.Variable{name: :"$2"}
            ],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: :persistent_term},
                  function: :get,
                  args: [
                    %IR.Variable{name: :"$1"},
                    %IR.Variable{name: :"$2"}
                  ]
                }
              ]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.functionCapture(":persistent_term", "get", 2, [{params: (context) => [Type.variablePattern("$1"), Type.variablePattern("$2")], guards: [], body: (context) => {
        return (globalThis.Erlang_Persistent_Term ?? Interpreter.missingModule("persistent_term"))["get/2"](context.vars["$1"], context.vars["$2"]);
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async parent, sync body — body stays sync" do
      # fn x -> :expr end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :expr}]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr");
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "async parent, body with async remote call — body becomes async" do
      # fn x -> Aaa.Bbb.some_async(x) end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Aaa.Bbb},
                  function: :some_async,
                  args: [%IR.Variable{name: :x}]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return (await Elixir_Aaa_Bbb["some_async/1"](context.vars.x));
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "async parent, body with async local call — body becomes async" do
      # fn x -> some_async(x) end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.LocalFunctionCall{
                  function: :some_async,
                  args: [%IR.Variable{name: :x}]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return (await Elixir_Aaa_Bbb["some_async/1"](context.vars.x));
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "sync parent, body with async call — body becomes async" do
      # fn x -> Aaa.Bbb.some_async(x) end
      # Parent function is not async, but async_mfas is non-empty.
      # The anon fn must independently detect its own async calls.
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Aaa.Bbb},
                  function: :some_async,
                  args: [%IR.Variable{name: :x}]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: false,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return (await Elixir_Aaa_Bbb["some_async/1"](context.vars.x));
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "function capture variant stays sync when no async calls" do
      # credo:disable-for-lines:27 Credo.Check.Design.DuplicatedCode
      # &Calendar.ISO.parse_date/2  (inside async context, but body has no async calls)
      ir = %IR.AnonymousFunctionType{
        arity: 2,
        captured_module: Calendar.ISO,
        captured_function: :parse_date,
        clauses: [
          %IR.FunctionClause{
            params: [
              %IR.Variable{name: :"$1"},
              %IR.Variable{name: :"$2"}
            ],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Calendar.ISO},
                  function: :parse_date,
                  args: [
                    %IR.Variable{name: :"$1"},
                    %IR.Variable{name: :"$2"}
                  ]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.functionCapture("Calendar.ISO", "parse_date", 2, [{params: (context) => [Type.variablePattern("$1"), Type.variablePattern("$2")], guards: [], body: (context) => {
        return (globalThis.Elixir_Calendar_ISO ?? Interpreter.missingModule("Elixir.Calendar.ISO"))["parse_date/2"](context.vars["$1"], context.vars["$2"]);
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "function capture variant becomes async when body has async call" do
      # &Calendar.ISO.some_async/1
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: Calendar.ISO,
        captured_function: :some_async,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :"$1"}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Calendar.ISO},
                  function: :some_async,
                  args: [%IR.Variable{name: :"$1"}]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Calendar.ISO, :some_async, 1}]),
        module: Calendar.ISO
      }

      expected =
        normalize_newlines("""
        Type.functionCapture("Calendar.ISO", "some_async", 1, [{params: (context) => [Type.variablePattern("$1")], guards: [], body: async (context) => {
        return (await Elixir_Calendar_ISO["some_async/1"](context.vars["$1"]));
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "nested: async call in inner does not make outer async" do
      # fn x -> fn y -> Aaa.Bbb.some_async(y) end end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_module: nil,
        captured_function: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.AnonymousFunctionType{
                  arity: 1,
                  captured_module: nil,
                  captured_function: nil,
                  clauses: [
                    %IR.FunctionClause{
                      params: [%IR.Variable{name: :y}],
                      guards: [],
                      body: %IR.Block{
                        expressions: [
                          %IR.RemoteFunctionCall{
                            module: %IR.AtomType{value: Aaa.Bbb},
                            function: :some_async,
                            args: [%IR.Variable{name: :y}]
                          }
                        ]
                      }
                    }
                  ]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("y")], guards: [], body: async (context) => {
        return (await Elixir_Aaa_Bbb["some_async/1"](context.vars.y));
        }}], context);
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "names the function after the definition it is encoded in" do
      # fn x -> x end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
          }
        ]
      }

      context = %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}

      assert encode_ir(ir, context) =~ ~s/, context, "-my_fun\/2-fun-0-")/
    end

    test "leaves the function unnamed outside a definition" do
      # fn x -> x end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
          }
        ]
      }

      assert encode_ir(ir, %Context{module: Aaa.Bbb}) =~ ", context)"
    end

    test "in waiting code also carries a waiting body" do
      # fn x -> Ccc.my_fun(x) end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Ccc},
                  function: :my_fun,
                  args: [%IR.Variable{name: :x}]
                }
              ]
            }
          }
        ]
      }

      context = %Context{async?: true, copy?: true, module: Aaa.Bbb}

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return (globalThis.Elixir_Ccc ?? Interpreter.missingModule("Elixir.Ccc"))["my_fun/1"](context.vars.x);
        }}], context, null, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return (await (globalThis.Elixir_Ccc ?? Interpreter.missingModule("Elixir.Ccc"))["my_fun@async/1"](context.vars.x));
        }}])\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "in waiting code inside a definition is named and carries a waiting body" do
      # fn x -> x end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
          }
        ]
      }

      context = %Context{
        arity: 2,
        async?: true,
        copy?: true,
        function: :my_fun,
        module: Aaa.Bbb
      }

      assert encode_ir(ir, context) =~ ~s/}}], context, "-my_fun\/2-fun-0-", [{params: /
    end

    test "in waiting code, a closure nested in the plain body has no waiting body and one nested in the waiting body has one" do
      # fn x -> fn y -> y end end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.AnonymousFunctionType{
                  arity: 1,
                  captured_function: nil,
                  captured_module: nil,
                  clauses: [
                    %IR.FunctionClause{
                      params: [%IR.Variable{name: :y}],
                      guards: [],
                      body: %IR.Block{expressions: [%IR.Variable{name: :y}]}
                    }
                  ]
                }
              ]
            }
          }
        ]
      }

      context = %Context{async?: true, copy?: true, module: Aaa.Bbb}

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("y")], guards: [], body: (context) => {
        return context.vars.y;
        }}], context);
        }}], context, null, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("y")], guards: [], body: (context) => {
        return context.vars.y;
        }}], context, null, [{params: (context) => [Type.variablePattern("y")], guards: [], body: async (context) => {
        return context.vars.y;
        }}]);
        }}])\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "in waiting code, a closure whose body waits has that one body, and closures in it carry a waiting body" do
      # fn x -> Aaa.Bbb.some_async(fn y -> y end) end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{
              expressions: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: Aaa.Bbb},
                  function: :some_async,
                  args: [
                    %IR.AnonymousFunctionType{
                      arity: 1,
                      captured_function: nil,
                      captured_module: nil,
                      clauses: [
                        %IR.FunctionClause{
                          params: [%IR.Variable{name: :y}],
                          guards: [],
                          body: %IR.Block{expressions: [%IR.Variable{name: :y}]}
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          }
        ]
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        copy?: true,
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: async (context) => {
        return (await Elixir_Aaa_Bbb["some_async/1"](Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("y")], guards: [], body: (context) => {
        return context.vars.y;
        }}], context, null, [{params: (context) => [Type.variablePattern("y")], guards: [], body: async (context) => {
        return context.vars.y;
        }}])));
        }}], context)\
        """)

      assert encode_ir(ir, context) == expected
    end

    test "outside waiting code carries no waiting body" do
      # fn x -> x end
      ir = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :x}],
            guards: [],
            body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
          }
        ]
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return context.vars.x;
        }}], context)\
        """)

      assert encode_ir(ir, %Context{async?: true, module: Aaa.Bbb}) == expected
    end

    test "carries the frame arity, which counts the outer variables" do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      context = %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], context, "-my_fun/2-fun-0-", null, 3)\
        """)

      assert encode_ir(outer_variables_fun_ir(), context) == expected
    end

    test "in waiting code carries the frame arity after the waiting body" do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      context = %Context{
        arity: 2,
        async?: true,
        copy?: true,
        function: :my_fun,
        module: Aaa.Bbb
      }

      expected =
        normalize_newlines("""
        Type.anonymousFunction(1, [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], context, "-my_fun/2-fun-0-", [{params: (context) => [Type.variablePattern("x_2")], guards: [], body: async (context) => {
        return Type.tuple([context.vars.x_2, context.vars.y_0, context.vars.z_1]);
        }}], 3)\
        """)

      assert encode_ir(outer_variables_fun_ir(), context) == expected
    end

    test "carries no frame arity when client stacktraces are disabled" do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, false)

      context = %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}

      assert encode_ir(outer_variables_fun_ir(), context) =~
               ~r/}}\], context, "-my_fun\/2-fun-0-"\)$/
    end

    test "carries no frame arity outside a definition" do
      assert encode_ir(outer_variables_fun_ir(), %Context{module: Aaa.Bbb}) =~
               ~r/}}\], context\)$/
    end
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

    test "records the line the bitstring is built on" do
      # <<1>>
      ir = %IR.BitstringType{
        segments: [%IR.BitstringSegment{value: %IR.IntegerType{value: 1}, modifiers: []}],
        line: 123
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(123), Type.bitstring([Type.bitstringSegment(Type.integer(1n), {})]))"
    end

    test "records no line for a bitstring pattern, which builds nothing" do
      # <<1>>
      ir = %IR.BitstringType{
        segments: [%IR.BitstringSegment{value: %IR.IntegerType{value: 1}, modifiers: []}],
        line: 123
      }

      assert encode_ir(ir, %Context{pattern?: true}) ==
               "Type.bitstringPattern([Type.bitstringSegment(Type.integer(1n), {})])"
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
        |> encode_ir()

      assert js =~ "Type.bitstringPattern([#{@placeholder_js}])"
    end

    test "never read, in a nested anonymous function" do
      # () do fn <<x>> -> :ok end end
      fun = %IR.AnonymousFunctionType{
        arity: 1,
        clauses: [clause_ir([segment_ir(@x)], [%IR.AtomType{value: :ok}])]
      }

      clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{expressions: [fun]}
      }

      assert encode_ir(clause) =~ "Type.bitstringPattern([#{@placeholder_js}])"
    end

    test "never read, while another version of it is" do
      # (<<x>>) do x = 1; x end, where the second x has a version of its own
      other_x = %IR.Variable{name: :x, version: 1}
      match = %IR.MatchOperator{left: other_x, right: %IR.IntegerType{value: 1}}
      js = encode_ir(clause_ir([segment_ir(@x)], [match, other_x]))

      assert js =~ "Type.bitstringPattern([#{@placeholder_js}])"
    end

    test "never read, in the function's waiting copy too" do
      clauses = [clause_ir([segment_ir(@x)], [%IR.AtomType{value: :ok}])]

      context = %Context{
        module: Aaa.Bbb,
        async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_1, 1}])
      }

      js = encode_elixir_function("Aaa.Bbb", :fun_1, 1, :public, clauses, context)

      assert length(String.split(js, "Type.bitstringPattern([#{@placeholder_js}])")) == 3
    end

    test "read in the body" do
      # (<<x>>) do x end
      js = encode_ir(clause_ir([segment_ir(@x)], [@x]))

      assert js =~ "Type.bitstringPattern([#{@x_js}])"
    end

    test "read only in the body, clause heads encoded alone" do
      # (<<x>>) do x end
      clause = %{
        clause_ir([segment_ir(@x)], [@x])
        | line: 1,
          blame: %{params: ["<<x>>"], guards: []}
      }

      js =
        encode_elixir_function_clause_heads("Aaa.Bbb", :my_fun, 1, :public, [clause], %Context{
          module: Aaa.Bbb
        })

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

      js = encode_ir(clause_ir([segment_ir(@x)], [fun]))

      assert js =~ "Type.bitstringPattern([#{@x_js}])"
    end

    test "read as the size of a later segment" do
      # (<<x, _::binary-size(x)>>) do :ok end
      rest = segment_ir(%IR.MatchPlaceholder{}, type: :binary, size: @x)
      js = encode_ir(clause_ir([segment_ir(@x), rest], [%IR.AtomType{value: :ok}]))

      assert js =~ "Type.bitstringPattern([#{@x_js}, "
    end

    test "bound twice" do
      # (<<x, x>>) do :ok end
      js = encode_ir(clause_ir([segment_ir(@x), segment_ir(@x)], [%IR.AtomType{value: :ok}]))

      assert js =~ "Type.bitstringPattern([#{@x_js}, #{@x_js}])"
    end

    test "without a version" do
      # (<<x>>) do :ok end
      js =
        [segment_ir(%IR.Variable{name: :x})]
        |> clause_ir([%IR.AtomType{value: :ok}])
        |> encode_ir()

      assert js =~
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern("x"), {type: "integer"})])/
    end

    test "never read, in a segment that isn't an integer one" do
      # (<<x::binary>>) do :ok end
      js = encode_ir(clause_ir([segment_ir(@x, type: :binary)], [%IR.AtomType{value: :ok}]))

      assert js =~
               ~s/Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern("x_0"), {type: "binary"})])/
    end

    test "in a compiled module" do
      source = """
      defmodule Hologram.Compiler.EncoderTest.UnusedVariables do
        @compile :debug_info

        def case_unused(b), do: (case b do <<x, r::binary>> -> r end)
        def case_read(b), do: (case b do <<x, r::binary>> -> {x, r} end)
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
        Map.new(functions, fn {{function, arity}, {visibility, clauses}} ->
          context = %Context{module: module}
          js = encode_elixir_function("Aaa", function, arity, visibility, clauses, context)

          {function, js =~ @placeholder_js}
        end)

      assert %{case_unused: true, case_read: false, rebound: true, read_in_fn: false} =
               placeholder?
    end

    test "outside a function clause" do
      # <<x>>
      ir = %IR.BitstringType{segments: [segment_ir(@x)]}

      assert encode_ir(ir, %Context{pattern?: true}) == "Type.bitstringPattern([#{@x_js}])"
    end
  end

  describe "block" do
    test "empty" do
      # do
      # end
      ir = %IR.Block{expressions: []}

      expected =
        normalize_newlines("""
        ((context) => {
        return Type.atom("nil");
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "single expression" do
      # do
      #   1
      # end
      ir = %IR.Block{
        expressions: [
          %IR.IntegerType{value: 1}
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        return Type.integer(1n);
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multiple expressions" do
      # do
      #   1
      #   2
      # end
      ir = %IR.Block{
        expressions: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        Type.integer(1n);
        return Type.integer(2n);
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "the last expression in the block, having a nested match operator" do
      # x + (y = 123)
      ir = %IR.Block{
        expressions: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :+,
            args: [
              %IR.Variable{name: :x},
              %IR.MatchOperator{left: %IR.Variable{name: :y}, right: %IR.IntegerType{value: 123}}
            ]
          }
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        globalThis.Hologram.return = Erlang["+/2"](context.vars.x, Interpreter.matchOperator(Type.integer(123n), Type.variablePattern("y"), context));
        Interpreter.updateVarsToMatchedValues(context);
        return globalThis.Hologram.return;
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "the last expression in the block, not having a nested match operator" do
      # x + y
      ir = %IR.Block{
        expressions: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :+,
            args: [
              %IR.Variable{name: :x},
              %IR.Variable{name: :y}
            ]
          }
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        return Erlang["+/2"](context.vars.x, context.vars.y);
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "not the last expression in the block, having a nested match operator" do
      # x + (y = 123)
      # :ok
      ir = %IR.Block{
        expressions: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :+,
            args: [
              %IR.Variable{name: :x},
              %IR.MatchOperator{left: %IR.Variable{name: :y}, right: %IR.IntegerType{value: 123}}
            ]
          },
          %IR.AtomType{value: :ok}
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        Erlang["+/2"](context.vars.x, Interpreter.matchOperator(Type.integer(123n), Type.variablePattern("y"), context));
        Interpreter.updateVarsToMatchedValues(context);
        return Type.atom("ok");
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "not the last expression in the block, not having a nested match operator" do
      # x + y
      # :ok
      ir = %IR.Block{
        expressions: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :+,
            args: [
              %IR.Variable{name: :x},
              %IR.Variable{name: :y}
            ]
          },
          %IR.AtomType{value: :ok}
        ]
      }

      expected =
        normalize_newlines("""
        ((context) => {
        Erlang["+/2"](context.vars.x, context.vars.y);
        return Type.atom("ok");
        })(context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "as a function argument" do
      # my_fun(1, (x = 2; x + 3))
      ir = %IR.LocalFunctionCall{
        function: :my_fun,
        args: [
          %IR.IntegerType{value: 1},
          %IR.Block{
            expressions: [
              %IR.MatchOperator{
                left: %IR.Variable{name: :x},
                right: %IR.IntegerType{value: 2}
              },
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :+,
                args: [
                  %IR.Variable{name: :x},
                  %IR.IntegerType{value: 3}
                ]
              }
            ]
          }
        ]
      }

      expected =
        normalize_newlines("""
        Erlang_Nil["my_fun/2"](Type.integer(1n), ((context) => {
        Interpreter.matchOperator(Type.integer(2n), Type.variablePattern("x"), context);
        Interpreter.updateVarsToMatchedValues(context);
        return Erlang["+/2"](context.vars.x, Type.integer(3n));
        })(context))\
        """)

      assert encode_ir(ir) == expected
    end

    test "async" do
      ir = %IR.Block{
        expressions: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      expected =
        normalize_newlines("""
        (await (async (context) => {
        Type.integer(1n);
        return Type.integer(2n);
        })(context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end
  end

  describe "case" do
    test "single-expression condition" do
      # case my_var do
      #   x when x == 100 -> :ok
      #   y -> y
      # end
      #
      # case my_var do
      #   x when :erlang.==(x, 100) -> :ok
      #   y -> y
      # end
      ir = %IR.Case{
        condition: %IR.Variable{name: :my_var},
        clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :==,
                args: [
                  %IR.Variable{name: :x},
                  %IR.IntegerType{value: 100}
                ]
              }
            ],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :ok}]
            }
          },
          %IR.Clause{
            match: %IR.Variable{name: :y},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.Variable{name: :y}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.case(context.vars.my_var, [{match: Type.variablePattern("x"), guards: [(context) => Erlang["==/2"](context.vars.x, Type.integer(100n))], body: (context) => {
        return Type.atom("ok");
        }}, {match: Type.variablePattern("y"), guards: [], body: (context) => {
        return context.vars.y;
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multiple-expression condition" do
      # case (1; 2) do
      #   2 -> :ok
      # end
      ir = %IR.Case{
        condition: %IR.Block{
          expressions: [
            %IR.IntegerType{value: 1},
            %IR.IntegerType{value: 2}
          ]
        },
        clauses: [
          %IR.Clause{
            match: %IR.IntegerType{value: 2},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :ok}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.case((context) => {
        Type.integer(1n);
        return Type.integer(2n);
        }, [{match: Type.integer(2n), guards: [], body: (context) => {
        return Type.atom("ok");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async" do
      ir = %IR.Case{
        condition: %IR.Variable{name: :my_var},
        clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.Variable{name: :x}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        (await Interpreter.asyncCase(context.vars.my_var, [{match: Type.variablePattern("x"), guards: [], body: async (context) => {
        return context.vars.x;
        }}], context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "records the line the case is on" do
      # case my_var do
      #   x -> x
      # end
      ir = %IR.Case{
        condition: %IR.Variable{name: :my_var},
        clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [],
            body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
          }
        ],
        line: 123
      }

      result = encode_ir(ir)

      assert String.starts_with?(
               result,
               "(Interpreter.setFrameLine(123), Interpreter.case(context.vars.my_var, "
             )
    end
  end

  describe "clause" do
    test "no guards" do
      # case 1 do
      #   x -> 1
      # end
      ir = %IR.Clause{
        match: %IR.Variable{name: :x},
        guards: [],
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      assert encode_ir(ir) ==
               "{match: Type.variablePattern(\"x\"), guards: [], body: (context) => {\nreturn Type.integer(1n);\n}}"
    end

    test "single guard" do
      # case 1 do
      #   x when y -> 1
      # end
      ir = %IR.Clause{
        match: %IR.Variable{name: :x},
        guards: [%IR.Variable{name: :y}],
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      assert encode_ir(ir) ==
               "{match: Type.variablePattern(\"x\"), guards: [(context) => context.vars.y], body: (context) => {\nreturn Type.integer(1n);\n}}"
    end

    test "multiple guards" do
      # case 1 do
      #   x when y when z -> 1
      # end
      ir = %IR.Clause{
        match: %IR.Variable{name: :x},
        guards: [%IR.Variable{name: :y}, %IR.Variable{name: :z}],
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      assert encode_ir(ir) ==
               "{match: Type.variablePattern(\"x\"), guards: [(context) => context.vars.y, (context) => context.vars.z], body: (context) => {\nreturn Type.integer(1n);\n}}"
    end

    # In a param both sides of a match are patterns, so neither is a value the
    # other is matched against - the argument is matched against each of them.
    test "with match operator in param, variable on the left" do
      # (x = %{a: 1}) do
      #  :ok
      ir = %IR.FunctionClause{
        params: [
          %IR.MatchOperator{
            left: %IR.Variable{name: :x},
            right: %IR.MapType{
              data: [{%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}}]
            }
          }
        ],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        }
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.matchPattern(Type.variablePattern("x"), Type.map([[Type.atom("a"), Type.integer(1n)]]))], guards: [], body: (context) => {
        return Type.atom("ok");
        }}\
        """)

      assert encode_ir(ir) == expected
    end

    test "with match operator in param, variable on the right" do
      # (%{a: 1} = x) do
      #  :ok
      ir = %IR.FunctionClause{
        params: [
          %IR.MatchOperator{
            left: %IR.MapType{
              data: [{%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}}]
            },
            right: %IR.Variable{name: :x}
          }
        ],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        }
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.matchPattern(Type.map([[Type.atom("a"), Type.integer(1n)]]), Type.variablePattern("x"))], guards: [], body: (context) => {
        return Type.atom("ok");
        }}\
        """)

      assert encode_ir(ir) == expected
    end

    test "async — guards stay sync, body becomes async" do
      ir = %IR.Clause{
        match: %IR.Variable{name: :x},
        guards: [%IR.Variable{name: :y}],
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               "{match: Type.variablePattern(\"x\"), guards: [(context) => context.vars.y], body: async (context) => {\nreturn Type.integer(1n);\n}}"
    end
  end

  describe "comprehension" do
    test "sync" do
      # for x when x < 3 <- [1, 2],
      #     is_integer(x),
      #     y when y < 5 <- [3, 4],
      #     into: %{},
      #     uniq: true,
      #     do: {x, y}
      #
      # for x when :erlang.<(x, 3) <- [1, 2],
      #     :erlang.is_integer(x),
      #     y when :erlang.<(y, 5) <- [3, 4],
      #     into: %{},
      #     uniq: true,
      #     do: {x, y}

      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :<,
                args: [
                  %IR.Variable{name: :x},
                  %IR.IntegerType{value: 3}
                ]
              }
            ],
            body: %IR.ListType{
              data: [
                %IR.IntegerType{value: 1},
                %IR.IntegerType{value: 2}
              ]
            }
          },
          %IR.ComprehensionFilter{
            expression: %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :is_integer,
              args: [%IR.Variable{name: :x}]
            }
          },
          %IR.Clause{
            match: %IR.Variable{name: :y},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :<,
                args: [
                  %IR.Variable{name: :y},
                  %IR.IntegerType{value: 5}
                ]
              }
            ],
            body: %IR.ListType{
              data: [
                %IR.IntegerType{value: 3},
                %IR.IntegerType{value: 4}
              ]
            }
          }
        ],
        collectable: %IR.MapType{data: []},
        unique: %IR.AtomType{value: true},
        mapper: %IR.TupleType{
          data: [
            %IR.Variable{name: :x},
            %IR.Variable{name: :y}
          ]
        }
      }

      assert encode_ir(ir) ==
               "Interpreter.comprehension([{type: \"generator\", match: Type.variablePattern(\"x\"), guards: [(context) => Erlang[\"\\u{3C}/2\"](context.vars.x, Type.integer(3n))], body: (context) => Type.list([Type.integer(1n), Type.integer(2n)])}, {type: \"filter\", filter: (context) => Erlang[\"is_integer/1\"](context.vars.x)}, {type: \"generator\", match: Type.variablePattern(\"y\"), guards: [(context) => Erlang[\"\\u{3C}/2\"](context.vars.y, Type.integer(5n))], body: (context) => Type.list([Type.integer(3n), Type.integer(4n)])}], Type.map([]), true, (context) => Type.tuple([context.vars.x, context.vars.y]), context)"
    end

    test "async" do
      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [],
            body: %IR.ListType{
              data: [
                %IR.IntegerType{value: 1},
                %IR.IntegerType{value: 2}
              ]
            }
          }
        ],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: %IR.Variable{name: :x}
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               "(await Interpreter.asyncComprehension([{type: \"generator\", match: Type.variablePattern(\"x\"), guards: [], body: async (context) => Type.list([Type.integer(1n), Type.integer(2n)])}], Type.list([]), false, async (context) => context.vars.x, context))"
    end

    test "sync with bitstring generator" do
      assert encode_ir(@bitstring_generator_comprehension_ir) ==
               "Interpreter.comprehension([{type: \"bitstring_generator\", match: Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern(\"x\"), {type: \"integer\"})]), body: (context) => Type.bitstring([Type.bitstringSegment(Type.integer(1n), {type: \"integer\"}), Type.bitstringSegment(Type.integer(2n), {type: \"integer\"})])}], Type.list([]), false, (context) => context.vars.x, context)"
    end

    test "async with bitstring generator" do
      assert encode_ir(@bitstring_generator_comprehension_ir, %Context{async?: true}) ==
               "(await Interpreter.asyncComprehension([{type: \"bitstring_generator\", match: Type.bitstringPattern([Type.bitstringSegment(Type.variablePattern(\"x\"), {type: \"integer\"})]), body: async (context) => Type.bitstring([Type.bitstringSegment(Type.integer(1n), {type: \"integer\"}), Type.bitstringSegment(Type.integer(2n), {type: \"integer\"})])}], Type.list([]), false, async (context) => context.vars.x, context))"
    end

    test "sync with reducer" do
      # for x <- [1, 2], reduce: 0 do
      #   acc when acc < 9 -> acc + x
      #   acc -> acc
      # end
      #
      # for x <- [1, 2], reduce: 0 do
      #   acc when :erlang.<(acc, 9) -> :erlang.+(acc, x)
      #   acc -> acc
      # end

      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [],
            body: %IR.ListType{
              data: [
                %IR.IntegerType{value: 1},
                %IR.IntegerType{value: 2}
              ]
            }
          }
        ],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: nil,
        reducer: %{
          initial_value: %IR.IntegerType{value: 0},
          clauses: [
            %IR.Clause{
              match: %IR.Variable{name: :acc},
              guards: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: :erlang},
                  function: :<,
                  args: [
                    %IR.Variable{name: :acc},
                    %IR.IntegerType{value: 9}
                  ]
                }
              ],
              body: %IR.Block{
                expressions: [
                  %IR.RemoteFunctionCall{
                    module: %IR.AtomType{value: :erlang},
                    function: :+,
                    args: [
                      %IR.Variable{name: :acc},
                      %IR.Variable{name: :x}
                    ]
                  }
                ]
              }
            },
            %IR.Clause{
              match: %IR.Variable{name: :acc},
              guards: [],
              body: %IR.Block{
                expressions: [%IR.Variable{name: :acc}]
              }
            }
          ]
        }
      }

      assert encode_ir(ir) ==
               "Interpreter.comprehensionReduce([{type: \"generator\", match: Type.variablePattern(\"x\"), guards: [], body: (context) => Type.list([Type.integer(1n), Type.integer(2n)])}], Type.integer(0n), [{match: Type.variablePattern(\"acc\"), guards: [(context) => Erlang[\"\\u{3C}/2\"](context.vars.acc, Type.integer(9n))], body: (context) => {\nreturn Erlang[\"+/2\"](context.vars.acc, context.vars.x);\n}}, {match: Type.variablePattern(\"acc\"), guards: [], body: (context) => {\nreturn context.vars.acc;\n}}], context)"
    end

    test "async with reducer" do
      # for x <- [1, 2], reduce: 0 do
      #   acc -> acc + x
      # end
      #
      # for x <- [1, 2], reduce: 0 do
      #   acc -> :erlang.+(acc, x)
      # end

      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [],
            body: %IR.ListType{
              data: [
                %IR.IntegerType{value: 1},
                %IR.IntegerType{value: 2}
              ]
            }
          }
        ],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: nil,
        reducer: %{
          initial_value: %IR.IntegerType{value: 0},
          clauses: [
            %IR.Clause{
              match: %IR.Variable{name: :acc},
              guards: [],
              body: %IR.Block{
                expressions: [
                  %IR.RemoteFunctionCall{
                    module: %IR.AtomType{value: :erlang},
                    function: :+,
                    args: [
                      %IR.Variable{name: :acc},
                      %IR.Variable{name: :x}
                    ]
                  }
                ]
              }
            }
          ]
        }
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               "(await Interpreter.asyncComprehensionReduce([{type: \"generator\", match: Type.variablePattern(\"x\"), guards: [], body: async (context) => Type.list([Type.integer(1n), Type.integer(2n)])}], Type.integer(0n), [{match: Type.variablePattern(\"acc\"), guards: [], body: async (context) => {\nreturn Erlang[\"+/2\"](context.vars.acc, context.vars.x);\n}}], context))"
    end

    test "records the line the comprehension is on" do
      ir = %IR.Comprehension{
        qualifiers: [],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: %IR.Block{expressions: [%IR.AtomType{value: :ok}]},
        reducer: nil,
        line: 123
      }

      result = encode_ir(ir)

      assert String.starts_with?(
               result,
               "(Interpreter.setFrameLine(123), Interpreter.comprehension("
             )
    end
  end

  describe "comprehension frames" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      [context: %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}]
    end

    test "carries the name and the arity of each generator's function", %{context: context} do
      code = "for x when x <- y, x, z <- a, into: [], do: {x, z, b}"

      assert encode_code(code, context) ==
               ~s'(Interpreter.setFrameLine(1), Interpreter.comprehension([{type: "generator", match: Type.variablePattern("x"), guards: [(context) => context.vars.x], body: (context) => context.vars.y, arity: 4}, {type: "filter", filter: (context) => context.vars.x}, {type: "generator", match: Type.variablePattern("z"), guards: [], body: (context) => context.vars.a, arity: 4}], Type.list([]), false, (context) => {\nreturn Type.tuple([context.vars.x, context.vars.z, context.vars.b]);\n}, context, "-my_fun/2-fun-0-"))'
    end

    test "carries the arity of a bitstring generator's function", %{context: context} do
      js = encode_ir(@bitstring_generator_comprehension_ir, context)

      assert js =~ ~s'{type: "integer"})]), arity: 1}], Type.list([])'
      assert String.ends_with?(js, ~s', context, "-my_fun/2-fun-0-")')
    end

    test "carries them with a reducer", %{context: context} do
      js = encode_code("for x <- y, reduce: 0 do acc -> {acc, x, a} end", context)

      assert js =~ "body: (context) => context.vars.y, arity: 3}], Type.integer(0n), "
      assert String.ends_with?(js, ~s'}], context, "-my_fun/2-fun-0-"))')
    end

    test "carries them in waiting code", %{context: context} do
      waiting_context = %{context | async?: true}

      js = encode_code("for x <- y, into: [], do: x", waiting_context)

      assert js =~ "body: async (context) => context.vars.y, arity: 1}], Type.list([]), "
      assert String.ends_with?(js, ~s', context, "-my_fun/2-fun-0-")))')

      reduce_js = encode_code("for x <- y, reduce: 0 do acc -> {acc, x} end", waiting_context)

      assert reduce_js =~
               "body: async (context) => context.vars.y, arity: 2}], Type.integer(0n), "

      assert String.ends_with?(reduce_js, ~s'}], context, "-my_fun/2-fun-0-")))')
    end

    test "carries neither when client stacktraces are disabled", %{context: context} do
      Application.put_env(:hologram, :client_stacktraces, false)

      assert encode_code("for x <- y, into: [], do: x", context) ==
               ~s'Interpreter.comprehension([{type: "generator", match: Type.variablePattern("x"), guards: [], body: (context) => context.vars.y}], Type.list([]), false, (context) => {\nreturn context.vars.x;\n}, context)'
    end

    test "carries neither outside a definition" do
      js = encode_code("for x <- y, into: [], do: x", %Context{module: Aaa.Bbb})

      refute js =~ "arity: "
      assert String.ends_with?(js, ", context))")
    end
  end

  test "comprehension generator" do
    # {a, b} when my_guard(a, 2) -> [1, 2]
    ir = %IR.Clause{
      match: %IR.TupleType{
        data: [
          %IR.Variable{name: :a},
          %IR.Variable{name: :b}
        ]
      },
      guards: [
        %IR.LocalFunctionCall{
          function: :my_guard,
          args: [
            %IR.Variable{name: :a},
            %IR.IntegerType{value: 2}
          ]
        }
      ],
      body: %IR.ListType{
        data: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }
    }

    assert encode_ir(ir, %Context{module: MyModule}) ==
             "{match: Type.tuple([Type.variablePattern(\"a\"), Type.variablePattern(\"b\")]), guards: [(context) => Elixir_MyModule[\"my_guard/2\"](context.vars.a, Type.integer(2n))], body: (context) => Type.list([Type.integer(1n), Type.integer(2n)])}"
  end

  describe "cond" do
    test "sync" do
      clause_1 = %IR.CondClause{
        condition: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :<,
          args: [
            %IR.Variable{name: :x},
            %IR.IntegerType{value: 1}
          ]
        },
        body: %IR.Block{
          expressions: [
            %IR.IntegerType{value: 1}
          ]
        }
      }

      clause_2 = %IR.CondClause{
        condition: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :<,
          args: [
            %IR.Variable{name: :x},
            %IR.IntegerType{value: 2}
          ]
        },
        body: %IR.Block{
          expressions: [
            %IR.IntegerType{value: 2}
          ]
        }
      }

      # cond do
      #   :erlang.<(x, 1) -> 1
      #   :erlang.<(x, 2) -> 2
      # end
      ir = %IR.Cond{clauses: [clause_1, clause_2]}

      expected =
        normalize_newlines("""
        Interpreter.cond([{condition: (context) => Erlang["\\u{3C}/2"](context.vars.x, Type.integer(1n)), body: (context) => {
        return Type.integer(1n);
        }}, {condition: (context) => Erlang["\\u{3C}/2"](context.vars.x, Type.integer(2n)), body: (context) => {
        return Type.integer(2n);
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async" do
      ir = %IR.Cond{
        clauses: [
          %IR.CondClause{
            condition: %IR.Variable{name: :x},
            body: %IR.Block{
              expressions: [%IR.IntegerType{value: 1}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        (await Interpreter.asyncCond([{condition: async (context) => context.vars.x, body: async (context) => {
        return Type.integer(1n);
        }}], context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "records the line the last clause is on, which is where the BEAM reports it" do
      ir = %IR.Cond{
        clauses: [
          %IR.CondClause{
            condition: %IR.Variable{name: :x},
            body: %IR.Block{expressions: [%IR.IntegerType{value: 1}]}
          }
        ],
        line: 123
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(123), Interpreter.cond([{condition: (context) => context.vars.x, body: (context) => {\nreturn Type.integer(1n);\n}}], context))"
    end
  end

  test "cond clause" do
    # :erlang.<(x, 3) ->
    #   1
    #   2
    ir = %IR.CondClause{
      condition: %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :<,
        args: [
          %IR.Variable{name: :x},
          %IR.IntegerType{value: 3}
        ]
      },
      body: %IR.Block{
        expressions: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }
    }

    expected =
      normalize_newlines("""
      {condition: (context) => Erlang[\"\\u{3C}/2\"](context.vars.x, Type.integer(3n)), body: (context) => {
      Type.integer(1n);
      return Type.integer(2n);
      }}\
      """)

    assert encode_ir(ir) == expected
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

  describe "dot operator" do
    setup do
      # my_module.my_key
      ir = %IR.DotOperator{
        left: %IR.Variable{name: :my_module},
        right: %IR.AtomType{value: :my_key}
      }

      [ir: ir]
    end

    test "without a line", %{ir: ir} do
      assert encode_ir(ir) ==
               "Interpreter.dotOperator(context.vars.my_module, Type.atom(\"my_key\"))"
    end

    test "records the line the key is read on", %{ir: ir} do
      assert encode_ir(%{ir | line: 123}) ==
               "(Interpreter.setFrameLine(123), Interpreter.dotOperator(context.vars.my_module, Type.atom(\"my_key\")))"
    end

    test "in waiting code", %{ir: ir} do
      assert encode_ir(ir, %Context{async?: true}) ==
               "(await Interpreter.asyncDotOperator(context.vars.my_module, Type.atom(\"my_key\")))"
    end
  end

  describe "encode_closure/2 (private, tested indirectly)" do
    test "nil" do
      ir = %IR.CondClause{
        condition: nil,
        body: nil
      }

      assert encode_ir(ir) == "{condition: null, body: null}"
    end

    test "non-block, sync" do
      ir = %IR.CondClause{
        condition: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :<,
          args: [
            %IR.Variable{name: :x},
            %IR.IntegerType{value: 3}
          ]
        },
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      expected =
        normalize_newlines("""
        {condition: (context) => Erlang[\"\\u{3C}/2\"](context.vars.x, Type.integer(3n)), body: (context) => {
        return Type.integer(1n);
        }}\
        """)

      assert encode_ir(ir) == expected
    end

    test "non-block, async" do
      ir = %IR.CondClause{
        condition: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :<,
          args: [
            %IR.Variable{name: :x},
            %IR.IntegerType{value: 3}
          ]
        },
        body: %IR.Block{
          expressions: [%IR.IntegerType{value: 1}]
        }
      }

      expected =
        normalize_newlines("""
        {condition: async (context) => Erlang[\"\\u{3C}/2\"](context.vars.x, Type.integer(3n)), body: async (context) => {
        return Type.integer(1n);
        }}\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "block, sync" do
      ir = %IR.CondClause{
        condition: %IR.AtomType{value: true},
        body: %IR.Block{
          expressions: [
            %IR.IntegerType{value: 1},
            %IR.IntegerType{value: 2}
          ]
        }
      }

      expected =
        normalize_newlines("""
        {condition: (context) => Type.atom("true"), body: (context) => {
        Type.integer(1n);
        return Type.integer(2n);
        }}\
        """)

      assert encode_ir(ir) == expected
    end

    test "block, async" do
      ir = %IR.CondClause{
        condition: %IR.AtomType{value: true},
        body: %IR.Block{
          expressions: [
            %IR.IntegerType{value: 1},
            %IR.IntegerType{value: 2}
          ]
        }
      }

      expected =
        normalize_newlines("""
        {condition: async (context) => Type.atom("true"), body: async (context) => {
        Type.integer(1n);
        return Type.integer(2n);
        }}\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end
  end

  describe "encode_elixir_function/6" do
    setup do
      [
        clauses: [
          %IR.FunctionClause{
            params: [%IR.IntegerType{value: 9}],
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :expr_2}]
            }
          },
          %IR.FunctionClause{
            params: [%IR.Variable{name: :z}],
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_float,
                args: [%IR.Variable{name: :z}]
              }
            ],
            body: %IR.Block{
              expressions: [%IR.Variable{name: :z}]
            }
          }
        ]
      ]
    end

    test "escapes a backslash in the module name", %{clauses: clauses} do
      result =
        encode_elixir_function(~S"Aaa\Bbb", :fun_2, 1, :private, clauses, %Context{
          module: Aaa.Bbb
        })

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineElixirFunction("Aaa\\Bbb", "fun_2", 1, "private", '
             )
    end

    test "escapes a quote in the module name", %{clauses: clauses} do
      result =
        encode_elixir_function(~S'Aaa"Bbb', :fun_2, 1, :private, clauses, %Context{
          module: Aaa.Bbb
        })

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineElixirFunction("Aaa\"Bbb", "fun_2", 1, "private", '
             )
    end

    test "escapes the function name", %{clauses: clauses} do
      result =
        encode_elixir_function("Aaa.Bbb", :"a\"b\\c\nd", 1, :private, clauses, %Context{
          module: Aaa.Bbb
        })

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineElixirFunction("Aaa.Bbb", "a\"b\\c\nd", 1, "private", '
             )
    end

    test "names a function called nil", %{clauses: clauses} do
      result =
        encode_elixir_function("Aaa.Bbb", nil, 1, :private, clauses, %Context{module: Aaa.Bbb})

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineElixirFunction("Aaa.Bbb", "nil", 1, "private", '
             )
    end

    test "sync", %{clauses: clauses} do
      context = %Context{module: Aaa.Bbb}

      expected =
        normalize_newlines("""
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_2", 1, "private", [{params: (context) => [Type.integer(9n)], guards: [], body: (context) => {
        return Type.atom("expr_2");
        }}, {params: (context) => [Type.variablePattern("z")], guards: [(context) => Erlang["is_float/1"](context.vars.z)], body: (context) => {
        return context.vars.z;
        }}]);\
        """)

      assert encode_elixir_function("Aaa.Bbb", :fun_2, 1, :private, clauses, context) == expected
    end

    test "async", %{clauses: clauses} do
      async_mfas = MapSet.new([{Aaa.Bbb, :fun_2, 1}])
      context = %Context{module: Aaa.Bbb, async_mfas: async_mfas}

      expected =
        normalize_newlines("""
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_2", 1, "private", [{params: (context) => [Type.integer(9n)], guards: [], body: async (context) => {
        return Type.atom("expr_2");
        }}, {params: (context) => [Type.variablePattern("z")], guards: [(context) => Erlang["is_float/1"](context.vars.z)], body: async (context) => {
        return context.vars.z;
        }}]);\
        """)

      assert encode_elixir_function("Aaa.Bbb", :fun_2, 1, :private, clauses, context) == expected
    end

    test "a function in the copy set also gets a waiting copy", %{clauses: clauses} do
      context = %Context{module: Aaa.Bbb, async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_2, 1}])}

      expected =
        normalize_newlines("""
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_2", 1, "private", [{params: (context) => [Type.integer(9n)], guards: [], body: (context) => {
        return Type.atom("expr_2");
        }}, {params: (context) => [Type.variablePattern("z")], guards: [(context) => Erlang["is_float/1"](context.vars.z)], body: (context) => {
        return context.vars.z;
        }}]);
        Interpreter.defineElixirFunctionCopy("Aaa.Bbb", "fun_2", 1, "private", [{params: (context) => [Type.integer(9n)], guards: [], body: async (context) => {
        return Type.atom("expr_2");
        }}, {params: (context) => [Type.variablePattern("z")], guards: [(context) => Erlang["is_float/1"](context.vars.z)], body: async (context) => {
        return context.vars.z;
        }}]);\
        """)

      assert encode_elixir_function("Aaa.Bbb", :fun_2, 1, :private, clauses, context) == expected
    end

    test "closures in a waiting function and in a waiting copy carry a waiting body" do
      # def fun_5, do: fn x -> x end
      clauses = [
        %IR.FunctionClause{
          params: [],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.AnonymousFunctionType{
                arity: 1,
                captured_function: nil,
                captured_module: nil,
                clauses: [
                  %IR.FunctionClause{
                    params: [%IR.Variable{name: :x}],
                    guards: [],
                    body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
                  }
                ]
              }
            ]
          }
        }
      ]

      waiting_context = %Context{module: Aaa.Bbb, async_mfas: MapSet.new([{Aaa.Bbb, :fun_5, 0}])}

      assert encode_elixir_function("Aaa.Bbb", :fun_5, 0, :public, clauses, waiting_context) =~
               ~s/}}], context, "-fun_5\/0-fun-0-", [{params: /

      copy_context = %Context{
        module: Aaa.Bbb,
        async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_5, 0}])
      }

      [function_js, copy_js] =
        "Aaa.Bbb"
        |> encode_elixir_function(:fun_5, 0, :public, clauses, copy_context)
        |> String.split("\nInterpreter.defineElixirFunctionCopy(")

      assert function_js =~ ~s/}}], context, "-fun_5\/0-fun-0-");/
      assert copy_js =~ ~s/}}], context, "-fun_5\/0-fun-0-", [{params: /
    end

    test "a function outside the copy set gets no waiting copy", %{clauses: clauses} do
      context = %Context{module: Aaa.Bbb, async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_2, 2}])}

      refute encode_elixir_function("Aaa.Bbb", :fun_2, 1, :private, clauses, context) =~
               "defineElixirFunctionCopy"
    end

    test "the function and its waiting copy call other functions the way their code runs" do
      # def fun_4, do: Ccc.my_fun()
      clauses = [
        %IR.FunctionClause{
          params: [],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: Ccc},
                function: :my_fun,
                args: []
              }
            ]
          }
        }
      ]

      context = %Context{module: Aaa.Bbb, async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_4, 0}])}

      expected =
        normalize_newlines("""
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_4", 0, "public", [{params: (context) => [], guards: [], body: (context) => {
        return (globalThis.Elixir_Ccc ?? Interpreter.missingModule("Elixir.Ccc"))["my_fun/0"]();
        }}]);
        Interpreter.defineElixirFunctionCopy("Aaa.Bbb", "fun_4", 0, "public", [{params: (context) => [], guards: [], body: async (context) => {
        return (await (globalThis.Elixir_Ccc ?? Interpreter.missingModule("Elixir.Ccc"))["my_fun@async/0"]());
        }}]);\
        """)

      assert encode_elixir_function("Aaa.Bbb", :fun_4, 0, :public, clauses, context) == expected
    end

    test "a function and its waiting copy share the declarations of their literal sets" do
      # def fun_3(x) when x === :a or x === :b, do: :expr_1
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

      expected =
        normalize_newlines("""
        {
        const s0 = Interpreter.literalSet(() => [Type.atom("a"), Type.atom("b")]);
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_3", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_1");
        }}]);
        Interpreter.defineElixirFunctionCopy("Aaa.Bbb", "fun_3", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: async (context) => {
        return Type.atom("expr_1");
        }}]);
        }\
        """)

      context = %Context{module: Aaa.Bbb, async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_3, 1}])}

      assert encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, context) == expected
    end

    test "a protocol function's waiting copy dispatches with a waiting dynamic call" do
      {{:count, 1}, {visibility, clauses}} =
        Enumerable
        |> IR.for_module()
        |> IR.aggregate_module_funs()
        |> Enum.find(fn {fun_arity, _definition} -> fun_arity == {:count, 1} end)

      context = %Context{
        module: Enumerable,
        async_copy_mfas: MapSet.new([{Enumerable, :count, 1}])
      }

      [function_js, copy_js] =
        "Enumerable"
        |> encode_elixir_function(:count, 1, visibility, clauses, context)
        |> String.split("\nInterpreter.defineElixirFunctionCopy(")

      assert function_js =~ "Interpreter.callNamedFunction("
      assert copy_js =~ "(await Interpreter.asyncCallNamedFunction("
    end

    test "declares one set for two guards that look up in the same literals" do
      # def fun_3(x) when x === :a or x === :b, do: :expr_1
      # def fun_3(x) when x === :a or x === :b, do: :expr_2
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
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_3", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_1");
        }}, {params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_2");
        }}]);
        }\
        """)

      context = %Context{module: Aaa.Bbb}

      assert encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, context) == expected
    end

    test "declares the literal sets of a guard in a clause body" do
      # def fun_3(y) do
      #   case y do
      #     x when x === 1 or x === 2 -> :expr_1
      #   end
      # end
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
        ])

      case_ir = %IR.Case{
        condition: %IR.Variable{name: :y},
        clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :x},
            guards: [guard_ir],
            body: %IR.Block{expressions: [%IR.AtomType{value: :expr_1}]}
          }
        ]
      }

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :y}],
          guards: [],
          body: %IR.Block{expressions: [case_ir]}
        }
      ]

      expected =
        normalize_newlines("""
        {
        const s0 = Interpreter.literalSet(() => [Type.integer(1n), Type.integer(2n)]);
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_3", 1, "public", [{params: (context) => [Type.variablePattern("y")], guards: [], body: (context) => {
        return Interpreter.case(context.vars.y, [{match: Type.variablePattern("x"), guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_1");
        }}], context);
        }}]);
        }\
        """)

      context = %Context{module: Aaa.Bbb}

      assert encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, context) == expected
    end

    test "declares the literal sets of its guards in front of the definition, in the order they are used" do
      # def fun_3(x) when x === :a or x === "b", do: :expr_1
      # def fun_3(x) when x === 1 or x === 2.5, do: :expr_2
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
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_3", 1, "public", [{params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s0.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_1");
        }}, {params: (context) => [Type.variablePattern("x")], guards: [(context) => Type.boolean(s1.has(context.vars.x))], body: (context) => {
        return Type.atom("expr_2");
        }}]);
        }\
        """)

      context = %Context{module: Aaa.Bbb}

      assert encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, context) == expected
    end

    test "leaves nothing in the process dictionary" do
      # def fun_3(x) when x === :a or x === :b, do: :expr_1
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

      encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, %Context{module: Aaa.Bbb})

      assert Process.get_keys() == keys_before
    end

    test "numbers the sets of each function from zero" do
      # def fun_3(x) when x === :a or x === :b, do: :expr_1
      # def fun_4(x) when x === :c or x === :d, do: :expr_1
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

      context = %Context{module: Aaa.Bbb}

      encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses.(:a, :b), context)

      assert encode_elixir_function("Aaa.Bbb", :fun_4, 1, :public, clauses.(:c, :d), context) =~
               ~s'const s0 = Interpreter.literalSet(() => [Type.atom("c"), Type.atom("d")]);'
    end

    test "leaves nothing in the process dictionary when encoding raises" do
      # def fun_3(x) when x === :a or x === :b, do: <IR the encoder has no clause for>
      guard_ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :a}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.AtomType{value: :b})
        ])

      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [guard_ir],
          body: %IR.Block{expressions: [:not_ir]}
        }
      ]

      keys_before = Process.get_keys()

      assert_raise FunctionClauseError, fn ->
        encode_elixir_function("Aaa.Bbb", :fun_3, 1, :public, clauses, %Context{module: Aaa.Bbb})
      end

      assert Process.get_keys() == keys_before
    end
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

  describe "encode_elixir_function_versions/6" do
    setup do
      # (x) when :erlang.orelse(:erlang.=:=(x, :a), :erlang.=:=(x, :b)), do: x
      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [
            %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :orelse,
              args: [
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: :erlang},
                  function: :"=:=",
                  args: [%IR.Variable{name: :x}, %IR.AtomType{value: :a}]
                },
                %IR.RemoteFunctionCall{
                  module: %IR.AtomType{value: :erlang},
                  function: :"=:=",
                  args: [%IR.Variable{name: :x}, %IR.AtomType{value: :b}]
                }
              ]
            }
          ],
          body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
        }
      ]

      [clauses: clauses]
    end

    test "a function in the copy set gets the function alone and the function with its copy", %{
      clauses: clauses
    } do
      copy_context = %Context{
        module: Aaa.Bbb,
        async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_1, 1}])
      }

      {plain_js, with_copy_js} =
        encode_elixir_function_versions("Aaa.Bbb", :fun_1, 1, :public, clauses, copy_context)

      assert plain_js ==
               encode_elixir_function(
                 "Aaa.Bbb",
                 :fun_1,
                 1,
                 :public,
                 clauses,
                 %Context{module: Aaa.Bbb}
               )

      assert with_copy_js ==
               encode_elixir_function("Aaa.Bbb", :fun_1, 1, :public, clauses, copy_context)

      refute plain_js =~ "defineElixirFunctionCopy"
      assert with_copy_js =~ "defineElixirFunctionCopy"
    end

    test "a function outside the copy set has no version with a copy", %{clauses: clauses} do
      context = %Context{module: Aaa.Bbb}

      assert encode_elixir_function_versions("Aaa.Bbb", :fun_1, 1, :public, clauses, context) ==
               {encode_elixir_function("Aaa.Bbb", :fun_1, 1, :public, clauses, context), nil}
    end

    test "escapes the module name in the copy", %{clauses: clauses} do
      copy_context = %Context{
        module: Aaa.Bbb,
        async_copy_mfas: MapSet.new([{Aaa.Bbb, :fun_1, 1}])
      }

      {_plain_js, with_copy_js} =
        encode_elixir_function_versions(
          ~S'Aaa"Bbb\Ccc',
          :fun_1,
          1,
          :public,
          clauses,
          copy_context
        )

      assert with_copy_js =~
               ~S'Interpreter.defineElixirFunctionCopy("Aaa\"Bbb\\Ccc", "fun_1", 1, "public", '
    end

    test "escapes the function name in the copy", %{clauses: clauses} do
      function = :"a\"b\\c\nd"

      copy_context = %Context{
        module: Aaa.Bbb,
        async_copy_mfas: MapSet.new([{Aaa.Bbb, function, 1}])
      }

      {_plain_js, with_copy_js} =
        encode_elixir_function_versions("Aaa.Bbb", function, 1, :public, clauses, copy_context)

      assert with_copy_js =~
               ~S'Interpreter.defineElixirFunctionCopy("Aaa.Bbb", "a\"b\\c\nd", 1, "public", '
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
    # (x, y) do
    #  :expr_1
    #  :expr_2
    test "without guard" do
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}, %IR.AtomType{value: :expr_2}]
        }
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [], body: (context) => {
        Type.atom("expr_1");
        return Type.atom("expr_2");
        }}\
        """)

      assert encode_ir(ir) == expected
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

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [(context) => Erlang["is_integer/1"](context.vars.x)], body: (context) => {
        Type.atom("expr_1");
        return Type.atom("expr_2");
        }}\
        """)

      assert encode_ir(ir) == expected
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

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [(context) => Erlang["is_integer/1"](context.vars.x), (context) => Erlang["is_integer/1"](context.vars.y)], body: (context) => {
        Type.atom("expr_1");
        return Type.atom("expr_2");
        }}\
        """)

      assert encode_ir(ir) == expected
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

      expected =
        normalize_newlines("""
        {params: (context) => [Type.matchPattern(Type.variablePattern("x"), Type.matchPattern(Type.integer(1n), Type.variablePattern("y")))], guards: [], body: (context) => {
        return Type.atom("ok");
        }}\
        """)

      assert encode_ir(ir) == expected
    end

    test "async — guards stay sync, body becomes async" do
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :x}]
          }
        ],
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        }
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [(context) => Erlang["is_integer/1"](context.vars.x)], body: async (context) => {
        return context.vars.x;
        }}\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "with line metadata" do
      # (x) do
      #  :expr_1
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        line: 3
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr_1");
        }, line: 3}\
        """)

      assert encode_ir(ir) == expected
    end

    test "without line metadata when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # (x) do
      #  :expr_1
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        line: 3
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr_1");
        }}\
        """)

      assert encode_ir(ir) == expected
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

      assert encode_ir(ir) =~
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

      assert encode_ir(ir) =~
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

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr_1");
        }, blame: {params: ["x"], guards: []}}\
        """)

      assert encode_ir(ir) == expected
    end

    test "with blame metadata for a clause with a guard" do
      # (x) when :erlang.is_integer(x) do
      #  :expr_1
      ir = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :is_integer,
            args: [%IR.Variable{name: :x}]
          }
        ],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :expr_1}]
        },
        blame: %{params: ["x"], guards: [{:leaf, "is_integer(x)"}]}
      }

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [(context) => Erlang["is_integer/1"](context.vars.x)], body: (context) => {
        return Type.atom("expr_1");
        }, blame: {params: ["x"], guards: [{source: "is_integer(x)", test: (context) => Erlang["is_integer/1"](context.vars.x)}]}}\
        """)

      assert encode_ir(ir) == expected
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

      assert encode_ir(ir) =~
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

      assert encode_ir(ir) =~
               ~s/blame: {params: ["x", "y"], guards: [{operator: "and", operands: [{source: "is_struct(x)", test: (context) => (Interpreter.toBoolean(Erlang["is_map\/1"](context.vars.x)) ? Erlang["is_map_key\/2"](Type.atom("__struct__"), context.vars.x) : Type.boolean(false))}, {source: "y > 1", test: (context) => Erlang[">\/2"](context.vars.y, Type.integer(1n))}]}]}}/
    end

    test "without blame metadata when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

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

      expected =
        normalize_newlines("""
        {params: (context) => [Type.variablePattern("x")], guards: [], body: (context) => {
        return Type.atom("expr_1");
        }}\
        """)

      assert encode_ir(ir) == expected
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
               ~s'Type.boolean(s0.has(Erlang["element/2"](Type.integer(1n), context.vars.t)))'
    end

    test "a call as the subject makes no run outside a guard" do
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

      assert encode_ir(ir, %Context{literal_sets?: true}) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](Erlang["element/2"](Type.integer(1n), context.vars.t), Type.integer(1n))) ? Type.boolean(true) : Erlang["=:=/2"](Erlang["element/2"](Type.integer(1n), context.vars.t), Type.integer(2n)))'
    end

    test "a chain that is one run" do
      # x === 1 or x === 2 or x === 3
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 3})
        ])

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.list([context.vars.y]))) ? Type.boolean(true) : Erlang["=:=/2"](context.vars.x, Type.tuple([Type.integer(1n), context.vars.y])))'
    end

    test "a literal on the left of a comparison makes no run" do
      # 1 === x or 2 === x
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.IntegerType{value: 1}, %IR.Variable{name: :x}),
          strict_equality_ir(%IR.IntegerType{value: 2}, %IR.Variable{name: :x})
        ])

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.integer(1n))) ? Type.boolean(true) : Erlang["is_atom/1"](context.vars.x))'
    end

    test "a variable as the subject makes a run outside a guard" do
      # x === 1 or x === 2
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
        ])

      assert encode_ir(ir, %Context{literal_sets?: true}) ==
               ~s'Type.boolean(s0.has(context.vars.x))'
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
               ~s'Type.boolean(s0.has(context.vars.x))'
    end

    test "no run where the context has no place to declare a set" do
      # x === 1 or x === 2
      ir =
        orelse_chain_ir([
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 1}),
          strict_equality_ir(%IR.Variable{name: :x}, %IR.IntegerType{value: 2})
        ])

      assert encode_ir(ir, %Context{guard?: true}) ==
               ~s'(Interpreter.toBoolean(Erlang["=:=/2"](context.vars.x, Type.integer(1n))) ? Type.boolean(true) : Erlang["=:=/2"](context.vars.x, Type.integer(2n)))'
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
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

      assert encode_ir(ir, %Context{guard?: true, literal_sets?: true}) ==
               ~s'(s0.has(context.vars.x) ? Type.boolean(true) : Type.boolean(s0.has(context.vars.y)))'
    end
  end

  describe "local function call" do
    setup do
      # my_fun!(1, 2)
      ir = %IR.LocalFunctionCall{
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      [ir: ir]
    end

    test "without a line", %{ir: ir} do
      assert encode_ir(ir, %Context{module: Aaa.Bbb.Ccc}) ==
               "Elixir_Aaa_Bbb_Ccc[\"my_fun!/2\"](Type.integer(1n), Type.integer(2n))"
    end

    test "records the line it is called on", %{ir: ir} do
      assert encode_ir(%{ir | line: 123}, %Context{module: Aaa.Bbb.Ccc}) ==
               "(Interpreter.setFrameLine(123), Elixir_Aaa_Bbb_Ccc[\"my_fun!/2\"](Type.integer(1n), Type.integer(2n)))"
    end

    test "records no line inside a guard, which never raises", %{ir: ir} do
      context = %Context{guard?: true, module: Aaa.Bbb.Ccc}

      assert encode_ir(%{ir | line: 123}, context) ==
               "Elixir_Aaa_Bbb_Ccc[\"my_fun!/2\"](Type.integer(1n), Type.integer(2n))"
    end

    test "in waiting code", %{ir: ir} do
      assert encode_ir(ir, %Context{async?: true, module: Aaa.Bbb.Ccc}) ==
               "(await Elixir_Aaa_Bbb_Ccc[\"my_fun!@async/2\"](Type.integer(1n), Type.integer(2n)))"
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

  describe "map update operator" do
    test "single key" do
      # %{x | a: 1}
      ir = %IR.MapUpdateOperator{
        map: %IR.Variable{name: :x},
        data: [{%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}}],
        line: 123
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.mapUpdateOperator(context.vars.x, [[Type.atom("a"), Type.integer(1n)]], 123)/
    end

    test "keys keep source order" do
      # %{x | b: 1, a: 2}
      ir = %IR.MapUpdateOperator{
        map: %IR.Variable{name: :x},
        data: [
          {%IR.AtomType{value: :b}, %IR.IntegerType{value: 1}},
          {%IR.AtomType{value: :a}, %IR.IntegerType{value: 2}}
        ],
        line: 123
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.mapUpdateOperator(context.vars.x, [[Type.atom("b"), Type.integer(1n)], [Type.atom("a"), Type.integer(2n)]], 123)/
    end

    test "records no line when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # %{x | a: 1}
      ir = %IR.MapUpdateOperator{
        map: %IR.Variable{name: :x},
        data: [{%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}}],
        line: 123
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.mapUpdateOperator(context.vars.x, [[Type.atom("a"), Type.integer(1n)]])/
    end

    test "awaits an async map expression inline" do
      # %{Aaa.Bbb.some_async(x) | a: 1}
      ir = %IR.MapUpdateOperator{
        map: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: Aaa.Bbb},
          function: :some_async,
          args: [%IR.Variable{name: :x}]
        },
        data: [{%IR.AtomType{value: :a}, %IR.IntegerType{value: 1}}],
        line: 123
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      assert encode_ir(ir, context) ==
               ~s/Interpreter.mapUpdateOperator((await Elixir_Aaa_Bbb["some_async\/1"](context.vars.x)), [[Type.atom("a"), Type.integer(1n)]], 123)/
    end

    test "awaits an async value inline" do
      # %{x | a: Aaa.Bbb.some_async(y)}
      ir = %IR.MapUpdateOperator{
        map: %IR.Variable{name: :x},
        data: [
          {%IR.AtomType{value: :a},
           %IR.RemoteFunctionCall{
             module: %IR.AtomType{value: Aaa.Bbb},
             function: :some_async,
             args: [%IR.Variable{name: :y}]
           }}
        ],
        line: 123
      }

      context = %Context{
        async?: true,
        async_mfas: MapSet.new([{Aaa.Bbb, :some_async, 1}]),
        module: Aaa.Bbb
      }

      assert encode_ir(ir, context) ==
               ~s/Interpreter.mapUpdateOperator(context.vars.x, [[Type.atom("a"), (await Elixir_Aaa_Bbb["some_async\/1"](context.vars.y))]], 123)/
    end
  end

  describe "match operator" do
    test "literal value on both sides" do
      # 1 = 2
      ir = %IR.MatchOperator{
        left: %IR.IntegerType{value: 1},
        right: %IR.IntegerType{value: 2}
      }

      assert encode_ir(ir) ==
               "Interpreter.matchOperator(Type.integer(2n), Type.integer(1n), context)"
    end

    test "variable in pattern" do
      # x = 2
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.IntegerType{value: 2}
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.matchOperator(Type.integer(2n), Type.variablePattern("x"), context)/
    end

    test "records the line the match is made on" do
      # x = 2
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.IntegerType{value: 2},
        line: 123
      }

      assert encode_ir(ir) ==
               ~s/(Interpreter.setFrameLine(123), Interpreter.matchOperator(Type.integer(2n), Type.variablePattern("x"), context))/
    end

    test "records the line of a match nested in another match" do
      # y = x = 2
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.IntegerType{value: 2},
        line: 123
      }

      assert encode_ir(ir, %Context{match_operator?: true}) ==
               ~s/(Interpreter.setFrameLine(123), Interpreter.matchOperator(Type.integer(2n), Type.variablePattern("x"), context))/
    end

    test "variable in expression" do
      # 1 = x
      ir = %IR.MatchOperator{
        left: %IR.IntegerType{value: 1},
        right: %IR.Variable{name: :x}
      }

      assert encode_ir(ir) ==
               "Interpreter.matchOperator(context.vars.x, Type.integer(1n), context)"
    end

    test "nested, variable in pattern" do
      # x = 2 = 3
      ir = %IR.MatchOperator{
        left: %IR.Variable{name: :x},
        right: %IR.MatchOperator{
          left: %IR.IntegerType{value: 2},
          right: %IR.IntegerType{value: 3}
        }
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.matchOperator(Interpreter.matchOperator(Type.integer(3n), Type.integer(2n), context), Type.variablePattern("x"), context)/
    end

    test "nested, variable in the middle" do
      # 1 = x = 3
      ir = %IR.MatchOperator{
        left: %IR.IntegerType{value: 1},
        right: %IR.MatchOperator{
          left: %IR.Variable{name: :x},
          right: %IR.IntegerType{value: 3}
        }
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.matchOperator(Interpreter.matchOperator(Type.integer(3n), Type.variablePattern("x"), context), Type.integer(1n), context)/
    end

    test "nested, variable in expression" do
      # 1 = 2 = x
      ir = %IR.MatchOperator{
        left: %IR.IntegerType{value: 1},
        right: %IR.MatchOperator{
          left: %IR.IntegerType{value: 2},
          right: %IR.Variable{name: :x}
        }
      }

      assert encode_ir(ir) ==
               "Interpreter.matchOperator(Interpreter.matchOperator(context.vars.x, Type.integer(2n), context), Type.integer(1n), context)"
    end

    test "nested multiple-times" do
      # {a = b, 2, 3} = {1, c = d, 3} = {1, 2, e = f}
      ir = %IR.MatchOperator{
        left: %IR.TupleType{
          data: [
            %IR.MatchOperator{
              left: %IR.Variable{name: :a},
              right: %IR.Variable{name: :b}
            },
            %IR.IntegerType{value: 2},
            %IR.IntegerType{value: 3}
          ]
        },
        right: %IR.MatchOperator{
          left: %IR.TupleType{
            data: [
              %IR.IntegerType{value: 1},
              %IR.MatchOperator{
                left: %IR.Variable{name: :c},
                right: %IR.Variable{name: :d}
              },
              %IR.IntegerType{value: 3}
            ]
          },
          right: %IR.TupleType{
            data: [
              %IR.IntegerType{value: 1},
              %IR.IntegerType{value: 2},
              %IR.MatchOperator{
                left: %IR.Variable{name: :e},
                right: %IR.Variable{name: :f}
              }
            ]
          }
        }
      }

      assert encode_ir(ir) ==
               ~s/Interpreter.matchOperator(Interpreter.matchOperator(Type.tuple([Type.integer(1n), Type.integer(2n), Interpreter.matchOperator(context.vars.f, Type.variablePattern("e"), context)]), Type.tuple([Type.integer(1n), Type.matchPattern(Type.variablePattern("c"), Type.variablePattern("d")), Type.integer(3n)]), context), Type.tuple([Type.matchPattern(Type.variablePattern("a"), Type.variablePattern("b")), Type.integer(2n), Type.integer(3n)]), context)/
    end
  end

  test "match placeholder" do
    # _abc
    assert encode_ir(%IR.MatchPlaceholder{}) == "Type.matchPlaceholder()"
  end

  describe "module attribute operator" do
    test "without special characters" do
      # @abc
      assert encode_ir(%IR.ModuleAttributeOperator{name: :abc}) == ~s'context.vars["@abc"]'
    end

    test "with special characters" do
      # @abc?
      assert encode_ir(%IR.ModuleAttributeOperator{name: :abc?}) == ~s'context.vars["@abc?"]'
    end
  end

  describe "module definition" do
    test "valid IR" do
      # defmodule Aaa.Bbb do
      #   def fun_1(9, 8), :expr_1

      #   def fun_1(c) when :erlang.is_integer(c), do: c

      #   def fun_1(a, b) do
      #     :erlang.+(a, b)
      #   end

      #   defp fun_2(x, y) do
      #     :erlang.*(x, y)
      #   end

      #   defp fun_2(9), do: :expr_2

      #   defp fun_2(z) when :erlang.is_float(z), do: z
      # end
      ir = %IR.ModuleDefinition{
        module: %IR.AtomType{value: Aaa.Bbb},
        body: %IR.Block{
          expressions: [
            %IR.FunctionDefinition{
              name: :fun_1,
              arity: 2,
              visibility: :public,
              clause: %IR.FunctionClause{
                params: [
                  %IR.IntegerType{value: 9},
                  %IR.IntegerType{value: 8}
                ],
                guards: [],
                body: %IR.Block{
                  expressions: [%IR.AtomType{value: :expr_1}]
                }
              }
            },
            %IR.FunctionDefinition{
              name: :fun_1,
              arity: 1,
              visibility: :public,
              clause: %IR.FunctionClause{
                params: [%IR.Variable{name: :c}],
                guards: [
                  %IR.RemoteFunctionCall{
                    module: %IR.AtomType{value: :erlang},
                    function: :is_integer,
                    args: [%IR.Variable{name: :c}]
                  }
                ],
                body: %IR.Block{
                  expressions: [%IR.Variable{name: :c}]
                }
              }
            },
            %IR.FunctionDefinition{
              name: :fun_1,
              arity: 2,
              visibility: :public,
              clause: %IR.FunctionClause{
                params: [
                  %IR.Variable{name: :a},
                  %IR.Variable{name: :b}
                ],
                guards: [],
                body: %IR.Block{
                  expressions: [
                    %IR.RemoteFunctionCall{
                      module: %IR.AtomType{value: :erlang},
                      function: :+,
                      args: [
                        %IR.Variable{name: :a},
                        %IR.Variable{name: :b}
                      ]
                    }
                  ]
                }
              }
            },
            %IR.FunctionDefinition{
              name: :fun_2,
              arity: 2,
              visibility: :private,
              clause: %IR.FunctionClause{
                params: [
                  %IR.Variable{name: :x},
                  %IR.Variable{name: :y}
                ],
                guards: [],
                body: %IR.Block{
                  expressions: [
                    %IR.RemoteFunctionCall{
                      module: %IR.AtomType{value: :erlang},
                      function: :*,
                      args: [
                        %IR.Variable{name: :x},
                        %IR.Variable{name: :y}
                      ]
                    }
                  ]
                }
              }
            },
            %IR.FunctionDefinition{
              name: :fun_2,
              arity: 1,
              visibility: :private,
              clause: %IR.FunctionClause{
                params: [%IR.IntegerType{value: 9}],
                guards: [],
                body: %IR.Block{
                  expressions: [%IR.AtomType{value: :expr_2}]
                }
              }
            },
            %IR.FunctionDefinition{
              name: :fun_2,
              arity: 1,
              visibility: :private,
              clause: %IR.FunctionClause{
                params: [%IR.Variable{name: :z}],
                guards: [
                  %IR.RemoteFunctionCall{
                    module: %IR.AtomType{value: :erlang},
                    function: :is_float,
                    args: [%IR.Variable{name: :z}]
                  }
                ],
                body: %IR.Block{
                  expressions: [%IR.Variable{name: :z}]
                }
              }
            }
          ]
        }
      }

      expected =
        normalize_newlines("""
        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_1", 1, "public", [{params: (context) => [Type.variablePattern("c")], guards: [(context) => Erlang["is_integer/1"](context.vars.c)], body: (context) => {
        return context.vars.c;
        }}]);

        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_1", 2, "public", [{params: (context) => [Type.integer(9n), Type.integer(8n)], guards: [], body: (context) => {
        return Type.atom("expr_1");
        }}, {params: (context) => [Type.variablePattern("a"), Type.variablePattern("b")], guards: [], body: (context) => {
        return Erlang["+/2"](context.vars.a, context.vars.b);
        }}]);

        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_2", 1, "private", [{params: (context) => [Type.integer(9n)], guards: [], body: (context) => {
        return Type.atom("expr_2");
        }}, {params: (context) => [Type.variablePattern("z")], guards: [(context) => Erlang["is_float/1"](context.vars.z)], body: (context) => {
        return context.vars.z;
        }}]);

        Interpreter.defineElixirFunction("Aaa.Bbb", "fun_2", 2, "private", [{params: (context) => [Type.variablePattern("x"), Type.variablePattern("y")], guards: [], body: (context) => {
        return Erlang["*/2"](context.vars.x, context.vars.y);
        }}]);\
        """)

      assert encode_ir(ir) == expected
    end

    test "invalid IR" do
      ir = %IR.ModuleDefinition{
        module: %IR.AtomType{value: Aaa.Bbb},
        body: %IR.Block{
          expressions: [
            %IR.FunctionDefinition{
              name: :fun_1,
              arity: 2,
              visibility: :public,
              clause: %IR.FunctionClause{
                params: [
                  %IR.IntegerType{value: 9},
                  %IR.IntegerType{value: 8}
                ],
                guards: [],
                body: %IR.Block{
                  expressions: [
                    %IR.RemoteFunctionCall{
                      module: %IR.AtomType{value: :erlang},
                      function: :apply,
                      args: [
                        %IR.AtomType{value: MyModule},
                        # intentional error (it should be %IR.AtomType{value: :my_fun} or %IR.Variable{name: :my_fun})
                        :my_fun,
                        %IR.ListType{data: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]}
                      ]
                    }
                  ]
                }
              }
            }
          ]
        }
      }

      expected_msg =
        normalize_newlines("""
        can't encode Aaa.Bbb module definition
        no function clause matching in Hologram.Compiler.Encoder.encode_ir/2\
        """)

      assert_raise RuntimeError, expected_msg, fn -> encode_ir(ir) end
    end
  end

  test "pid" do
    # #PID<0.11.222>
    ir = %IR.PIDType{value: pid("0.11.222")}

    assert encode_ir(ir) == ~s/Type.pid("nonode@nohost", [11, 222, 0])/
  end

  test "pin operator" do
    # ^abc
    assert encode_ir(%IR.PinOperator{variable: %IR.Variable{name: :abc, version: 2}}) ==
             "context.vars.abc_2"
  end

  test "port" do
    # #Port<0.11>
    ir = %IR.PortType{value: port("0.11")}

    assert encode_ir(ir) == ~s/Type.port("nonode@nohost", [11, 0])/
  end

  describe "reference" do
    test "NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT (tag 119)" do
      # Build reference binary in Erlang External Term Format:
      # 131 - VERSION_NUMBER
      # 90 - NEWER_REFERENCE_EXT tag
      # 3::16 - number of ID words (big-endian 16-bit)
      # 119 - SMALL_ATOM_UTF8_EXT tag for node name
      # 13::8 - node name length (8-bit)
      # "nonode@nohost" - node name bytes
      # 0::32 - creation number (32-bit)
      # 1::32, 2::32, 3::32 - three ID words (each 32-bit)
      binary = <<131, 90, 3::16, 119, 13::8, "nonode@nohost", 0::32, 1::32, 2::32, 3::32>>

      ref = :erlang.binary_to_term(binary, [:safe])
      ir = %IR.ReferenceType{value: ref}

      assert encode_ir(ir) == ~s/Type.reference("nonode@nohost", 0, [1, 2, 3])/
    end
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

    test "records the line it is called on" do
      # Aaa.Bbb.Ccc.my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb.Ccc},
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
        line: 123
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(123), (globalThis.Elixir_Aaa_Bbb_Ccc ?? Interpreter.missingModule(\"Elixir.Aaa.Bbb.Ccc\"))[\"my_fun!/2\"](Type.integer(1n), Type.integer(2n)))"
    end

    test "records no line when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # Aaa.Bbb.Ccc.my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb.Ccc},
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
        line: 123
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

    test "called on variable" do
      # x.my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.Variable{name: :x},
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      assert encode_ir(ir) ==
               ~s'Interpreter.callNamedFunction(context.vars.x, Type.atom("my_fun!"), Type.list([Type.integer(1n), Type.integer(2n)]), context)'
    end

    test "called on expression" do
      # (case my_var do
      #   :a -> MyModule1
      #   :b -> MyModule2
      # end).my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.Case{
          condition: %IR.Variable{name: :my_var},
          clauses: [
            %IR.Clause{
              match: %IR.AtomType{value: :a},
              guards: [],
              body: %IR.Block{
                expressions: [%IR.AtomType{value: MyModule1}]
              }
            },
            %IR.Clause{
              match: %IR.AtomType{value: :b},
              guards: [],
              body: %IR.Block{
                expressions: [%IR.AtomType{value: MyModule2}]
              }
            }
          ]
        },
        function: :my_fun!,
        args: [
          %IR.IntegerType{value: 1},
          %IR.IntegerType{value: 2}
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.callNamedFunction(Interpreter.case(context.vars.my_var, [{match: Type.atom("a"), guards: [], body: (context) => {
        return Type.atom("Elixir.MyModule1");
        }}, {match: Type.atom("b"), guards: [], body: (context) => {
        return Type.atom("Elixir.MyModule2");
        }}], context), Type.atom("my_fun!"), Type.list([Type.integer(1n), Type.integer(2n)]), context)\
        """)

      assert encode_ir(ir, %Context{module: MyModule}) == expected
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

    test ":erlang.andalso/2 checks carry the line of the call that makes them" do
      # :erlang.andalso(:erlang.andalso(1, 2), 3), the inner call on line 10 and the outer one on line 11
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :andalso,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
            line: 10
          },
          %IR.IntegerType{value: 3}
        ],
        line: 11
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(11), (Interpreter.toBoolean(Type.integer(1n), 10) && Interpreter.toBoolean(Type.integer(2n), 11) ? Type.integer(3n) : Type.boolean(false)))"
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

    test ":erlang.apply/3 call with non-variable args" do
      # :erlang.apply(MyModule, :my_fun, [1, 2])
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: MyModule},
          %IR.AtomType{value: :my_fun},
          %IR.ListType{
            data: [
              %IR.IntegerType{value: 1},
              %IR.IntegerType{value: 2}
            ]
          }
        ]
      }

      assert encode_ir(ir) ==
               ~s'Interpreter.callNamedFunction(Type.atom("Elixir.MyModule"), Type.atom("my_fun"), Type.list([Type.integer(1n), Type.integer(2n)]), context)'
    end

    test ":erlang.apply/3 call with variable args" do
      # :erlang.apply(module, fun, args)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.Variable{name: :module},
          %IR.Variable{name: :fun},
          %IR.Variable{name: :args}
        ]
      }

      assert encode_ir(ir) ==
               "Interpreter.callNamedFunction(context.vars.module, context.vars.fun, context.vars.args, context)"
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

    test ":erlang.orelse/2 checks carry no line in a guard" do
      # :erlang.orelse(:erlang.orelse(1, 2), 3), the inner call on line 10 and the outer one on line 11
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
            line: 10
          },
          %IR.IntegerType{value: 3}
        ],
        line: 11
      }

      assert encode_ir(ir, %Context{guard?: true}) ==
               "(Interpreter.toBoolean(Type.integer(1n)) || Interpreter.toBoolean(Type.integer(2n)) ? Type.boolean(true) : Type.integer(3n))"
    end

    test ":erlang.orelse/2 checks carry no line when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      # :erlang.orelse(:erlang.orelse(1, 2), 3), the inner call on line 10 and the outer one on line 11
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
            line: 10
          },
          %IR.IntegerType{value: 3}
        ],
        line: 11
      }

      assert encode_ir(ir) ==
               "(Interpreter.toBoolean(Type.integer(1n)) || Interpreter.toBoolean(Type.integer(2n)) ? Type.boolean(true) : Type.integer(3n))"
    end

    test ":erlang.orelse/2 checks carry the line of the call that makes them" do
      # :erlang.orelse(:erlang.orelse(1, 2), 3), the inner call on line 10 and the outer one on line 11
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :orelse,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
            line: 10
          },
          %IR.IntegerType{value: 3}
        ],
        line: 11
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(11), (Interpreter.toBoolean(Type.integer(1n), 10) || Interpreter.toBoolean(Type.integer(2n), 11) ? Type.boolean(true) : Type.integer(3n)))"
    end

    test ":erlang.orelse/2 checks in a tested :erlang.andalso/2 chain carry the line of the call that makes them" do
      # :erlang.orelse(:erlang.andalso(1, 2), 3), the inner call on line 10 and the outer one on line 11
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :andalso,
            args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}],
            line: 10
          },
          %IR.IntegerType{value: 3}
        ],
        line: 11
      }

      assert encode_ir(ir) ==
               "(Interpreter.setFrameLine(11), ((Interpreter.toBoolean(Type.integer(1n), 10) && Interpreter.toBoolean(Type.integer(2n), 11)) ? Type.boolean(true) : Type.integer(3n)))"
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

    test "async - wraps call with await when target MFA is in async_mfas" do
      # Aaa.Bbb.my_fun(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      async_mfas = MapSet.new([{Aaa.Bbb, :my_fun, 2}])
      context = %Context{async_mfas: async_mfas}

      assert encode_ir(ir, context) ==
               "(await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule(\"Elixir.Aaa.Bbb\"))[\"my_fun/2\"](Type.integer(1n), Type.integer(2n)))"
    end

    test "async - no await when target MFA is not in async_mfas" do
      # Aaa.Bbb.my_fun(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      async_mfas = MapSet.new([{Aaa.Bbb, :other_fun, 2}])
      context = %Context{async_mfas: async_mfas}

      assert encode_ir(ir, context) ==
               "(globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule(\"Elixir.Aaa.Bbb\"))[\"my_fun/2\"](Type.integer(1n), Type.integer(2n))"
    end

    test "async - dynamic named function call" do
      # x.my_fun!(1, 2)
      ir = %IR.RemoteFunctionCall{
        module: %IR.Variable{name: :x},
        function: :my_fun!,
        args: [%IR.IntegerType{value: 1}, %IR.IntegerType{value: 2}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await Interpreter.asyncCallNamedFunction(context.vars.x, Type.atom("my_fun!"), Type.list([Type.integer(1n), Type.integer(2n)]), context))'
    end

    test "async - :erlang.apply/3 call" do
      # :erlang.apply(MyModule, :my_fun, [1, 2])
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: MyModule},
          %IR.AtomType{value: :my_fun},
          %IR.ListType{
            data: [
              %IR.IntegerType{value: 1},
              %IR.IntegerType{value: 2}
            ]
          }
        ]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await Interpreter.asyncCallNamedFunction(Type.atom("Elixir.MyModule"), Type.atom("my_fun"), Type.list([Type.integer(1n), Type.integer(2n)]), context))'
    end

    test "async - :erlang.orelse/2 operands are awaited in place" do
      # :erlang.orelse(Aaa.Bbb.my_fun(), Aaa.Bbb.my_fun())
      my_fun_call = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: []
      }

      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [my_fun_call, my_fun_call]
      }

      async_mfas = MapSet.new([{Aaa.Bbb, :my_fun, 0}])
      context = %Context{async?: true, async_mfas: async_mfas}

      assert encode_ir(ir, context) ==
               ~s'(Interpreter.toBoolean((await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["my_fun/0"]())) ? Type.boolean(true) : (await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["my_fun/0"]()))'
    end

    test "waiting code calls an Elixir function through its waiting version" do
      # Aaa.Bbb.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["my_fun@async/1"](Type.integer(1n)))'
    end

    test "waiting code calls a function in async_mfas itself" do
      # Aaa.Bbb.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      context = %Context{async?: true, async_mfas: MapSet.new([{Aaa.Bbb, :my_fun, 1}])}

      assert encode_ir(ir, context) ==
               ~s'(await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["my_fun/1"](Type.integer(1n)))'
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

    test "escapes the function name when the target MFA is in async_mfas" do
      # Aaa.Bbb."a\"b\\c\nd"()
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :"a\"b\\c\nd",
        args: []
      }

      context = %Context{async_mfas: MapSet.new([{Aaa.Bbb, :"a\"b\\c\nd", 0}])}

      assert encode_ir(ir, context) ==
               ~S'(await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["a\"b\\c\nd/0"]())'
    end

    test "escapes the function name when waiting code calls the waiting version" do
      # Aaa.Bbb."a\"b\\c\nd"()
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :"a\"b\\c\nd",
        args: []
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~S'(await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["a\"b\\c\nd@async/0"]())'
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

    test "waiting code calls a manually ported Elixir function the plain way" do
      # Kernel.inspect(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Kernel},
        function: :inspect,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(globalThis.Elixir_Kernel ?? Interpreter.missingModule("Elixir.Kernel"))["inspect/1"](Type.integer(1n))'
    end

    test "waiting code calls an Erlang function that has an async version through it" do
      # :lists.map(x, y)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :lists},
        function: :map,
        args: [%IR.Variable{name: :x}, %IR.Variable{name: :y}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await (globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["map@async/2"](context.vars.x, context.vars.y))'
    end

    test "waiting code calls an Erlang function that has no async version through what the interpreter finds" do
      # :lists.reverse(x)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :lists},
        function: :reverse,
        args: [%IR.Variable{name: :x}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await Interpreter.waitingFunction((globalThis.Erlang_Lists ?? Interpreter.missingModule("lists")), "reverse", 1)(context.vars.x))'
    end

    test "waiting code calls an :erlang function that has no async version the plain way" do
      # :erlang.atom_to_binary(x)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :atom_to_binary,
        args: [%IR.Variable{name: :x}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'Erlang["atom_to_binary/1"](context.vars.x)'
    end

    test "waiting code awaits an Erlang function in the async set" do
      # :aaa_bbb.my_fun(x)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :aaa_bbb},
        function: :my_fun,
        args: [%IR.Variable{name: :x}]
      }

      context = %Context{async?: true, async_mfas: MapSet.new([{:aaa_bbb, :my_fun, 1}])}

      assert encode_ir(ir, context) ==
               ~s'(await (globalThis.Erlang_Aaa_Bbb ?? Interpreter.missingModule("aaa_bbb"))["my_fun/1"](context.vars.x))'
    end

    test "code that doesn't wait calls an Erlang function that has no async version the plain way" do
      # :lists.reverse(x)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :lists},
        function: :reverse,
        args: [%IR.Variable{name: :x}]
      }

      assert encode_ir(ir) ==
               ~s'(globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["reverse/1"](context.vars.x)'
    end

    test "waiting code calls :erlang.apply/2 through its async version" do
      # :erlang.apply(x, y)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [%IR.Variable{name: :x}, %IR.Variable{name: :y}]
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               ~s'(await Erlang["apply@async/2"](context.vars.x, context.vars.y))'
    end

    test "code that doesn't wait calls an Elixir function the plain way" do
      # Aaa.Bbb.my_fun(1)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.IntegerType{value: 1}]
      }

      assert encode_ir(ir, %Context{async_copy_mfas: MapSet.new([{Aaa.Bbb, :my_fun, 1}])}) ==
               ~s'(globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["my_fun/1"](Type.integer(1n))'
    end
  end

  describe "remote function call to :erlang.error/1,2,3" do
    setup do
      [context: %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}]
    end

    test "passes the function that raises", %{context: context} do
      assert encode_code(":erlang.error(x)", context) =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "my_fun", 2])'

      assert encode_code(":erlang.error(x, y)", context) =~
               ~s'Erlang["error/2"](context.vars.x, context.vars.y, ["Elixir.Aaa.Bbb", "my_fun", 2])'

      assert encode_code(":erlang.error(x, y, z)", context) =~
               ~s'Erlang["error/3"](context.vars.x, context.vars.y, context.vars.z, ["Elixir.Aaa.Bbb", "my_fun", 2])'
    end

    test "escapes the function name", %{context: context} do
      assert encode_code(":erlang.error(x)", %{context | function: :"a\"b"}) =~
               ~S'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "a\"b", 2])'
    end

    test "passes it for the literal reasons whose message names it", %{context: context} do
      for reason <- ["function_clause", "undef"] do
        assert encode_code(":erlang.error(:#{reason})", context) =~
                 ~s'Erlang["error/1"](Type.atom("#{reason}"), ["Elixir.Aaa.Bbb", "my_fun", 2])'

        assert encode_code(":erlang.error(:#{reason}, x)", context) =~
                 ~s'Erlang["error/2"](Type.atom("#{reason}"), context.vars.x, ["Elixir.Aaa.Bbb", "my_fun", 2])'
      end
    end

    test "doesn't pass it to error/1 and error/2 for other literal reasons", %{context: context} do
      assert encode_code(":erlang.error(:badarg)", context) =~
               ~s'Erlang["error/1"](Type.atom("badarg"))'

      assert encode_code(":erlang.error(:badarg, x)", context) =~
               ~s'Erlang["error/2"](Type.atom("badarg"), context.vars.x)'

      reasons = ["{:badkey, x}", "{:a, x, y}", "[x]", "%{a: x}", "1", "1.5", ~s'"a"', "<<x>>"]

      for reason <- reasons do
        refute encode_code(":erlang.error(#{reason})", context) =~ "my_fun"
      end
    end

    test "passes it to error/3 for any literal reason", %{context: context} do
      assert encode_code(":erlang.error(:badarg, x, y)", context) =~
               ~s'Erlang["error/3"](Type.atom("badarg"), context.vars.x, context.vars.y, ["Elixir.Aaa.Bbb", "my_fun", 2])'
    end

    test "doesn't pass it for an expanded raise", %{context: context} do
      # raise "my message", raise ArgumentError, message: x and raise x
      reasons = [
        ~s'RuntimeError.exception("my message")',
        "ArgumentError.exception(message: x)",
        "Kernel.Utils.raise(x)"
      ]

      for reason <- reasons do
        refute encode_code(":erlang.error(#{reason})", context) =~ "my_fun"
        refute encode_code(":erlang.error(#{reason}, :none, x)", context) =~ "my_fun"
      end
    end

    test "passes it for an exception struct raised with args", %{context: context} do
      raiser_js = ~s'["Elixir.Aaa.Bbb", "my_fun", 2]'

      assert encode_code(":erlang.error(ArgumentError.exception(x), [y])", context) =~ raiser_js

      assert encode_code(":erlang.error(ArgumentError.exception(x), [y], z)", context) =~
               raiser_js

      assert encode_code(":erlang.error(%ArgumentError{}, [y])", context) =~ raiser_js
      assert encode_code(":erlang.error(%{__struct__: ArgumentError}, [y])", context) =~ raiser_js

      refute encode_code(":erlang.error(%{__struct__: ArgumentError})", context) =~ raiser_js
    end

    test "passes the anonymous function that raises", %{context: context} do
      assert encode_code("fn x -> :erlang.error(x) end", context) =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'
    end

    test "passes the innermost anonymous function that raises", %{context: context} do
      js =
        encode_code(
          "fn x -> fn a, b, c -> :erlang.error(a, b, c) end; :erlang.error(x) end",
          context
        )

      assert js =~
               ~s'Erlang["error/3"](context.vars.a, context.vars.b, context.vars.c, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 3])'

      assert js =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'
    end

    test "counts the outer variables in an anonymous function's arity", %{context: context} do
      assert encode_code("fn x -> :erlang.error(x, y) end", context) =~
               ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 2])'

      assert encode_code("fn x -> :erlang.error(x, [y, z, z]) end", context) =~
               ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 3])'
    end

    test "counts an outer function's param in a nested function's arity", %{context: context} do
      js =
        encode_code(
          "fn x -> fn a, b -> :erlang.error(a, {b, x}) end; :erlang.error(x) end",
          context
        )

      assert js =~
               ~r/Erlang\["error\/2"\]\(.+?, \["Elixir\.Aaa\.Bbb", "-my_fun\/2-fun-0-", 3\]\)/

      assert js =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'
    end

    test "counts the outer variables in a capture's arity", %{context: context} do
      assert encode_code("&:erlang.error(&1, x)", context) =~
               ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 2])'
    end

    test "passes the enclosing function in a function called where it's written", %{
      context: context
    } do
      codes = [
        "(fn x -> :erlang.error(x) end).(1)",
        "(fn x -> :erlang.error(x, y) end).(1)",
        "(&:erlang.error(&1, y)).(1)"
      ]

      for code <- codes, waiting? <- [false, true] do
        js = encode_code(code, %{context | async?: waiting?, copy?: waiting?})

        assert js =~ ~s'["Elixir.Aaa.Bbb", "my_fun", 2])'
        refute js =~ ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-"'
      end
    end

    test "passes the enclosing function in a function called where it's written with simple args",
         %{context: context} do
      args = [
        "",
        "y",
        "y, 1",
        "1.5",
        ~s'"a"',
        ":a",
        "%{}",
        ~s'%{{1, "b"} => [%{a: 2}]}',
        ~s'%URI{path: "a"}',
        "[y, 1]",
        "[1 | y]",
        "{y, [1, {y}]}",
        "[%{a: 1}, y]",
        "&String.upcase/1",
        "{&String.upcase/1, y}"
      ]

      for arg <- args, waiting? <- [false, true] do
        js =
          encode_code(
            "(fn #{called_function_params(arg)} -> :erlang.error(z) end).(#{arg})",
            %{context | async?: waiting?, copy?: waiting?}
          )

        assert js =~ ~s'Erlang["error/1"](context.vars.z, ["Elixir.Aaa.Bbb", "my_fun", 2])'
        refute js =~ ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-"'
      end
    end

    test "passes the anonymous function when it's called where it's written with other args", %{
      context: context
    } do
      args = [
        "String.upcase(y)",
        "other_fun(y)",
        "y + 1",
        "y.field",
        ~S'"a#{y}"',
        "<<y::binary, 1>>",
        "%{a: y}",
        "%{y => 1}",
        "%{a: [1, {y}]}",
        "%URI{path: y}",
        "%{y | a: 1}",
        "fn -> y end",
        "&other_fun/1",
        "{1, String.upcase(y)}",
        "[1, {y, %{a: y}}]",
        "[y | String.upcase(y)]",
        "[String.upcase(y) | y]",
        "y, String.upcase(y)",
        "(case y do 1 -> 2 end)"
      ]

      for arg <- args, waiting? <- [false, true] do
        params = called_function_params(arg)
        arity = if params == "a, b", do: 3, else: 2

        js =
          encode_code(
            "(fn #{params} -> :erlang.error(z) end).(#{arg})",
            %{context | async?: waiting?, copy?: waiting?}
          )

        assert js =~
                 ~s'Erlang["error/1"](context.vars.z, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", #{arity}])'

        refute js =~ ~s'["Elixir.Aaa.Bbb", "my_fun", 2]'
      end
    end

    test "passes the anonymous function around a function called where it's written", %{
      context: context
    } do
      assert encode_code("fn a, b -> (fn x -> :erlang.error(x, {b, y}) end).(a) end", context) =~
               ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 3])'
    end

    test "passes an anonymous function inside a function called where it's written", %{
      context: context
    } do
      js =
        encode_code(
          "(fn x -> fn a -> :erlang.error(a, x) end; :erlang.error(x) end).(y)",
          context
        )

      assert js =~
               ~s'Erlang["error/2"](context.vars.a, context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 2])'

      assert js =~ ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "my_fun", 2])'
    end

    test "passes the anonymous function when a variable that holds it is called", %{
      context: context
    } do
      assert encode_code("f = fn x -> :erlang.error(x) end; f.(1)", context) =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'
    end

    test "passes the function of a comprehension with a single plain generator", %{
      context: context
    } do
      for pattern <- ["x", "_x", "_"], into <- ["[]", "%{}"] do
        assert raiser_arity("for #{pattern} <- y, into: #{into}, do: raiser()", context) == 1
      end
    end

    test "counts the outer variables in the arity of a comprehension's function", %{
      context: context
    } do
      assert raiser_arity("for x <- y, into: [], do: raiser({x, a})", context) == 2
      assert raiser_arity("for x <- y, into: [], do: raiser({x, a, b, b})", context) == 3
      assert raiser_arity("for x <- y, a, into: [], do: raiser(x)", context) == 3
      assert raiser_arity("for x when x > a <- y, into: [], do: raiser(x)", context) == 3
      assert raiser_arity("for {^a, x} <- y, into: [], do: raiser(x)", context) == 3
      assert raiser_arity("for x <- y, reduce: a do b -> raiser({b, c}) end", context) == 3
    end

    test "counts the accumulator in the arity of a comprehension's function", %{
      context: context
    } do
      codes = [
        # Filter
        "for x <- y, x, into: [], do: raiser()",
        "for x <- y, x, into: %{}, do: raiser()",
        "for x <- y, raiser(x), into: [], do: x",
        # Guard
        "for x when x > 1 <- y, into: [], do: raiser()",
        # Pattern that is not a plain variable
        "for {x, _} <- y, into: [], do: raiser(x)",
        "for 1 <- y, into: [], do: raiser()",
        "for x = z <- y, into: [], do: raiser({x, z})",
        # Uniq
        "for x <- y, uniq: true, into: [], do: raiser(x)",
        # Reduce
        "for x <- y, reduce: 0 do acc -> raiser({x, acc}) end",
        "for x <- y, reduce: 0 do acc when acc > x -> raiser(); _ -> 1 end",
        # Unused result
        "for x <- y, do: raiser(x)",
        # Empty binary
        ~s'for x <- y, into: "", do: raiser(x)',
        "for x <- y, into: <<>>, do: raiser(x)"
      ]

      for code <- codes do
        assert {code, raiser_arity(code, context)} == {code, 2}
      end
    end

    test "counts the collector function in the arity of a comprehension's function", %{
      context: context
    } do
      collectables = [
        "a",
        "[1]",
        "%{a: 1}",
        ~s'"a"',
        "my_fun()",
        "MapSet.new([1])",
        "MapSet.new(a)"
      ]

      for collectable <- collectables do
        code = "for x <- y, into: #{collectable}, do: raiser(x)"
        assert {code, raiser_arity(code, context)} == {code, 3}
      end
    end

    test "counts the collector function of an empty MapSet only before Elixir 1.20", %{
      context: context
    } do
      arity = if Version.match?(System.version(), ">= 1.20.0"), do: 2, else: 3

      collectables = [
        "MapSet.new()",
        "MapSet.new([])",
        # %MapSet{} once it's expanded
        "%MapSet{map: %{}}",
        # A module attribute with an empty MapSet once it's expanded
        "%{__struct__: MapSet, map: %{}}"
      ]

      for collectable <- collectables do
        code = "for x <- y, into: #{collectable}, do: raiser(x)"
        assert {code, raiser_arity(code, context)} == {code, arity}
      end
    end

    test "passes the enclosing function in what a comprehension evaluates first", %{
      context: context
    } do
      codes = [
        "for x <- raiser(y), z <- x, into: [], do: raiser(z)",
        "for <<x <- raiser(y)>>, into: [], do: raiser(x)",
        "for x <- y, into: raiser(z), do: raiser(x)",
        "for x <- y, reduce: raiser(z) do acc -> raiser({x, acc}) end"
      ]

      for code <- codes do
        js = encode_raiser_code(code, context)

        # One call is in the enclosing function and the other one in the body.
        assert length(String.split(js, ~s'["Elixir.Aaa.Bbb", "my_fun", 2])')) == 2
        assert length(String.split(js, ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", ')) == 2
      end
    end

    test "passes the function of the generator that a comprehension's part belongs to", %{
      context: context
    } do
      # The function of the first generator also uses what the code of the second one does.
      source = "for x <- y, z <- raiser({x, a}), into: [], do: {z, b}"
      assert raiser_arity(source, context) == 4

      first_filter = "for x <- y, raiser(x), z <- x, into: [], do: {z, a}"
      assert raiser_arity(first_filter, context) == 3

      second_filter = "for x <- y, z <- a, raiser(z), into: [], do: x"
      assert raiser_arity(second_filter, context) == 3

      body = "for x <- y, z <- a, into: [], do: raiser({x, z, b})"
      assert raiser_arity(body, context) == 4

      reducer = "for x <- y, z <- a, reduce: 0 do acc -> raiser({x, z, acc}) end"
      assert raiser_arity(reducer, context) == 3

      collector = "for x <- y, z <- raiser(x), into: a, do: z"
      assert raiser_arity(collector, context) == 3
    end

    test "passes the function of a comprehension with bitstring generators", %{context: context} do
      cases = [
        {"for <<x <- y>>, into: [], do: raiser(x)", 1},
        {"for <<x <- y>>, do: raiser(x)", 1},
        {"for <<x <- y>>, x, into: [], do: raiser(a)", 2},
        {"for <<x::size(a) <- y>>, into: [], do: raiser(x)", 2},
        {"for <<x <- y>>, <<z <- x>>, into: [], do: raiser(z)", 1},
        {"for <<x <- y>>, uniq: true, into: [], do: raiser(x)", 2},
        {"for <<x <- y>>, reduce: 0 do acc -> raiser({x, acc}) end", 2},
        {~s'for <<x <- y>>, into: "", do: raiser(x)', 2},
        {"for <<x <- y>>, into: %{}, do: raiser(x)", 2},
        {"for <<x <- y>>, into: a, do: raiser(x)", 3},
        {"for <<x <- y>>, z <- a, into: [], do: raiser(z)", 2}
      ]

      for {code, arity} <- cases do
        assert {code, raiser_arity(code, context)} == {code, arity}
      end
    end

    test "passes an anonymous function in a comprehension's body", %{context: context} do
      js =
        encode_raiser_code(
          "for x <- y, into: [], do: (raiser(x); fn a, b -> raiser({a, b, x}) end)",
          context
        )

      assert js =~
               ~s'Erlang["error/2"](Type.atom("function_clause"), context.vars.x, ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'

      assert js =~
               ~s'Type.tuple([context.vars.a, context.vars.b, context.vars.x]), ["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 3])'
    end

    test "passes the function of a comprehension in an anonymous function", %{context: context} do
      code = "fn a, b, c -> for x <- a, into: [], do: raiser({x, b}); c end"
      assert raiser_arity(code, context) == 2

      code_after = "fn a, b, c -> for x <- a, into: [], do: x; raiser({b, c}) end"
      assert raiser_arity(code_after, context) == 3
    end

    test "passes the function of a comprehension in waiting code", %{context: context} do
      waiting_context = %{context | async?: true, copy?: true}

      assert raiser_arity("for x <- y, into: [], do: raiser({x, a})", waiting_context) == 2
    end

    test "tells a comprehension's variable from the outer one with the same name", %{
      context: context
    } do
      # for x <- x, into: [], do: :erlang.error(x)
      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{
            match: %IR.Variable{name: :x, version: 1},
            guards: [],
            body: %IR.Variable{name: :x, version: 0}
          }
        ],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :error,
          args: [%IR.Variable{name: :x, version: 1}]
        }
      }

      assert encode_ir(ir, context) =~ ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1])'

      # for x <- y, x <- x, into: [], do: :erlang.error(x)
      nested_ir = %{
        ir
        | qualifiers: [
            %IR.Clause{
              match: %IR.Variable{name: :x, version: 0},
              guards: [],
              body: %IR.Variable{name: :y, version: 2}
            }
            | ir.qualifiers
          ]
      }

      assert encode_ir(nested_ir, context) =~ ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 2])'
    end

    test "passes the function of the else clauses of a with", %{context: context} do
      cases = [
        {"with 1 <- y do z else _ -> raiser() end", 1},
        {"with 1 <- y do z else x -> raiser(x) end", 1},
        {"with 1 <- y do z else x -> raiser({x, a}) end", 2},
        {"with 1 <- y do z else x when x > a -> raiser(b); 2 -> c end", 4},
        {"with 1 <- y, 2 <- z do z else {x, ^a} -> raiser(x) end", 2},
        {"with 1 <- y do z else x -> with 2 <- a do b else c -> raiser({c, x}) end end", 2},
        {"with 1 <- y do z else x -> with 2 <- a do raiser(x) else c -> c end end", 2},
        {"with 1 <- y do z else x -> with {:ok, v} <- a do raiser({v, x}) else c -> c end end",
         2},
        {"fn a, b, c -> with 1 <- a do b else x -> raiser({x, c}) end end", 2}
      ]

      for {code, arity} <- cases, waiting? <- [false, true] do
        waiting_context = %{context | async?: waiting?, copy?: waiting?}

        assert {code, raiser_arity(code, waiting_context)} == {code, arity}
      end
    end

    test "passes the enclosing function in the other parts of a with", %{context: context} do
      codes = [
        "with 1 <- y do raiser(z) else x -> x end",
        "with 1 <- raiser(y) do z else x -> x end",
        "with 1 <- y do z else x -> x end; raiser(y)",
        "with 1 <- y do raiser(z) end"
      ]

      for code <- codes do
        js = encode_raiser_code(code, context)

        assert js =~ ~s'["Elixir.Aaa.Bbb", "my_fun", 2])'
        refute js =~ ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-"'
      end
    end

    test "doesn't pass it in a capture", %{context: context} do
      for arity <- 1..3 do
        js = encode_code("&:erlang.error/#{arity}", context)

        assert js =~ ~s'Erlang["error/#{arity}"]('
        refute js =~ "my_fun"
      end
    end

    test "doesn't pass it outside a function definition" do
      assert encode_code(":erlang.error(x)") =~ ~s'Erlang["error/1"](context.vars.x)'
    end

    test "passes it in waiting code", %{context: context} do
      waiting_context = %{context | async?: true, copy?: true}

      assert encode_code(":erlang.error(x)", waiting_context) =~
               ~s'Erlang["error/1"](context.vars.x, ["Elixir.Aaa.Bbb", "my_fun", 2])'
    end

    test "passes it in both bodies of an anonymous function in waiting code", %{context: context} do
      waiting_context = %{context | async?: true, copy?: true}
      js = encode_code("fn x -> :erlang.error(x) end", waiting_context)

      raiser_js = ~s'["Elixir.Aaa.Bbb", "-my_fun/2-fun-0-", 1]'
      assert length(String.split(js, raiser_js)) == 3
    end

    test "doesn't pass it to other functions", %{context: context} do
      assert encode_code(":erlang.exit(x)", context) =~ ~s'Erlang["exit/1"](context.vars.x)'
    end
  end

  describe "server-only function call" do
    setup do
      # DB.sql("select 1")
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: DB},
        function: :sql,
        args: [%IR.StringType{value: "select 1"}]
      }

      context = %Context{arity: 1, function: :to_string, module: String.Chars.Aaa.Bbb}

      [context: context, ir: ir]
    end

    test "raises an error naming the caller, with the args evaluated first", %{
      context: context,
      ir: ir
    } do
      # DB.sql("select 1", my_fun(x))
      params_ir = %IR.LocalFunctionCall{function: :my_fun, args: [%IR.Variable{name: :x}]}
      ir_with_params = %{ir | args: [%IR.StringType{value: "select 1"}, params_ir]}

      assert encode_ir(ir_with_params, context) ==
               ~s'Interpreter.raiseServerOnlyCallError(Type.atom("Elixir.Hologram.DB"), "sql", [Type.bitstring("select 1"), Elixir_String_Chars_Aaa_Bbb["my_fun/1"](context.vars.x)], "String.Chars.Aaa.Bbb.to_string/1")'
    end

    test "records the line it is called on", %{context: context, ir: ir} do
      assert encode_ir(%{ir | line: 123}, context) ==
               ~s'(Interpreter.setFrameLine(123), Interpreter.raiseServerOnlyCallError(Type.atom("Elixir.Hologram.DB"), "sql", [Type.bitstring("select 1")], "String.Chars.Aaa.Bbb.to_string/1"))'
    end

    test "async - raises without awaiting the raise, args are awaited", %{
      context: context,
      ir: ir
    } do
      # DB.sql(my_fun())
      ir_with_async_arg = %{ir | args: [%IR.LocalFunctionCall{function: :my_fun, args: []}]}
      async_mfas = MapSet.new([{DB, :sql, 1}, {String.Chars.Aaa.Bbb, :my_fun, 0}])

      assert encode_ir(ir_with_async_arg, %{context | async?: true, async_mfas: async_mfas}) ==
               ~s'Interpreter.raiseServerOnlyCallError(Type.atom("Elixir.Hologram.DB"), "sql", [(await Elixir_String_Chars_Aaa_Bbb["my_fun/0"]())], "String.Chars.Aaa.Bbb.to_string/1")'
    end

    test "names the function an anonymous function is defined in", %{ir: ir} do
      clauses = [
        %IR.FunctionClause{
          params: [%IR.Variable{name: :x}],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.AnonymousFunctionType{
                arity: 0,
                captured_function: nil,
                captured_module: nil,
                clauses: [
                  %IR.FunctionClause{
                    params: [],
                    guards: [],
                    body: %IR.Block{expressions: [ir]}
                  }
                ]
              }
            ]
          }
        }
      ]

      js =
        encode_elixir_function("Aaa.Bbb", :my_fun, 1, :public, clauses, %Context{module: Aaa.Bbb})

      assert js =~
               ~s'Interpreter.raiseServerOnlyCallError(Type.atom("Elixir.Hologram.DB"), "sql", [Type.bitstring("select 1")], "Aaa.Bbb.my_fun/1")'
    end

    test ":erlang.apply/3 call with non-variable args raises too", %{context: context} do
      # :erlang.apply(DB, :sql, ["select 1", my_fun(x)])
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: DB},
          %IR.AtomType{value: :sql},
          %IR.ListType{
            data: [
              %IR.StringType{value: "select 1"},
              %IR.LocalFunctionCall{function: :my_fun, args: [%IR.Variable{name: :x}]}
            ]
          }
        ]
      }

      assert encode_ir(ir, context) ==
               ~s'Interpreter.raiseServerOnlyCallError(Type.atom("Elixir.Hologram.DB"), "sql", [Type.bitstring("select 1"), Elixir_String_Chars_Aaa_Bbb["my_fun/1"](context.vars.x)], "String.Chars.Aaa.Bbb.to_string/1")'
    end

    test ":erlang.apply/3 call with variable args stays a dynamic call", %{context: context} do
      # :erlang.apply(DB, :sql, args)
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: DB},
          %IR.AtomType{value: :sql},
          %IR.Variable{name: :args}
        ]
      }

      assert encode_ir(ir, context) ==
               ~s'Interpreter.callNamedFunction(Type.atom("Elixir.Hologram.DB"), Type.atom("sql"), context.vars.args, context)'
    end

    test "function of another arity stays an ordinary call", %{context: context, ir: ir} do
      assert encode_ir(%{ir | args: []}, context) ==
               ~s'(globalThis.Elixir_Hologram_DB ?? Interpreter.missingModule("Elixir.Hologram.DB"))["sql/0"]()'
    end

    test "another function of the module stays an ordinary call", %{context: context, ir: ir} do
      assert encode_ir(%{ir | function: :create}, context) ==
               ~s'(globalThis.Elixir_Hologram_DB ?? Interpreter.missingModule("Elixir.Hologram.DB"))["create/1"](Type.bitstring("select 1"))'
    end

    test "outside a function definition stays an ordinary call", %{ir: ir} do
      assert encode_ir(ir) ==
               ~s'(globalThis.Elixir_Hologram_DB ?? Interpreter.missingModule("Elixir.Hologram.DB"))["sql/1"](Type.bitstring("select 1"))'
    end
  end

  describe "stacktrace" do
    test "encodes as the context's stacktrace field" do
      # __STACKTRACE__
      ir = %IR.Stacktrace{}

      assert encode_ir(ir) == "context.stacktrace"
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

  describe "try" do
    test "body" do
      # try do
      #   :ok
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [], [], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "single rescue clause / without variable / with single module" do
      # try do
      #   :ok
      # rescue
      #   RuntimeError -> :error
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: nil,
            modules: [%IR.AtomType{value: RuntimeError}],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :error}]
            }
          }
        ],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [{variable: null, modules: [Type.atom("Elixir.RuntimeError")], body: (context) => {
        return Type.atom("error");
        }}], [], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multiple rescue clauses" do
      # try do
      #   :ok
      # rescue
      #   ArgumentError -> :error_1
      #   RuntimeError -> :error_2
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: nil,
            modules: [%IR.AtomType{value: ArgumentError}],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :error_1}]
            }
          },
          %IR.TryRescueClause{
            variable: nil,
            modules: [%IR.AtomType{value: RuntimeError}],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :error_2}]
            }
          }
        ],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [{variable: null, modules: [Type.atom("Elixir.ArgumentError")], body: (context) => {
        return Type.atom("error_1");
        }}, {variable: null, modules: [Type.atom("Elixir.RuntimeError")], body: (context) => {
        return Type.atom("error_2");
        }}], [], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with variable" do
      # try do
      #   :ok
      # rescue
      #   e -> :error
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: %IR.Variable{name: :e},
            modules: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :error}]
            }
          }
        ],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [{variable: Type.variablePattern("e"), modules: [], body: (context) => {
        return Type.atom("error");
        }}], [], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with multiple modules" do
      # try do
      #   :ok
      # rescue
      #   [ArgumentError, RuntimeError]-> :error
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: nil,
            modules: [
              %IR.AtomType{value: ArgumentError},
              %IR.AtomType{value: RuntimeError}
            ],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :error}]
            }
          }
        ],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [{variable: null, modules: [Type.atom("Elixir.ArgumentError"), Type.atom("Elixir.RuntimeError")], body: (context) => {
        return Type.atom("error");
        }}], [], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async" do
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        (await Interpreter.asyncTry(async (context) => {
        return Type.atom("ok");
        }, [], [], [], null, context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "with a catch clause" do
      # try do
      #   :ok
      # catch
      #   :throw, value -> value
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [
          %IR.TryCatchClause{
            kind: %IR.AtomType{value: :throw},
            value: %IR.Variable{name: :value},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.Variable{name: :value}]
            }
          }
        ],
        else_clauses: [],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [], [{kind: Type.atom("throw"), value: Type.variablePattern("value"), guards: [], body: (context) => {
        return context.vars.value;
        }}], [], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with an else clause" do
      # try do
      #   :ok
      # else
      #   :ok -> :matched
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [
          %IR.Clause{
            match: %IR.AtomType{value: :ok},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :matched}]
            }
          }
        ],
        after_block: nil
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [], [], [{match: Type.atom("ok"), guards: [], body: (context) => {
        return Type.atom("matched");
        }}], null, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with an after block" do
      # try do
      #   :ok
      # after
      #   :cleanup
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [],
        after_block: %IR.Block{
          expressions: [%IR.AtomType{value: :cleanup}]
        }
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [], [], [], (context) => {
        return Type.atom("cleanup");
        }, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "with rescue, catch, else and after" do
      # try do
      #   :ok
      # rescue
      #   e -> :rescued
      # catch
      #   :throw, value -> value
      # else
      #   :ok -> :matched
      # after
      #   :cleanup
      # end
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: %IR.Variable{name: :e},
            modules: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :rescued}]
            }
          }
        ],
        catch_clauses: [
          %IR.TryCatchClause{
            kind: %IR.AtomType{value: :throw},
            value: %IR.Variable{name: :value},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.Variable{name: :value}]
            }
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.AtomType{value: :ok},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :matched}]
            }
          }
        ],
        after_block: %IR.Block{
          expressions: [%IR.AtomType{value: :cleanup}]
        }
      }

      expected =
        normalize_newlines("""
        Interpreter.try((context) => {
        return Type.atom("ok");
        }, [{variable: Type.variablePattern("e"), modules: [], body: (context) => {
        return Type.atom("rescued");
        }}], [{kind: Type.atom("throw"), value: Type.variablePattern("value"), guards: [], body: (context) => {
        return context.vars.value;
        }}], [{match: Type.atom("ok"), guards: [], body: (context) => {
        return Type.atom("matched");
        }}], (context) => {
        return Type.atom("cleanup");
        }, context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async with an after block" do
      ir = %IR.Try{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [],
        after_block: %IR.Block{
          expressions: [%IR.AtomType{value: :cleanup}]
        }
      }

      expected =
        normalize_newlines("""
        (await Interpreter.asyncTry(async (context) => {
        return Type.atom("ok");
        }, [], [], [], async (context) => {
        return Type.atom("cleanup");
        }, context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "catch clause / without guards" do
      # catch
      #   :throw, value -> :caught
      ir = %IR.TryCatchClause{
        kind: %IR.AtomType{value: :throw},
        value: %IR.Variable{name: :value},
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :caught}]
        }
      }

      assert encode_ir(ir) ==
               "{kind: Type.atom(\"throw\"), value: Type.variablePattern(\"value\"), guards: [], body: (context) => {\nreturn Type.atom(\"caught\");\n}}"
    end

    test "catch clause / with variable kind" do
      # catch
      #   kind, value -> :caught
      ir = %IR.TryCatchClause{
        kind: %IR.Variable{name: :kind},
        value: %IR.Variable{name: :value},
        guards: [],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :caught}]
        }
      }

      assert encode_ir(ir) ==
               "{kind: Type.variablePattern(\"kind\"), value: Type.variablePattern(\"value\"), guards: [], body: (context) => {\nreturn Type.atom(\"caught\");\n}}"
    end

    test "catch clause / with guards" do
      # catch
      #   :throw, value when guard -> :caught
      ir = %IR.TryCatchClause{
        kind: %IR.AtomType{value: :throw},
        value: %IR.Variable{name: :value},
        guards: [%IR.Variable{name: :guard}],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :caught}]
        }
      }

      assert encode_ir(ir) ==
               "{kind: Type.atom(\"throw\"), value: Type.variablePattern(\"value\"), guards: [(context) => context.vars.guard], body: (context) => {\nreturn Type.atom(\"caught\");\n}}"
    end

    test "catch clause / async - guards stay sync, body becomes async" do
      ir = %IR.TryCatchClause{
        kind: %IR.AtomType{value: :throw},
        value: %IR.Variable{name: :value},
        guards: [%IR.Variable{name: :guard}],
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :caught}]
        }
      }

      assert encode_ir(ir, %Context{async?: true}) ==
               "{kind: Type.atom(\"throw\"), value: Type.variablePattern(\"value\"), guards: [(context) => context.vars.guard], body: async (context) => {\nreturn Type.atom(\"caught\");\n}}"
    end

    test "records the line the try is on" do
      ir = %IR.Try{
        body: %IR.Block{expressions: [%IR.AtomType{value: :ok}]},
        rescue_clauses: [],
        catch_clauses: [],
        else_clauses: [],
        after_block: nil,
        line: 123
      }

      result = encode_ir(ir)

      assert String.starts_with?(result, "(Interpreter.setFrameLine(123), Interpreter.try(")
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

  describe "with" do
    test "single-expression body" do
      # with do
      #   :ok
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        clauses: [],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return Type.atom("ok");
        }, [], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multi-expression body" do
      # with do
      #   :a
      #   :b
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [
            %IR.AtomType{value: :a},
            %IR.AtomType{value: :b}
          ]
        },
        clauses: [],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        Type.atom("a");
        return Type.atom("b");
        }, [], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "empty body" do
      # with do
      # end
      ir = %IR.With{
        body: %IR.Block{expressions: []},
        clauses: [],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return Type.atom("nil");
        }, [], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "match clause without guard" do
      # with x <- :ok do
      #   x
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "match clause with single guard" do
      # with x when :erlang.is_integer(x) <- :ok do
      #   x
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_integer,
                args: [%IR.Variable{name: :x}]
              }
            ],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [(context) => Erlang["is_integer/1"](context.vars.x)], expression: (context) => Type.atom("ok")}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "match clause with multiple guards" do
      # with x when :erlang.is_integer(x) when :erlang.>(x, 0) <- :ok do
      #   x
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_integer,
                args: [%IR.Variable{name: :x}]
              },
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :>,
                args: [%IR.Variable{name: :x}, %IR.IntegerType{value: 0}]
              }
            ],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [(context) => Erlang["is_integer/1"](context.vars.x), (context) => Erlang[">/2"](context.vars.x, Type.integer(0n))], expression: (context) => Type.atom("ok")}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "match clause's match is encoded in pattern mode" do
      # key = :ok
      #
      # with ^key <- :ok do
      #   :matched
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :matched}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.PinOperator{variable: %IR.Variable{name: :key}},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return Type.atom("matched");
        }, [{match: context.vars.key, guards: [], expression: (context) => Type.atom("ok")}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "bare clause" do
      # with :erlang.foo(5) do
      #   :ok
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.AtomType{value: :ok}]
        },
        clauses: [
          %IR.WithBareClause{
            expression: %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :foo,
              args: [%IR.IntegerType{value: 5}]
            }
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return Type.atom("ok");
        }, [{expression: (context) => Erlang["foo/1"](Type.integer(5n))}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multiple clauses" do
      # with x <- :a,
      #      y = :b,
      #      z when :erlang.is_atom(z) <- :c do
      #   z
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :z}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :a}
          },
          %IR.WithBareClause{
            expression: %IR.MatchOperator{
              left: %IR.Variable{name: :y},
              right: %IR.AtomType{value: :b}
            }
          },
          %IR.WithMatchClause{
            match: %IR.Variable{name: :z},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_atom,
                args: [%IR.Variable{name: :z}]
              }
            ],
            expression: %IR.AtomType{value: :c}
          }
        ],
        else_clauses: []
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.z;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("a")}, {expression: (context) => Interpreter.matchOperator(Type.atom("b"), Type.variablePattern("y"), context)}, {match: Type.variablePattern("z"), guards: [(context) => Erlang["is_atom/1"](context.vars.z)], expression: (context) => Type.atom("c")}], [], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "single else clause" do
      # with x <- :ok do
      #   x
      # else
      #   :error -> :failed
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.AtomType{value: :error},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [{match: Type.atom("error"), guards: [], body: (context) => {
        return Type.atom("failed");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "multiple else clauses" do
      # with x <- :ok do
      #   x
      # else
      #   :error -> :failed
      #   :timeout -> :timed_out
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.AtomType{value: :error},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          },
          %IR.Clause{
            match: %IR.AtomType{value: :timeout},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :timed_out}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [{match: Type.atom("error"), guards: [], body: (context) => {
        return Type.atom("failed");
        }}, {match: Type.atom("timeout"), guards: [], body: (context) => {
        return Type.atom("timed_out");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "else clause with single guard" do
      # with x <- :ok do
      #   x
      # else
      #   status when :erlang.is_atom(status) -> :failed
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :status},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_atom,
                args: [%IR.Variable{name: :status}]
              }
            ],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [{match: Type.variablePattern("status"), guards: [(context) => Erlang["is_atom/1"](context.vars.status)], body: (context) => {
        return Type.atom("failed");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "else clause with multiple guards" do
      # with x <- :ok do
      #   x
      # else
      #   status when :erlang.is_atom(status) when :erlang.is_integer(status) -> :failed
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.Variable{name: :status},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_atom,
                args: [%IR.Variable{name: :status}]
              },
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_integer,
                args: [%IR.Variable{name: :status}]
              }
            ],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [{match: Type.variablePattern("status"), guards: [(context) => Erlang["is_atom/1"](context.vars.status), (context) => Erlang["is_integer/1"](context.vars.status)], body: (context) => {
        return Type.atom("failed");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "else clause's match is encoded in pattern mode" do
      # expected_error = :timeout
      # with x <- :ok do
      #   x
      # else
      #   ^expected_error -> :failed
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.PinOperator{variable: %IR.Variable{name: :expected_error}},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          }
        ]
      }

      expected =
        normalize_newlines("""
        Interpreter.with((context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [], expression: (context) => Type.atom("ok")}], [{match: context.vars.expected_error, guards: [], body: (context) => {
        return Type.atom("failed");
        }}], context)\
        """)

      assert encode_ir(ir) == expected
    end

    test "async" do
      # with x when :erlang.is_atom(x) <- :ok do
      #   x
      # else
      #   :error -> :failed
      # end
      ir = %IR.With{
        body: %IR.Block{
          expressions: [%IR.Variable{name: :x}]
        },
        clauses: [
          %IR.WithMatchClause{
            match: %IR.Variable{name: :x},
            guards: [
              %IR.RemoteFunctionCall{
                module: %IR.AtomType{value: :erlang},
                function: :is_atom,
                args: [%IR.Variable{name: :x}]
              }
            ],
            expression: %IR.AtomType{value: :ok}
          }
        ],
        else_clauses: [
          %IR.Clause{
            match: %IR.AtomType{value: :error},
            guards: [],
            body: %IR.Block{
              expressions: [%IR.AtomType{value: :failed}]
            }
          }
        ]
      }

      # Body, match-clause expression, and else-clause body are async; guards stay sync.
      expected =
        normalize_newlines("""
        (await Interpreter.asyncWith(async (context) => {
        return context.vars.x;
        }, [{match: Type.variablePattern("x"), guards: [(context) => Erlang["is_atom/1"](context.vars.x)], expression: async (context) => Type.atom("ok")}], [{match: Type.atom("error"), guards: [], body: async (context) => {
        return Type.atom("failed");
        }}], context))\
        """)

      assert encode_ir(ir, %Context{async?: true}) == expected
    end

    test "records the line the with is on" do
      ir = %IR.With{
        clauses: [%IR.WithBareClause{expression: %IR.AtomType{value: :ok}}],
        else_clauses: [],
        body: %IR.Block{expressions: [%IR.AtomType{value: :ok}]},
        line: 123
      }

      result = encode_ir(ir)

      assert String.starts_with?(result, "(Interpreter.setFrameLine(123), Interpreter.with(")
    end
  end

  describe "frame of the else clauses of a with" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, true)

      [
        code: "with 1 <- y do z else x -> {x, a, b} end",
        context: %Context{arity: 2, function: :my_fun, module: Aaa.Bbb}
      ]
    end

    test "carries the name and the arity of the else clauses' function", %{
      code: code,
      context: context
    } do
      assert encode_code(code, context) ==
               ~s'(Interpreter.setFrameLine(1), Interpreter.with((context) => {\nreturn context.vars.z;\n}, [{match: Type.integer(1n), guards: [], expression: (context) => context.vars.y}], [{match: Type.variablePattern("x"), guards: [], body: (context) => {\nreturn Type.tuple([context.vars.x, context.vars.a, context.vars.b]);\n}}], context, "-my_fun/2-fun-0-", 3))'
    end

    test "carries them in waiting code", %{code: code, context: context} do
      js = encode_code(code, %{context | async?: true})

      assert js =~ "(await Interpreter.asyncWith("
      assert String.ends_with?(js, ~s'}], context, "-my_fun/2-fun-0-", 3)))')
    end

    test "carries neither without else clauses", %{context: context} do
      js = encode_code("with 1 <- y do z end", context)

      assert String.ends_with?(js, "], [], context))")
    end

    test "carries neither when client stacktraces are disabled", %{code: code, context: context} do
      Application.put_env(:hologram, :client_stacktraces, false)

      js = encode_code(code, context)

      assert String.ends_with?(js, "}], context)")
    end

    test "carries neither outside a definition", %{code: code} do
      js = encode_code(code, %Context{module: Aaa.Bbb})

      assert String.ends_with?(js, "}], context))")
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

  describe "encode_client_term!/1" do
    test "replaces server-only attribute values with the sentinel" do
      entity = %Module15{
        id: "test-id-1",
        label: "Report",
        secret_note: "note_secret_v9",
        token: "tok_W7pL"
      }

      expected =
        normalize_newlines("""
        Type.map([[Type.atom("__meta__"), Type.map([[Type.atom("__struct__"), Type.atom("Elixir.Hologram.Entity.Metadata")], [Type.atom("attribute_ops"), Type.map([])], [Type.atom("claim"), Type.atom("nil")], [Type.atom("relationship_ops"), Type.map([])], [Type.atom("revisions"), Type.map([])], [Type.atom("stamp"), Type.atom("nil")], [Type.atom("waiting"), Type.map([])]])], [Type.atom("__struct__"), Type.atom("Elixir.Hologram.Test.Fixtures.Entity.Module15")], [Type.atom("created_at"), Type.atom("nil")], [Type.atom("id"), Type.bitstring("test-id-1")], [Type.atom("label"), Type.bitstring("Report")], [Type.atom("secret_note"), Type.map([[Type.atom("__meta__"), Type.map([[Type.atom("field"), Type.atom("secret_note")]])], [Type.atom("__struct__"), Type.atom("Elixir.Hologram.Entity.ServerOnly")]])], [Type.atom("server_created_at"), Type.atom("nil")], [Type.atom("server_created_seq"), Type.atom("nil")], [Type.atom("server_updated_at"), Type.atom("nil")], [Type.atom("server_updated_seq"), Type.atom("nil")], [Type.atom("token"), Type.map([[Type.atom("__meta__"), Type.map([[Type.atom("field"), Type.atom("token")]])], [Type.atom("__struct__"), Type.atom("Elixir.Hologram.Entity.ServerOnly")]])], [Type.atom("updated_at"), Type.atom("nil")]])\
        """)

      encoded = encode_client_term!(entity)

      assert encoded == expected

      # Guards the security property against an expected-string regeneration that copies in a
      # secret the strip stopped producing.
      refute String.contains?(encoded, "note_secret_v9")
      refute String.contains?(encoded, "tok_W7pL")
    end

    test "encodes a term holding no entity structs identically to encode_term!/1" do
      term = %{a: [1, {:b, "c"}]}

      assert encode_client_term!(term) == encode_term!(term)
    end
  end

  describe "encode_term/1" do
    test "can be encoded into JavaScript" do
      assert encode_term(123) == {:ok, "Type.integer(123n)"}
    end

    test "can't be encoded into JavaScript" do
      expected_msg =
        if SystemUtils.otp_version() >= 23 do
          "term contains a function that is not a named function capture"
        else
          "term contains a function that is not a remote function capture"
        end

      assert encode_term(fn x -> x end) == {:error, expected_msg}
    end
  end

  describe "encode_term!/1" do
    test "anonymous function (non-capture)" do
      expected_msg =
        if SystemUtils.otp_version() >= 23 do
          "term contains a function that is not a named function capture"
        else
          "term contains a function that is not a remote function capture"
        end

      assert_error ArgumentError, expected_msg, fn -> encode_term!(fn x, y -> x * y end) end
    end

    test "anonymous function (capture)" do
      expected =
        normalize_newlines("""
        Type.functionCapture("DateTime", "now", 2, [{params: (context) => [Type.variablePattern("$1"), Type.variablePattern("$2")], guards: [], body: (context) => {
        return (globalThis.Elixir_DateTime ?? Interpreter.missingModule("Elixir.DateTime"))["now/2"](context.vars["$1"], context.vars["$2"]);
        }}], context)\
        """)

      assert encode_term!(&DateTime.now/2) == expected
    end

    test "atom" do
      assert encode_term!(:abc) == ~s/Type.atom("abc")/
    end

    test "bitstring" do
      assert encode_term!("abc") == ~s/Type.bitstring("abc")/
    end

    test "bitstring that is not valid UTF-8" do
      assert encode_term!(<<240, 145, 163>>) == ~s/Type.bitstring("f091a3", "hex")/
    end

    test "bitstring that is not byte-aligned and not valid UTF-8" do
      # Macro.escape makes this a one-bit integer segment followed by the rest as a binary.
      assert encode_term!(<<255, 1::1>>) ==
               ~s/Type.bitstring([Type.bitstringSegment(Type.integer(1n), {type: "integer", size: Type.integer(1n)}), Type.bitstringSegment(Type.bitstring("ff", "hex"), {type: "binary"})])/
    end

    test "float, non-zero" do
      assert encode_term!(1.23) == "Type.float(1.23)"
    end

    test "float, signed zero, positive" do
      assert encode_term!(+0.0) == "Type.float(0.0)"
    end

    test "float, signed zero, negative" do
      assert encode_term!(-0.0) == "Type.float(-0.0)"
    end

    test "integer" do
      assert encode_term!(123) == "Type.integer(123n)"
    end

    test "improper list" do
      assert encode_term!([1, 2 | 3]) ==
               "Interpreter.consOperator(Type.integer(1n), Interpreter.consOperator(Type.integer(2n), Type.integer(3n)))"
    end

    test "list" do
      assert encode_term!([:abc, 123]) == ~s/Type.list([Type.atom("abc"), Type.integer(123n)])/
    end

    test "map" do
      assert encode_term!(%{:a => 1, "b" => 2.0}) ==
               ~s/Type.map([[Type.atom("a"), Type.integer(1n)], [Type.bitstring("b"), Type.float(2.0)]])/
    end

    test "pid" do
      assert encode_term!(pid("0.11.222")) == ~s/Type.pid("nonode@nohost", [11, 222, 0])/
    end

    test "port" do
      assert encode_term!(port("0.11")) == ~s/Type.port("nonode@nohost", [11, 0])/
    end

    test "port with an id a JavaScript Number holds exactly" do
      port =
        :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 9_007_199_254_740_991::64, 7::32>>)

      assert encode_term!(port) == ~s/Type.port("a@host", [9007199254740991, 7])/
    end

    test "port with an id over 2^53" do
      port =
        :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 9_007_199_254_740_993::64, 7::32>>)

      assert encode_term!(port) == ~s/Type.port("a@host", [9007199254740993n, 7])/
    end

    test "reference" do
      assert encode_term!(ref("0.1.2.3")) == ~s/Type.reference("nonode@nohost", 0, [3, 2, 1])/
    end

    test "tuple" do
      assert encode_term!({:abc, 123}) == ~s/Type.tuple([Type.atom("abc"), Type.integer(123n)])/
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
