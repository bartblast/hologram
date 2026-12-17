defmodule Hologram.Compiler.Bytecode.ServerOnlyDefaultsTest do
  # Not async: the :debug_info compiler option the tests turn on is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode.ServerOnlyDefaults

  import Hologram.Test.BytecodeRunner,
    only: [compile_erlang: 1, compile_erlang: 2, load_beam: 1, run_beam: 3]

  alias Hologram.Auth.RoleGrant
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.ServerOnly

  @type_attributes """
    attribute :count, :integer, default: 4242, server_only: true
    attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true
    attribute :flag, :boolean, default: true, server_only: true
    attribute :label, :string, default: "label-default"
    attribute :note, :string, optional: true, server_only: true
    attribute :ratio, :float, default: 0.0, server_only: true
    attribute :token, :string, default: "token-default", server_only: true
  """

  @defaults %{
    count: 4242,
    expires_on: ~D[2031-02-03],
    flag: true,
    note: nil,
    ratio: 0.0,
    token: "token-default"
  }

  # Returns the beams of the modules the given code defines, by module, purged after the test. Code
  # compiled inside the test run carries no debug info unless asked for. The compiler warns that an
  # implementation of the already consolidated Inspect has no effect.
  defp compile_modules(code, debug_info? \\ true) do
    previous = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, debug_info?)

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

  # The source of an entity type with the attributes in @type_attributes, and the given extra code.
  defp entity_source(type, extra \\ "") do
    """
    defmodule #{inspect(type)} do
      #{extra}
      use Hologram.Entity

    #{@type_attributes}
    end
    """
  end

  # Hides the defaults in each of the beams and runs the calls on the given module's hidden beam, with
  # the other hidden beams loaded. The original beams are loaded back after, since a build hides the
  # defaults with the server's modules loaded: a hidden entity type lists the sentinels as its
  # defaults.
  defp run_hidden(beams, module, calls) do
    hidden = Map.new(beams, fn {beam_module, beam} -> {beam_module, hide(beam)} end)
    others = for {beam_module, beam} <- hidden, beam_module != module, do: beam

    try do
      run_beam(hidden[module], calls, other_modules: others)
    after
      Enum.each(beams, fn {_beam_module, beam} -> load_beam(beam) end)
    end
  end

  defp sentinel(name), do: %ServerOnly{__meta__: %{field: name}}

  # Whether the functions of the given beam, other than __info__/1 and module_info/0,1, spell the
  # given text.
  defp spells?(beam, text) do
    beam
    |> BeamFile.read()
    |> Map.fetch!(:functions)
    |> Enum.reject(&(&1.name in [:__info__, :module_info]))
    |> inspect(limit: :infinity, printable_limit: :infinity)
    |> String.contains?(text)
  end

  # A module with the given last segment, under a random one, or the given one so that names sort by
  # their last segment.
  defp unique_module(name, base \\ random_module()) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    Module.concat(base, name)
  end

  # The struct of the given entity type as the browser has it, with every server-only attribute
  # holding the sentinel. Built before the hidden beam replaces the loaded type.
  defp browser_struct(type), do: Entity.strip_server_only(type.__struct__())

  # Inspect implementations return the doc with the options since Elixir 1.20.
  defp format({doc, %Inspect.Opts{}}), do: format(doc)

  defp format(doc) do
    doc
    |> Inspect.Algebra.format(:infinity)
    |> IO.iodata_to_binary()
  end

  # The given beam with the compile options in its debug info replaced.
  defp with_compile_opts(beam, compile_opts) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(beam)

    new_chunks =
      Enum.map(chunks, fn
        {~c"Dbgi", data} ->
          {:debug_info_v1, backend, {:elixir_v1, meta, specs}} = :erlang.binary_to_term(data)
          new_meta = %{meta | compile_opts: compile_opts}

          {~c"Dbgi",
           :erlang.term_to_binary({:debug_info_v1, backend, {:elixir_v1, new_meta, specs}})}

        chunk ->
          chunk
      end)

    {:ok, new_beam} = :beam_lib.build_module(new_chunks)
    new_beam
  end

  describe "hide/1" do
    test "puts the sentinel in each server-only attribute of an entity type's own struct" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))
      blank = browser_struct(type)

      assert run_hidden(beams, type, [
               {:__struct__, []},
               {:__struct__, [[label: "x"]]},
               {:__struct__, [[token: "set"]]}
             ]) == [
               {:ok, blank},
               {:ok, %{blank | label: "x"}},
               {:ok, %{blank | token: "set"}}
             ]

      for name <- Map.keys(@defaults), do: assert(Map.fetch!(blank, name) == sentinel(name))
    end

    test "puts the sentinel as the default of each server-only attribute in __info__(:struct)" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))

      assert [{:ok, fields}] = run_hidden(beams, type, [{:__info__, [:struct]}])

      defaults = Map.new(fields, &{&1.field, Map.get(&1, :default, :none)})

      assert defaults.label in ["label-default", :none]

      for name <- Map.keys(@defaults),
          defaults[name] != :none,
          do: assert(defaults[name] == sentinel(name))
    end

    test "puts the sentinel as the default of each server-only attribute in __attributes__/0" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))

      # Built before the hidden beam replaces the loaded type.
      expected =
        Enum.map(type.__attributes__(), fn {name, attr_type, opts} ->
          if opts[:server_only] == true and Keyword.has_key?(opts, :default) do
            {name, attr_type, Keyword.put(opts, :default, sentinel(name))}
          else
            {name, attr_type, opts}
          end
        end)

      assert [{:ok, attributes}] = run_hidden(beams, type, [{:__attributes__, []}])
      assert attributes == expected

      attributes_by_name = Map.new(attributes, fn {name, _type, opts} -> {name, opts} end)

      assert attributes_by_name.label[:default] == "label-default"
      refute Keyword.has_key?(attributes_by_name.note, :default)
      assert attributes_by_name.token[:default] == sentinel(:token)
      refute spells?(hide(beams[type]), "token-default")
    end

    test "hides the defaults of an entity type with an Erlang name" do
      type = random_atom()
      user = unique_module("User")

      code = """
      #{entity_source(type, "@derive {Inspect, optional: [:token]}")}

      defmodule #{inspect(user)} do
        @blank %#{inspect(type)}{}
        def lit, do: %#{inspect(type)}{}
        def whole(@blank), do: :whole
        def whole(_other), do: :other
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)
      server = type.__struct__()
      impl = Module.safe_concat(Inspect, type)

      assert run_hidden(beams, user, [{:lit, []}, {:whole, [blank]}, {:whole, [server]}]) == [
               {:ok, blank},
               {:ok, :whole},
               {:ok, :other}
             ]

      assert run_hidden(beams, type, [{:__struct__, []}]) == [{:ok, blank}]

      refute spells?(hide(beams[impl]), "token-default")
      assert list_hidden(beams[user]) == [{type, @defaults}]
    end

    test "hides the defaults a derived Inspect implementation compares the fields with" do
      for optional <- [[:count, :expires_on, :flag, :label, :note, :ratio, :token], :all] do
        type = unique_module("Type")
        code = entity_source(type, "@derive {Inspect, optional: #{inspect(optional)}}")
        beams = compile_modules(code)
        impl = Module.safe_concat(Inspect, type)
        blank = browser_struct(type)
        server = type.__struct__()

        hidden = hide(beams[impl])

        for text <- ["token-default", "4242", "2031"], do: refute(spells?(hidden, text))
        assert spells?(hidden, "label-default")

        [{:ok, blank_doc}, {:ok, server_doc}] =
          run_beam(
            hidden,
            [{:inspect, [blank, %Inspect.Opts{}]}, {:inspect, [server, %Inspect.Opts{}]}],
            other_modules: [hide(beams[type])]
          )

        for name <- Map.keys(@defaults), do: refute(format(blank_doc) =~ "#{name}:")
        assert format(server_doc) =~ ~s(token: "token-default")
      end
    end

    test "hides the defaults a hand-written Inspect implementation looks up like a derived one" do
      type = unique_module("Type")

      code = """
      #{entity_source(type)}

      defimpl Inspect, for: #{inspect(type)} do
        def inspect(value, _opts) do
          field = :token

          case %{token: "token-default"} do
            %{^field => default} -> Map.fetch!(value, field) == default
            _other -> false
          end
        end
      end
      """

      beams = compile_modules(code)
      impl = Module.safe_concat(Inspect, type)
      blank = browser_struct(type)
      server = type.__struct__()

      assert run_beam(hide(beams[impl]), [{:inspect, [blank, []]}, {:inspect, [server, []]}], []) ==
               [{:ok, true}, {:ok, false}]
    end

    test "keeps a hand-written Inspect implementation and the derived one of a plain struct" do
      type = unique_module("Type")
      plain = unique_module("Plain")

      code = """
      #{entity_source(type)}

      defimpl Inspect, for: #{inspect(type)} do
        def inspect(value, _opts), do: value.token
      end

      defmodule #{inspect(plain)} do
        @derive {Inspect, optional: [:token]}
        defstruct token: "token-default"
      end
      """

      beams = compile_modules(code)

      for impl <- [Module.safe_concat(Inspect, type), Module.safe_concat(Inspect, plain)] do
        assert hide(beams[impl]) == beams[impl]
      end
    end

    test "hides the defaults in struct literals" do
      type = unique_module("Type")
      enforced = unique_module("Enforced")
      user = unique_module("User")

      code = """
      #{entity_source(type)}

      defmodule #{inspect(enforced)} do
        use Hologram.Entity
        @enforce_keys [:secret, :name]
        attribute :name, :string
        attribute :secret, :string, default: "token-default", server_only: true
      end

      defmodule #{inspect(user)} do
        @blank %#{inspect(type)}{}
        def lit, do: %#{inspect(type)}{}
        def attr, do: @blank
        def set(x), do: %#{inspect(type)}{label: x}
        def set_token(x), do: %#{inspect(type)}{token: x}
        def other_token, do: %#{inspect(type)}{token: "other"}
        def same_token, do: %#{inspect(type)}{label: "q", token: "token-default"}
        def nested(x), do: {x, [%#{inspect(type)}{}, 1]}
        def in_fun, do: Enum.map([1], fn _x -> %#{inspect(type)}{} end)
        def guard(x) when x == @blank, do: :blank
        def guard(_x), do: :other
        def missing_keys, do: %{__struct__: #{inspect(type)}, token: "token-default"}
        def extra_keys(x), do: %{__struct__: #{inspect(type)}, token: "token-default", z: x}
        def enforced(x), do: %#{inspect(enforced)}{secret: "token-default", name: x}
        def negative_zero, do: %#{inspect(type)}{ratio: -0.0}
        def zero, do: %#{inspect(type)}{ratio: 0.0}
        def date, do: %#{inspect(type)}{expires_on: ~D[2031-02-03]}
        def folded(x) do
          value = %#{inspect(type)}{label: x}
          value.token
        end
        def read_lit, do: %#{inspect(type)}{}.token
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)
      server = type.__struct__()
      enforced_blank = browser_struct(enforced)

      assert run_hidden(beams, user, [
               {:lit, []},
               {:attr, []},
               {:set, ["x"]},
               {:set_token, ["x"]},
               {:other_token, []},
               {:same_token, []},
               {:nested, ["x"]},
               {:in_fun, []},
               {:guard, [blank]},
               {:guard, [server]},
               {:missing_keys, []},
               {:extra_keys, ["x"]},
               {:enforced, ["x"]},
               {:negative_zero, []},
               {:zero, []},
               {:date, []},
               {:folded, ["x"]},
               {:read_lit, []}
             ]) == [
               {:ok, blank},
               {:ok, blank},
               {:ok, %{blank | label: "x"}},
               {:ok, %{blank | token: "x"}},
               {:ok, %{blank | token: "other"}},
               {:ok, %{blank | label: "q"}},
               {:ok, {"x", [blank, 1]}},
               {:ok, [blank]},
               {:ok, :blank},
               {:ok, :other},
               {:ok, %{__struct__: type, token: sentinel(:token)}},
               {:ok, %{__struct__: type, token: sentinel(:token), z: "x"}},
               {:ok, %{enforced_blank | name: "x"}},
               {:ok, %{blank | ratio: -0.0}},
               {:ok, blank},
               {:ok, blank},
               {:ok, sentinel(:token)},
               {:ok, sentinel(:token)}
             ]

      refute spells?(hide(beams[user]), "token-default")
    end

    test "hides the defaults in a pattern of the whole struct, not in one of some fields" do
      type = unique_module("Type")
      user = unique_module("User")

      code = """
      #{entity_source(type)}

      defmodule #{inspect(user)} do
        @blank %#{inspect(type)}{}
        def param(@blank), do: :whole
        def param(_x), do: :other
        def in_case(x) do
          case x do
            @blank -> :whole
            _other -> :other
          end
        end
        def match(x) do
          {1, @blank} = x
          :whole
        end
        def nested({1, [@blank | _rest]}), do: :whole
        def nested(_x), do: :other
        def partial(%#{inspect(type)}{token: "token-default"}), do: :partial
        def partial(_x), do: :other
        def both(x) do
          case x do
            @blank -> :whole
            %#{inspect(type)}{token: "token-default"} -> :partial
            _other -> :other
          end
        end
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)
      server = type.__struct__()
      other = %{blank | token: "other"}

      calls =
        for value <- [blank, server, other] do
          [
            {:param, [value]},
            {:in_case, [value]},
            {:nested, [{1, [value, 2]}]},
            {:partial, [value]},
            {:both, [value]}
          ]
        end

      assert run_hidden(beams, user, List.flatten(calls)) == [
               {:ok, :whole},
               {:ok, :whole},
               {:ok, :whole},
               {:ok, :other},
               {:ok, :whole},
               {:ok, :other},
               {:ok, :other},
               {:ok, :other},
               {:ok, :partial},
               {:ok, :partial},
               {:ok, :other},
               {:ok, :other},
               {:ok, :other},
               {:ok, :other},
               {:ok, :other}
             ]

      assert [{:ok, :whole}, {:error, :error, {:badmatch, {1, ^server}}}] =
               run_hidden(beams, user, [{:match, [{1, blank}]}, {:match, [{1, server}]}])
    end

    test "keeps struct updates and the values the code compares a field with" do
      type = unique_module("Type")
      user = unique_module("User")

      code = """
      #{entity_source(type)}

      defmodule #{inspect(user)} do
        def update(x), do: %#{inspect(type)}{x | token: "token-default"}
        def guard(x) when x.token == "token-default", do: :default
        def guard(_x), do: :other
        def compare(x), do: x.token == "token-default"
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)
      server = type.__struct__()

      assert run_hidden(beams, user, [
               {:update, [blank]},
               {:guard, [server]},
               {:guard, [blank]},
               {:compare, [server]}
             ]) == [
               {:ok, %{blank | token: "token-default"}},
               {:ok, :default},
               {:ok, :other},
               {:ok, true}
             ]
    end

    test "returns the same binary for a module with nothing to hide" do
      plain = unique_module("Plain")
      public = unique_module("Public")
      user = unique_module("User")

      code = """
      defmodule #{inspect(plain)} do
        defstruct token: "token-default"
      end

      defmodule #{inspect(public)} do
        use Hologram.Entity
        attribute :name, :string, default: "name-default"
      end

      defmodule #{inspect(user)} do
        @blank %#{inspect(plain)}{}
        def lit, do: {%#{inspect(plain)}{}, %#{inspect(public)}{}}
        def whole(@blank), do: :whole
      end
      """

      beams = compile_modules(code)

      for module <- [plain, public, user], do: assert(hide(beams[module]) == beams[module])
    end

    test "skips the values of persisted module attributes" do
      type = unique_module("Type")
      user = unique_module("User")

      code = """
      #{entity_source(type)}

      defmodule #{inspect(user)} do
        Module.register_attribute(__MODULE__, :improper, persist: true)
        @improper [1 | 2]
        def lit, do: %#{inspect(type)}{}
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)

      assert run_hidden(beams, user, [{:lit, []}]) == [{:ok, blank}]
      assert list_hidden(beams[user]) == [{type, @defaults}]
    end

    test "returns a rewritten BEAM as it is" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))
      hidden = hide(beams[type])

      assert hidden != beams[type]
      assert hide(hidden) == hidden
      assert list_hidden(hidden) == []
    end

    test "returns the same binary for an Erlang module" do
      binary =
        compile_erlang("""
        -module(server_only_defaults_test_erlang).
        -export([lit/0]).
        lit() -> \#{'__struct__' => 'Elixir.Hologram.Auth.RoleGrant', token => <<"x">>}.
        """)

      assert hide(binary) == binary
    end

    test "returns the same binary for an Erlang module that exports __info__/1" do
      binary =
        compile_erlang(
          """
          -module(server_only_defaults_test_erlang_info).
          -export(['__info__'/1, lit/0]).
          '__info__'(_Key) -> [].
          lit() -> \#{'__struct__' => 'Elixir.Hologram.Auth.RoleGrant', token => <<"x">>}.
          """,
          [:debug_info]
        )

      assert hide(binary) == binary
      assert list_hidden(binary) == []
    end

    test "keeps the grant type and its literals without reading the data model" do
      user = unique_module("User")

      code = """
      defmodule #{inspect(user)} do
        def lit, do: %#{inspect(RoleGrant)}{}
      end
      """

      beams = compile_modules(code)
      {:module, RoleGrant} = Code.ensure_loaded(RoleGrant)
      {_module, grant_beam, _path} = :code.get_object_code(RoleGrant)

      on_exit(&Model.release/0)

      # A read of the data model under a hold refuses.
      Model.hold()

      assert hide(beams[user]) == beams[user]
      assert hide(grant_beam) == grant_beam
    end

    test "raises for an Elixir module without debug info" do
      user = unique_module("User")
      beams = compile_modules("defmodule #{inspect(user)} do\nend", false)

      assert_raise Hologram.CompileError, ~r/#{inspect(user)} has no debug info/, fn ->
        hide(beams[user])
      end
    end

    test "raises when the rewritten forms fail to compile" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))

      broken =
        with_compile_opts(beams[type], [{:parse_transform, :server_only_defaults_test_missing}])

      assert_raise Hologram.CompileError, ~r/can't compile #{inspect(type)}/, fn ->
        hide(broken)
      end
    end

    test "keeps a module's @compile options working" do
      type = unique_module("Type")
      user = unique_module("User")

      code = """
      #{entity_source(type)}

      defmodule #{inspect(user)} do
        @compile {:inline, build: 1}
        def lit(x), do: build(x)
        defp build(x), do: %#{inspect(type)}{label: x}
      end
      """

      beams = compile_modules(code)
      blank = browser_struct(type)

      assert run_hidden(beams, user, [{:lit, ["x"]}]) == [{:ok, %{blank | label: "x"}}]
    end
  end

  describe "list_hidden/1" do
    test "lists the entity types the module's literals and patterns name, sorted" do
      base = random_module()
      type_a = unique_module("A", base)
      type_b = unique_module("B", base)
      no_server_only = unique_module("C", base)
      literal_user = unique_module("LiteralUser")
      pattern_user = unique_module("PatternUser")

      code = """
      #{entity_source(type_a)}

      defmodule #{inspect(type_b)} do
        use Hologram.Entity
        attribute :secret, :string, server_only: true
      end

      defmodule #{inspect(no_server_only)} do
        use Hologram.Entity
        attribute :name, :string, default: "x"
      end

      defmodule #{inspect(literal_user)} do
        def lit, do: {%#{inspect(type_b)}{}, %#{inspect(no_server_only)}{}, %#{inspect(type_a)}{}}
      end

      defmodule #{inspect(pattern_user)} do
        def partial(%#{inspect(type_a)}{token: t}), do: t
      end
      """

      beams = compile_modules(code)

      assert list_hidden(beams[literal_user]) == [{type_a, @defaults}, {type_b, %{secret: nil}}]
      assert list_hidden(beams[pattern_user]) == [{type_a, @defaults}]
    end

    test "lists the type of a derived Inspect implementation and an entity type's own type" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type, "@derive {Inspect, optional: [:token]}"))

      assert list_hidden(beams[Module.safe_concat(Inspect, type)]) == [{type, @defaults}]
      assert list_hidden(beams[type]) == [{type, @defaults}]
    end

    test "returns [] for an Erlang module" do
      binary =
        compile_erlang("""
        -module(server_only_defaults_test_erlang_list).
        -export([f/0]).
        f() -> 1.
        """)

      assert list_hidden(binary) == []
    end
  end
end
