defmodule Hologram.Conformance.Elixir.TypespecTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"compiles an Erlang file (#3298) and loads the code (#3297), which the client can't do " <>
       "yet", [:"test erlang module"]},
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test Code.Typespec documented types and their AST",
       :"test Code.Typespec non-variables are given as arguments",
       :"test Code.Typespec spec_to_quoted",
       :"test Code.Typespec spec_to_quoted with maps with __struct__ key",
       :"test Code.Typespec type_to_quoted",
       :"test Kernel.Typespec definitions @callback",
       :"test Kernel.Typespec definitions @opaque",
       :"test Kernel.Typespec definitions @spec",
       :"test Kernel.Typespec definitions @spec with guards",
       :"test Kernel.Typespec definitions @spec with vars matching built-ins",
       :"test Kernel.Typespec definitions @spec, @callback, and @macrocallback as module attributes",
       :"test Kernel.Typespec definitions @type unquote fragment",
       :"test Kernel.Typespec definitions @type when overriding Elixir built-in",
       :"test Kernel.Typespec definitions @type when overriding Erlang built-in",
       :"test Kernel.Typespec definitions @type with a binary",
       :"test Kernel.Typespec definitions @type with a fun",
       :"test Kernel.Typespec definitions @type with a fun with any arity and return type",
       :"test Kernel.Typespec definitions @type with a fun with multiple arguments and return type",
       :"test Kernel.Typespec definitions @type with a fun with no arguments and return type",
       :"test Kernel.Typespec definitions @type with a keyword map",
       :"test Kernel.Typespec definitions @type with a large struct",
       :"test Kernel.Typespec definitions @type with a map",
       :"test Kernel.Typespec definitions @type with a range op",
       :"test Kernel.Typespec definitions @type with a record which declares the name as the type `atom` rather than an atom literal",
       :"test Kernel.Typespec definitions @type with a record with undefined field",
       :"test Kernel.Typespec definitions @type with a remote type",
       :"test Kernel.Typespec definitions @type with a reserved signature",
       :"test Kernel.Typespec definitions @type with a single type",
       :"test Kernel.Typespec definitions @type with a struct",
       :"test Kernel.Typespec definitions @type with a struct with undefined field",
       :"test Kernel.Typespec definitions @type with a tuple",
       :"test Kernel.Typespec definitions @type with a union",
       :"test Kernel.Typespec definitions @type with an atom/alias",
       :"test Kernel.Typespec definitions @type with an exception struct",
       :"test Kernel.Typespec definitions @type with an integer",
       :"test Kernel.Typespec definitions @type with an invalid map notation",
       :"test Kernel.Typespec definitions @type with annotations",
       :"test Kernel.Typespec definitions @type with invalid binary spec",
       :"test Kernel.Typespec definitions @type with invalid range",
       :"test Kernel.Typespec definitions @type with keywords",
       :"test Kernel.Typespec definitions @type with list shortcuts",
       :"test Kernel.Typespec definitions @type with macro in alias",
       :"test Kernel.Typespec definitions @type with module attributes",
       :"test Kernel.Typespec definitions @type with named record",
       :"test Kernel.Typespec definitions @type with parameters",
       :"test Kernel.Typespec definitions @type with private record",
       :"test Kernel.Typespec definitions @type with public record",
       :"test Kernel.Typespec definitions @type with struct does not @enforce_keys",
       :"test Kernel.Typespec definitions @type with undefined record",
       :"test Kernel.Typespec definitions @type with undefined struct",
       :"test Kernel.Typespec definitions @type, @opaque, and @typep as module attributes",
       :"test Kernel.Typespec definitions block handling",
       :"test Kernel.Typespec definitions defines_type?",
       :"test Kernel.Typespec definitions invalid remote @type with module attribute that does not evaluate to a module",
       :"test Kernel.Typespec definitions spec_to_callback/2",
       :"test Kernel.Typespec definitions typespec declarations return :ok",
       :"test Kernel.Typespec errors @spec shows readable error message when return type is missing",
       :"test Kernel.Typespec errors behaviour_info/1 explicitly defined alongside @callback/@macrocallback",
       :"test Kernel.Typespec errors default is not supported",
       :"test Kernel.Typespec errors invalid function specification",
       :"test Kernel.Typespec errors invalid optional callback",
       :"test Kernel.Typespec errors invalid type specification",
       :"test Kernel.Typespec errors redefined type",
       :"test Kernel.Typespec errors repeated optional callback",
       :"test Kernel.Typespec errors spec for undefined function",
       :"test Kernel.Typespec errors spec variable used only once (singleton type variable)",
       :"test Kernel.Typespec errors spec with ... outside of fn and lists",
       :"test Kernel.Typespec errors type variable named _",
       :"test Kernel.Typespec errors type variable starting with underscore",
       :"test Kernel.Typespec errors type variable unused (singleton type variable)",
       :"test Kernel.Typespec errors undefined type",
       :"test Kernel.Typespec errors unexpected expression in typespec",
       :"test Kernel.Typespec errors unknown optional callback"
     ]}
  ]

  @failing_before_1_20 [
    {"defines a module, which the client can't do yet (#3287)",
     [:"test Kernel.Typespec definitions @type can be named record"]}
  ]

  @failing_from_1_20 [
    {"defines a module, which the client can't do yet (#3287)",
     [:"test Kernel.Typespec definitions @type named record/0 warns"]}
  ]

  test "typespec_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "typespec_test"}, tmp_dir,
      failing:
        @failing ++
          before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_from_1_20)
    )
  end
end
