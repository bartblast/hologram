defmodule Hologram.Compiler.IRTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.IR

  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Regex, as: HologramRegex
  alias Hologram.Test.Fixtures.Compiler.IR.Module1

  defp my_fun(x, y), do: x + y

  describe "aggregate_module_funs/1" do
    test "module doesn't have any functions" do
      module_def = %IR.ModuleDefinition{
        module: %IR.AtomType{value: MyModule},
        body: %IR.Block{expressions: []}
      }

      assert aggregate_module_funs(module_def) == []
    end

    test "module has functions" do
      fun_clause_1 = %IR.FunctionClause{
        params: [%IR.Variable{name: :a}, %IR.Variable{name: :b}],
        guards: [],
        body: %IR.Block{expressions: [%IR.Variable{name: :a}]}
      }

      fun_clause_2 = %IR.FunctionClause{
        params: [%IR.Variable{name: :a}, %IR.Variable{name: :b}],
        guards: [%IR.LocalFunctionCall{function: :is_integer, args: [%IR.Variable{name: :a}]}],
        body: %IR.Block{expressions: [%IR.Variable{name: :b}]}
      }

      fun_clause_3 = %IR.FunctionClause{
        params: [%IR.Variable{name: :x}],
        guards: [],
        body: %IR.Block{expressions: [%IR.Variable{name: :x}]}
      }

      module_def = %IR.ModuleDefinition{
        module: %IR.AtomType{value: MyModule},
        body: %IR.Block{
          expressions: [
            %IR.FunctionDefinition{
              name: :my_fun_a,
              arity: 2,
              visibility: :public,
              clause: fun_clause_1
            },
            %IR.FunctionDefinition{
              name: :my_fun_a,
              arity: 2,
              visibility: :public,
              clause: fun_clause_2
            },
            %IR.FunctionDefinition{
              name: :my_fun_b,
              arity: 1,
              visibility: :private,
              clause: fun_clause_3
            },
            %IR.IgnoredExpression{type: :public_macro_definition}
          ]
        }
      }

      assert aggregate_module_funs(module_def) == [
               {{:my_fun_a, 2}, {:public, [fun_clause_1, fun_clause_2]}},
               {{:my_fun_b, 1}, {:private, [fun_clause_3]}}
             ]
    end

    test "functions are sorted by name and arity" do
      fun_clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{expressions: [%IR.IntegerType{value: 1}]}
      }

      module_def = %IR.ModuleDefinition{
        module: %IR.AtomType{value: MyModule},
        body: %IR.Block{
          expressions: [
            %IR.FunctionDefinition{
              name: :my_fun_b,
              arity: 1,
              visibility: :public,
              clause: fun_clause
            },
            %IR.FunctionDefinition{
              name: :my_fun_a,
              arity: 2,
              visibility: :public,
              clause: fun_clause
            },
            %IR.FunctionDefinition{
              name: :my_fun_a,
              arity: 1,
              visibility: :private,
              clause: fun_clause
            }
          ]
        }
      }

      assert aggregate_module_funs(module_def) == [
               {{:my_fun_a, 1}, {:private, [fun_clause]}},
               {{:my_fun_a, 2}, {:public, [fun_clause]}},
               {{:my_fun_b, 1}, {:public, [fun_clause]}}
             ]
    end
  end

  test "for_code/1" do
    assert for_code("[1, :b]", %Context{}) == %IR.ListType{
             data: [
               %IR.IntegerType{value: 1},
               %IR.AtomType{value: :b}
             ]
           }
  end

  describe "for_module/1" do
    @expected %IR.ModuleDefinition{
      module: %IR.AtomType{
        value: Module1
      },
      body: %IR.Block{
        expressions: [
          %IR.FunctionDefinition{
            name: :my_fun_1,
            arity: 2,
            visibility: :public,
            clause: %IR.FunctionClause{
              params: [
                %IR.Variable{name: :x, version: 0},
                %IR.Variable{name: :y, version: 1}
              ],
              guards: [],
              body: %IR.Block{
                expressions: [
                  %IR.RemoteFunctionCall{
                    module: %IR.AtomType{value: :erlang},
                    function: :+,
                    args: [
                      %IR.Variable{name: :x, version: 0},
                      %IR.Variable{name: :y, version: 1}
                    ],
                    line: 4
                  }
                ]
              },
              line: 3,
              blame: %{params: ["x", "y"], guards: []}
            }
          },
          %IR.FunctionDefinition{
            name: :my_fun_2,
            arity: 0,
            visibility: :public,
            clause: %IR.FunctionClause{
              params: [],
              guards: [],
              body: %IR.Block{
                expressions: [
                  %IR.AnonymousFunctionType{
                    arity: 2,
                    captured_function: :my_fun_1,
                    captured_module: Module1,
                    clauses: [
                      %IR.FunctionClause{
                        params: [
                          %IR.Variable{name: :"$1"},
                          %IR.Variable{name: :"$2"}
                        ],
                        guards: [],
                        body: %IR.Block{
                          expressions: [
                            %IR.LocalFunctionCall{
                              function: :my_fun_1,
                              args: [
                                %IR.Variable{name: :"$1"},
                                %IR.Variable{name: :"$2"}
                              ],
                              line: 7
                            }
                          ]
                        },
                        line: 7
                      }
                    ]
                  }
                ]
              },
              line: 7,
              blame: %{params: [], guards: []}
            }
          }
        ]
      }
    }

    test "with BEAM path not specified" do
      assert for_module(Module1) == @expected
    end

    test "with BEAM path specified" do
      beam_path = :code.which(Module1)
      assert for_module(Module1, beam_path) == @expected
    end
  end

  describe "for_term/1" do
    test "can be represented in IR" do
      assert for_term(123) == {:ok, %IR.IntegerType{value: 123}}
    end

    test "can't be represented in IR" do
      expected_msg =
        if SystemUtils.otp_version() >= 23 do
          "term contains a function that is not a named function capture"
        else
          "term contains a function that is not a remote function capture"
        end

      assert for_term(fn x -> x end) == {:error, expected_msg}
    end
  end

  defp exported_pattern_ir({:re_exported_pattern, _header, source, opts, _code} = exported) do
    {:re_exported_pattern, header, ^source, ^opts, code} =
      HologramRegex.to_client_pattern(exported)

    assert code != elem(exported, 4)

    %IR.TupleType{
      data: [
        %IR.AtomType{value: :re_exported_pattern},
        for_term!(header),
        for_term!(source),
        for_term!(opts),
        for_term!(code)
      ]
    }
  end

  describe "for_term!/1" do
    test "local function capture" do
      term = &my_fun/2

      if SystemUtils.otp_version() >= 23 do
        assert for_term!(term) == %IR.AnonymousFunctionType{
                 arity: 2,
                 captured_function: :my_fun,
                 captured_module: Hologram.Compiler.IRTest,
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
                           module: %IR.AtomType{
                             value: Hologram.Compiler.IRTest
                           },
                           function: :my_fun,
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
      else
        assert_error ArgumentError,
                     "term contains a function that is not a remote function capture",
                     fn ->
                       for_term!(term)
                     end
      end
    end

    test "remote function capture" do
      term = &DateTime.now/2

      # credo:disable-for-lines:26 Credo.Check.Design.DuplicatedCode
      assert for_term!(term) == %IR.AnonymousFunctionType{
               arity: 2,
               captured_function: :now,
               captured_module: DateTime,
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
                         module: %IR.AtomType{value: DateTime},
                         function: :now,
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
    end

    test "anonymous function (non-capture)" do
      term = fn x, y -> x + y end

      expected_msg =
        if SystemUtils.otp_version() >= 23 do
          "term contains a function that is not a named function capture"
        else
          "term contains a function that is not a remote function capture"
        end

      assert_error ArgumentError, expected_msg, fn -> for_term!(term) end
    end

    test "anonymous function (capture)" do
      term = &(&1 + &2 + &3)

      expected_msg =
        if SystemUtils.otp_version() >= 23 do
          "term contains a function that is not a named function capture"
        else
          "term contains a function that is not a remote function capture"
        end

      assert_error ArgumentError, expected_msg, fn -> for_term!(term) end
    end

    test "atom" do
      term = :abc
      assert for_term!(term) == %IR.AtomType{value: term}
    end

    test "bitstring (binary)" do
      term = "abc"
      assert for_term!(term) == %IR.StringType{value: "abc"}
    end

    test "bitstring (non-binary)" do
      term = <<1::1, 0::1>>

      assert for_term!(term) == %IR.BitstringType{
               segments: [
                 %IR.BitstringSegment{
                   value: %IR.IntegerType{value: 2},
                   modifiers: [
                     type: :integer,
                     size: %IR.IntegerType{value: 2}
                   ]
                 }
               ]
             }
    end

    test "float" do
      term = 1.23
      assert for_term!(term) == %IR.FloatType{value: term}
    end

    test "integer" do
      term = 123
      assert for_term!(term) == %IR.IntegerType{value: term}
    end

    test "list" do
      term = [123, :abc]

      assert for_term!(term) == %IR.ListType{
               data: [
                 %IR.IntegerType{value: 123},
                 %IR.AtomType{value: :abc}
               ]
             }
    end

    test "improper list with a single element" do
      term = [1 | 2]

      assert for_term!(term) == %IR.ConsOperator{
               head: %IR.IntegerType{value: 1},
               tail: %IR.IntegerType{value: 2}
             }
    end

    test "improper list with multiple elements" do
      term = [1, 2 | 3]

      assert for_term!(term) == %IR.ConsOperator{
               head: %IR.IntegerType{value: 1},
               tail: %IR.ConsOperator{
                 head: %IR.IntegerType{value: 2},
                 tail: %IR.IntegerType{value: 3}
               }
             }
    end

    test "improper list with a non-scalar tail" do
      term = [1 | {2, 3}]

      assert for_term!(term) == %IR.ConsOperator{
               head: %IR.IntegerType{value: 1},
               tail: %IR.TupleType{
                 data: [%IR.IntegerType{value: 2}, %IR.IntegerType{value: 3}]
               }
             }
    end

    test "improper list nested in a map" do
      term = %{a: [1 | 2]}

      assert for_term!(term) == %IR.MapType{
               data: [
                 {%IR.AtomType{value: :a},
                  %IR.ConsOperator{
                    head: %IR.IntegerType{value: 1},
                    tail: %IR.IntegerType{value: 2}
                  }}
               ]
             }
    end

    test "improper list nested in a tuple" do
      term = {:a, [1 | 2]}

      assert for_term!(term) == %IR.TupleType{
               data: [
                 %IR.AtomType{value: :a},
                 %IR.ConsOperator{
                   head: %IR.IntegerType{value: 1},
                   tail: %IR.IntegerType{value: 2}
                 }
               ]
             }
    end

    test "improper list nested in a proper list" do
      term = [:a, [1 | 2]]

      assert for_term!(term) == %IR.ListType{
               data: [
                 %IR.AtomType{value: :a},
                 %IR.ConsOperator{
                   head: %IR.IntegerType{value: 1},
                   tail: %IR.IntegerType{value: 2}
                 }
               ]
             }
    end

    test "map" do
      term = %{123 => :abc, "xyz" => 9.87}

      assert for_term!(term) == %IR.MapType{
               data: [
                 {%IR.IntegerType{value: 123}, %IR.AtomType{value: :abc}},
                 {%IR.StringType{value: "xyz"}, %IR.FloatType{value: 9.87}}
               ]
             }
    end

    test "pid" do
      term = pid("0.11.222")
      assert for_term!(term) == %IR.PIDType{value: term}
    end

    test "port" do
      term = port("0.11")
      assert for_term!(term) == %IR.PortType{value: term}
    end

    test "reference" do
      term = make_ref()
      assert for_term!(term) == %IR.ReferenceType{value: term}
    end

    test "Regex struct" do
      term = ~r/a(b+)/
      {:ok, exported} = :re.compile(term.source, [:export | term.opts])

      assert %IR.MapType{data: data} = for_term!(term)

      data_map = Map.new(data)

      assert data_map[%IR.AtomType{value: :__struct__}] == %IR.AtomType{value: Regex}
      assert data_map[%IR.AtomType{value: :opts}] == %IR.ListType{data: []}
      assert data_map[%IR.AtomType{value: :source}] == for_term!("a(b+)")

      assert data_map[%IR.AtomType{value: :re_pattern}] == %IR.RemoteFunctionCall{
               module: %IR.AtomType{value: :re},
               function: :import,
               args: [exported_pattern_ir(exported)]
             }
    end

    test "Regex struct with the E modifier" do
      term = ~r/a(b+)/E

      assert %IR.MapType{data: data} = for_term!(term)

      assert Map.new(data)[%IR.AtomType{value: :re_pattern}] ==
               exported_pattern_ir(term.re_pattern)
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("a(b+)", [:export, :caseless])

      assert for_term!(exported) == exported_pattern_ir(exported)
    end

    test "tuple" do
      term = {123, :abc}

      assert for_term!(term) == %IR.TupleType{
               data: [
                 %IR.IntegerType{value: 123},
                 %IR.AtomType{value: :abc}
               ]
             }
    end
  end

  describe "free_variables/1" do
    defp block_ir(expressions), do: %IR.Block{expressions: expressions}

    defp fun_ir(params, expressions, guards \\ []) do
      %IR.AnonymousFunctionType{
        arity: length(params),
        captured_function: nil,
        captured_module: nil,
        clauses: [
          %IR.FunctionClause{params: params, guards: guards, body: block_ir(expressions)}
        ]
      }
    end

    defp var_ir(name, version), do: %IR.Variable{name: name, version: version}

    test "used variable" do
      ir = %IR.LocalFunctionCall{function: :my_fun, args: [var_ir(:x, 0), var_ir(:y, 1)]}

      assert free_variables(ir) == MapSet.new(x: 0, y: 1)
    end

    test "the same variable used twice" do
      ir = %IR.TupleType{data: [var_ir(:x, 0), var_ir(:x, 0)]}

      assert free_variables(ir) == MapSet.new(x: 0)
    end

    test "no variables" do
      assert free_variables(%IR.AtomType{value: :x}) == MapSet.new()
    end

    test "placeholder" do
      ir = fun_ir([%IR.MatchPlaceholder{}], [%IR.AtomType{value: :ok}])

      assert free_variables(ir) == MapSet.new()
    end

    test "function params and guards" do
      # fn x when x == y -> {x, z} end
      guard = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :==,
        args: [var_ir(:x, 2), var_ir(:y, 0)]
      }

      ir =
        fun_ir(
          [var_ir(:x, 2)],
          [%IR.TupleType{data: [var_ir(:x, 2), var_ir(:z, 1)]}],
          [guard]
        )

      assert free_variables(ir) == MapSet.new(y: 0, z: 1)
    end

    test "nested function" do
      # fn x -> fn y -> {x, y, z} end end
      inner_ir =
        fun_ir(
          [var_ir(:y, 2)],
          [%IR.TupleType{data: [var_ir(:x, 1), var_ir(:y, 2), var_ir(:z, 0)]}]
        )

      ir = fun_ir([var_ir(:x, 1)], [inner_ir])

      assert free_variables(inner_ir) == MapSet.new(x: 1, z: 0)
      assert free_variables(ir) == MapSet.new(z: 0)
    end

    test "capture param used next to another capture that binds it" do
      # {&1, &my_fun(&1)}, where the first &1 belongs to a capture around the code
      ir = %IR.TupleType{
        data: [
          var_ir(:"$1", nil),
          fun_ir([var_ir(:"$1", nil)], [
            %IR.LocalFunctionCall{function: :my_fun, args: [var_ir(:"$1", nil)]}
          ])
        ]
      }

      assert free_variables(ir) == MapSet.new("$1": nil)
    end

    test "match operator, with the variable bound to another version" do
      # x = x + 1
      # x
      ir =
        block_ir([
          %IR.MatchOperator{left: var_ir(:x, 1), right: var_ir(:x, 0)},
          var_ir(:x, 1)
        ])

      assert free_variables(ir) == MapSet.new(x: 0)
    end

    test "match operator inside a pattern" do
      # fn {a, b} = c -> {a, b, c} end
      param = %IR.MatchOperator{
        left: %IR.TupleType{data: [var_ir(:a, 0), var_ir(:b, 1)]},
        right: var_ir(:c, 2)
      }

      ir =
        fun_ir([param], [%IR.TupleType{data: [var_ir(:a, 0), var_ir(:b, 1), var_ir(:c, 2)]}])

      assert free_variables(ir) == MapSet.new()
    end

    test "cons operator in a pattern" do
      ir = %IR.MatchOperator{
        left: %IR.ConsOperator{head: var_ir(:h, 1), tail: var_ir(:t, 2)},
        right: var_ir(:x, 0)
      }

      assert free_variables(ir) == MapSet.new(x: 0)
    end

    test "pin operator" do
      # {^x, y} = z
      ir = %IR.MatchOperator{
        left: %IR.TupleType{data: [%IR.PinOperator{variable: var_ir(:x, 0)}, var_ir(:y, 2)]},
        right: var_ir(:z, 1)
      }

      assert free_variables(ir) == MapSet.new(x: 0, z: 1)
    end

    test "map key and value in a pattern" do
      # %{^x => y} = z
      ir = %IR.MatchOperator{
        left: %IR.MapType{data: [{%IR.PinOperator{variable: var_ir(:x, 0)}, var_ir(:y, 2)}]},
        right: var_ir(:z, 1)
      }

      assert free_variables(ir) == MapSet.new(x: 0, z: 1)
    end

    test "bitstring segment size in a pattern" do
      # <<a::size(n), b::size(a)>> = x
      pattern = %IR.BitstringType{
        segments: [
          %IR.BitstringSegment{
            value: var_ir(:a, 2),
            modifiers: [type: :integer, size: var_ir(:n, 0)]
          },
          %IR.BitstringSegment{
            value: var_ir(:b, 3),
            modifiers: [type: :integer, size: var_ir(:a, 2)]
          }
        ]
      }

      ir = %IR.MatchOperator{left: pattern, right: var_ir(:x, 1)}

      assert free_variables(ir) == MapSet.new(n: 0, x: 1)
    end

    test "case clause" do
      # case x do
      #   y -> {y, z}
      # end
      ir = %IR.Case{
        condition: var_ir(:x, 0),
        clauses: [
          %IR.Clause{
            match: var_ir(:y, 2),
            guards: [],
            body: block_ir([%IR.TupleType{data: [var_ir(:y, 2), var_ir(:z, 1)]}])
          }
        ]
      }

      assert free_variables(ir) == MapSet.new(x: 0, z: 1)
    end

    test "comprehension" do
      # for a <- x, <<b <- y>>, reduce: z do
      #   c -> {a, b, c, d}
      # end
      ir = %IR.Comprehension{
        qualifiers: [
          %IR.Clause{match: var_ir(:a, 4), guards: [], body: var_ir(:x, 0)},
          %IR.ComprehensionBitstringGenerator{
            match: %IR.BitstringType{
              segments: [%IR.BitstringSegment{value: var_ir(:b, 5), modifiers: [type: :integer]}]
            },
            body: var_ir(:y, 1)
          }
        ],
        collectable: %IR.ListType{data: []},
        unique: %IR.AtomType{value: false},
        mapper: nil,
        reducer: %{
          initial_value: var_ir(:z, 2),
          clauses: [
            %IR.Clause{
              match: var_ir(:c, 6),
              guards: [],
              body:
                block_ir([
                  %IR.TupleType{
                    data: [var_ir(:a, 4), var_ir(:b, 5), var_ir(:c, 6), var_ir(:d, 3)]
                  }
                ])
            }
          ]
        }
      }

      assert free_variables(ir) == MapSet.new(x: 0, y: 1, z: 2, d: 3)
    end

    test "with match clause" do
      # with a <- x, do: {a, y}
      ir = %IR.With{
        clauses: [
          %IR.WithMatchClause{match: var_ir(:a, 2), guards: [], expression: var_ir(:x, 0)}
        ],
        body: block_ir([%IR.TupleType{data: [var_ir(:a, 2), var_ir(:y, 1)]}]),
        else_clauses: []
      }

      assert free_variables(ir) == MapSet.new(x: 0, y: 1)
    end

    test "rescue and catch clauses" do
      # try do
      #   x
      # rescue
      #   e -> {e, y}
      # catch
      #   k, v -> {k, v, z}
      # end
      ir = %IR.Try{
        body: block_ir([var_ir(:x, 0)]),
        rescue_clauses: [
          %IR.TryRescueClause{
            variable: var_ir(:e, 3),
            modules: [],
            body: block_ir([%IR.TupleType{data: [var_ir(:e, 3), var_ir(:y, 1)]}])
          }
        ],
        catch_clauses: [
          %IR.TryCatchClause{
            kind: var_ir(:k, 4),
            value: var_ir(:v, 5),
            guards: [],
            body: block_ir([%IR.TupleType{data: [var_ir(:k, 4), var_ir(:v, 5), var_ir(:z, 2)]}])
          }
        ],
        else_clauses: [],
        after_block: block_ir([])
      }

      assert free_variables(ir) == MapSet.new(x: 0, y: 1, z: 2)
    end

    test "stacktrace of a clause around the code" do
      # fn x -> {x, __STACKTRACE__, __STACKTRACE__} end
      ir =
        fun_ir(
          [var_ir(:x, 0)],
          [%IR.TupleType{data: [var_ir(:x, 0), %IR.Stacktrace{}, %IR.Stacktrace{}]}]
        )

      assert free_variables(ir) == MapSet.new(__STACKTRACE__: nil)
    end

    test "stacktrace of a rescue or catch clause in the code" do
      # try do
      #   :ok
      # rescue
      #   _ -> {fn -> __STACKTRACE__ end, x}
      # end
      #
      # and the same with catch
      body = block_ir([%IR.TupleType{data: [fun_ir([], [%IR.Stacktrace{}]), var_ir(:x, 0)]}])

      clauses = [
        rescue_clauses: %IR.TryRescueClause{variable: nil, modules: [], body: body},
        catch_clauses: %IR.TryCatchClause{
          kind: nil,
          value: %IR.MatchPlaceholder{},
          guards: [],
          body: body
        }
      ]

      for {field, clause} <- clauses do
        try_ir =
          Map.put(
            %IR.Try{
              body: block_ir([%IR.AtomType{value: :ok}]),
              rescue_clauses: [],
              catch_clauses: [],
              else_clauses: [],
              after_block: block_ir([])
            },
            field,
            [clause]
          )

        assert free_variables(try_ir) == MapSet.new(x: 0)

        # The code after the try uses the stacktrace of a clause around it.
        assert free_variables(block_ir([try_ir, %IR.Stacktrace{}])) ==
                 MapSet.new(x: 0, __STACKTRACE__: nil)
      end
    end
  end

  describe "has_call_to?/3" do
    @mfas MapSet.new([{Aaa.Bbb, :my_fun, 1}])
    @module Ccc.Ddd

    test "stops at nested AnonymousFunctionType" do
      ir = %IR.AnonymousFunctionType{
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
                  function: :my_fun,
                  args: [%IR.Variable{name: :y}]
                }
              ]
            }
          }
        ]
      }

      refute has_call_to?(ir, @module, @mfas)
    end

    test "local call in MFAs" do
      mfas = MapSet.new([{Ccc.Ddd, :my_fun, 1}])

      ir = %IR.LocalFunctionCall{
        function: :my_fun,
        args: [%IR.Variable{name: :x}]
      }

      assert has_call_to?(ir, @module, mfas)
    end

    test "local call NOT in MFAs" do
      ir = %IR.LocalFunctionCall{
        function: :other_fun,
        args: [%IR.Variable{name: :x}]
      }

      refute has_call_to?(ir, @module, @mfas)
    end

    test "recurses into local call args" do
      ir = %IR.LocalFunctionCall{
        function: :other_fun,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Aaa.Bbb},
            function: :my_fun,
            args: [%IR.Variable{name: :x}]
          }
        ]
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "remote call in MFAs" do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :my_fun,
        args: [%IR.Variable{name: :x}]
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "remote call NOT in MFAs" do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :other_fun,
        args: [%IR.Variable{name: :x}]
      }

      refute has_call_to?(ir, @module, @mfas)
    end

    test "recurses into remote call args" do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Aaa.Bbb},
        function: :other_fun,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Aaa.Bbb},
            function: :my_fun,
            args: [%IR.Variable{name: :x}]
          }
        ]
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "traverses lists" do
      ir = [
        %IR.AtomType{value: :ok},
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: Aaa.Bbb},
          function: :my_fun,
          args: [%IR.Variable{name: :x}]
        }
      ]

      assert has_call_to?(ir, @module, @mfas)
    end

    test "traverses tuples" do
      ir = {
        %IR.AtomType{value: :ok},
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: Aaa.Bbb},
          function: :my_fun,
          args: [%IR.Variable{name: :x}]
        }
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "traverses structs" do
      ir = %IR.TupleType{
        data: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Aaa.Bbb},
            function: :my_fun,
            args: [%IR.Variable{name: :x}]
          }
        ]
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "traverses plain maps" do
      ir = %{
        initial_value: %IR.AtomType{value: :ok},
        clauses: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Aaa.Bbb},
            function: :my_fun,
            args: [%IR.Variable{name: :x}]
          }
        ]
      }

      assert has_call_to?(ir, @module, @mfas)
    end

    test "literal (catch-all)" do
      refute has_call_to?(%IR.AtomType{value: :expr}, @module, @mfas)
    end

    test "empty list" do
      refute has_call_to?([], @module, @mfas)
    end
  end
end
