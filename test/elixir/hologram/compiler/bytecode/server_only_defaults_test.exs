defmodule Hologram.Compiler.Bytecode.ServerOnlyDefaultsTest do
  # Not async: the :debug_info compiler option the tests turn on is global.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.Bytecode.ServerOnlyDefaults

  import Hologram.Test.BytecodeRunner,
    only: [
      compile_erlang: 1,
      compile_erlang: 2,
      load_beam: 1,
      run_beam: 3,
      run_js: 4
    ]

  require Hologram.NativeRecord

  alias Hologram.Auth.RoleGrant
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.ServerOnly
  alias Hologram.NativeRecord
  alias Hologram.Test.PolicyValues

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

  # The beams by module of the code PolicyValues gives, and the entity type or the policy module.
  defp compile_policy_values({code, module}) do
    {compile_modules(code), Module.safe_concat([module])}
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
    |> spells_any_text?([text])
  end

  # Whether the given term, printed in full, has any of the given texts in it. A text has to be a
  # whole word, since the random module names and the hashes in make_fun3 instructions can hold the
  # digits of one.
  defp spells_any_text?(term, texts) do
    pattern = Enum.map_join(texts, "|", &Regex.escape/1)

    term
    |> inspect(limit: :infinity, printable_limit: :infinity)
    |> String.match?(~r/\b(?:#{pattern})\b/)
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

  # The modules the compiled test modules call. Kernel.struct/2 calls functions of :lists with no
  # port.
  @client_deps [:lists, Access, Date, Enum, Kernel, Keyword, List, Map]

  @run_source """
  -module(server_only_defaults_test_run).
  -export([run/3]).
  run(M, F, A) -> apply(M, F, A).
  """

  # The texts of the defaults in @type_attributes that a function's code can spell.
  @default_texts ["token-default", "4242", "2031"]

  # Hides the defaults in each of the beams and runs each {module, function, args} call under node on
  # the JS of the hidden beams, with the extra JS run after the modules' JS. Nothing is loaded into the
  # VM, so the server's entity types stay loaded for the hiding of later modules.
  defp run_hidden_js(beams, calls, tmp_dir, extra_js \\ "") do
    run_calls = Enum.map(calls, fn {module, name, args} -> {:run, [module, name, args]} end)
    hidden = for {_module, beam} <- beams, do: hide(beam)

    deps =
      for module <- @client_deps do
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end

    # The hand port of Kernel.inspect/1,2 runs, as in a build.
    @run_source
    |> compile_erlang()
    |> run_js(run_calls, tmp_dir,
      other_modules: deps ++ hidden,
      ported: [{Kernel, :inspect, 1}, {Kernel, :inspect, 2}],
      setup_js: extra_js
    )
  end

  # Runs the calls with run_hidden_js/4 and returns the {call, expected value, result} of each one
  # that didn't return its expected value.
  defp mismatches(beams, expected_by_call, tmp_dir) do
    {calls, _expected} = Enum.unzip(expected_by_call)

    for {{call, value}, result} <-
          Enum.zip(expected_by_call, run_hidden_js(beams, calls, tmp_dir)),
        result != {:ok, value},
        do: {call, value, result}
  end

  # JS that defines the given Elixir function to return the given JS expression, which can read
  # the args as a0, a1 and so on.
  defp stub_js(module, name, arity, body_js) do
    params_js = Enum.map_join(0..(arity - 1)//1, ", ", &"a#{&1}")

    "Interpreter.defineManuallyPortedFunction(#{Jason.encode!(inspect(module))}, " <>
      "#{Jason.encode!("#{name}/#{arity}")}, \"public\", (#{params_js}) => #{body_js});"
  end

  # The names and arities of the functions of the given beam that spell any of the given texts once
  # its defaults are hidden.
  defp spelling_functions(beam, texts) do
    hidden_beam_file =
      beam
      |> hide()
      |> BeamFile.read()

    functions =
      for function <- hidden_beam_file.functions,
          function.name not in [:__info__, :module_info],
          spells_any_text?(function.body, texts),
          uniq: true,
          do: {function.name, function.arity}

    Enum.sort(functions)
  end

  # The source of a module whose functions build, update, match and compare the given entity type's
  # structs. The enforced type has an enforced server-only attribute :secret and an attribute :name.
  defp user_source(user, type, enforced) do
    """
    defmodule #{inspect(user)} do
      @blank %#{inspect(type)}{}
      @computed Map.from_struct(%#{inspect(type)}{})

      def lit, do: %#{inspect(type)}{}
      def attr, do: @blank
      def set(x), do: %#{inspect(type)}{label: x}
      def set_token(x), do: %#{inspect(type)}{token: x}
      def same_token, do: %#{inspect(type)}{label: "q", token: "token-default"}
      def date, do: %#{inspect(type)}{expires_on: ~D[2031-02-03]}
      def negative_zero, do: %#{inspect(type)}{ratio: -0.0}
      def nested(x), do: {x, [%#{inspect(type)}{}, 1]}
      def in_fun, do: Enum.map([1], fn _x -> %#{inspect(type)}{} end)
      def two(x, y), do: [%#{inspect(type)}{label: x}, %#{inspect(type)}{label: y, token: x}]
      def folded(x) do
        value = %#{inspect(type)}{label: x}
        value.token
      end
      def read_lit, do: %#{inspect(type)}{}.token
      def put_lit(x), do: Map.put(%#{inspect(type)}{}, :label, x)
      def struct_new(x), do: struct(#{inspect(type)}, label: x)
      def missing_keys, do: %{__struct__: #{inspect(type)}, token: "token-default"}
      def extra_keys(x), do: %{__struct__: #{inspect(type)}, token: "token-default", z: x}
      def enforced(x), do: %#{inspect(enforced)}{secret: "token-default", name: x}
      def computed, do: @computed
      def update(x), do: %#{inspect(type)}{x | token: "token-default"}
      def update_lit(x), do: %{%#{inspect(type)}{} | label: x}
      def param(@blank), do: :whole
      def param(_x), do: :other
      def in_case(x) do
        case x do
          @blank -> :whole
          %#{inspect(type)}{token: "token-default"} -> :partial
          %#{inspect(type)}{token: token} -> token
          _other -> :other
        end
      end
      def match(x) do
        {1, @blank} = x
        :whole
      end
      def nested_pattern({1, [@blank | _rest]}), do: :whole
      def nested_pattern(_x), do: :other
      def partial(%#{inspect(type)}{token: "token-default"}), do: :partial
      def partial(_x), do: :other
      def guard(x) when x == @blank, do: :blank
      def guard(_x), do: :other
      def strict_guard(x) when x === @blank, do: :blank
      def strict_guard(_x), do: :other
      def field_guard(x) when x.token == "token-default", do: :default
      def field_guard(_x), do: :other
      def compare(x), do: x.token == "token-default"
      def blank?(x), do: x == @blank
      def in_list(x), do: x in [%#{inspect(type)}{}, nil]
    end
    """
  end

  # The source of an entity type and of a module whose functions hold copies of its attribute list.
  defp copies_source(declared, user) do
    """
    defmodule #{inspect(declared)} do
      use Hologram.Entity

      attribute :code, :string, default: "code-default", max_length: 20, server_only: true
      attribute :kind, :enum, default: :a, server_only: true, values: [:a, :b]
      attribute :label, :string, default: "label-default", max_length: 30, server_only: false
      attribute :note, :string, default: "note-default", max_length: 40
    end

    defmodule #{inspect(user)} do
      @attributes #{inspect(declared)}.__attributes__()
      @opts_by_name Map.new(@attributes, fn {name, _type, opts} -> {name, opts} end)
      @opts_maps_by_name Map.new(@opts_by_name, fn {name, opts} -> {name, Map.new(opts)} end)
      @code @opts_by_name.code
      @capture Keyword.put(@code, :check, &String.valid?/1)

      def bitstring, do: [default: <<1::3>>, max: 1, server_only: true]
      def capture, do: Keyword.keys(@capture)
      def capture_default, do: @capture[:default]
      def consed(x), do: [{:extra, x} | @code]
      def first_false, do: [server_only: false, default: 1, max: 2, server_only: true]
      def first_true, do: [server_only: true, default: 1, max: 2, server_only: false]
      def list, do: @attributes
      def local_capture, do: Keyword.keys(default: 1, max: &local/1, server_only: true)
      def opts_by_name, do: @opts_by_name
      def opts_maps_by_name, do: @opts_maps_by_name
      def tuple_ast_pairs, do: unquote([{:{}, [], [:server_only, true]}, {:{}, [], [:max, 2]}])
      def updated_map, do: %{%{default: 1, max: 2, server_only: true} | server_only: 3}

      def list_head(@attributes), do: :copy
      def list_head(_other), do: :other
      def opts_head(@opts_by_name), do: :copy
      def opts_head(_other), do: :other
      def opts_maps_head(@opts_maps_by_name), do: :copy
      def opts_maps_head(_other), do: :other

      defp local(x), do: x
    end
    """
  end

  # The source of a module whose functions hold options and other code that stay as they are.
  defp kept_source(user) do
    """
    defmodule #{inspect(user)} do
      defstruct [:default, :max, :server_only]

      def anonymous_function, do: Keyword.keys(default: 1, max: fn -> 1 end, server_only: true)
      def comprehension, do: [default: 1, max: for(1 <- [1], do: 1), server_only: true]
      def segment(x), do: [default: <<x::8>>, max: 1, server_only: true]
      def segment_size(x), do: [default: <<1::size(x)>>, max: 1, server_only: true]
      def variable(x), do: [default: 1, max: x, server_only: true]
      def variable_map(x), do: %{default: 1, max: x, server_only: true}
      def variable_tuple(x), do: {:code, :integer, [default: 1, max: x, server_only: true]}

      def stacktrace do
        :erlang.error(:my_error)
      rescue
        ErlangError -> Keyword.keys(default: 1, max: __STACKTRACE__, server_only: true)
      end

      def try_after do
        [default: 1, max: try do 1 after 2 end, server_only: true]
      end

      def with_else do
        [default: 1, max: with(1 <- :erlang.abs(1), do: 1, else: (2 -> 2)), server_only: true]
      end

      def bind([default: default, max: 2, server_only: true]), do: default
      def bind(_other), do: :other
      def pin(x, y) do
        case x do
          [default: ^y, max: 2, server_only: true] -> :match
          _other -> :other
        end
      end
      def skip([default: 1, max: _, server_only: true]), do: :match
      def skip(_other), do: :other

      def fun_params do
        (fn {:server_only, true}, {:max, x} -> x end).({:server_only, true}, {:max, 1})
      end
      def params({:server_only, true}, {:max, 1}), do: :match
      def params(_a, _b), do: :other
      def tuple, do: {{:server_only, true}, {:default, 1}, {:max, 2}}

      def struct_call, do: #{inspect(user)}.__struct__(default: 1, max: 2, server_only: true)
      def struct_literal, do: %__MODULE__{default: 1, max: 2, server_only: true}
      def struct_pattern(%__MODULE__{default: 1, max: 2, server_only: true}), do: :match
      def struct_pattern(_other), do: :other
      def struct_update(x), do: %__MODULE__{x | default: 1, max: 2, server_only: true}
      def update(x), do: %{x | default: 1, max: 2, server_only: true}
    end
    """
  end

  defp enforced_source(enforced) do
    """
    defmodule #{inspect(enforced)} do
      use Hologram.Entity
      @enforce_keys [:secret, :name]
      attribute :name, :string
      attribute :secret, :string, default: "token-default", server_only: true
    end
    """
  end

  describe "hidden_match?/3" do
    @hidden [{Module1, @defaults}, {Module2, %{count: 7}}]

    test "matches equal terms" do
      for term <- [5, nil, "abc", [a: 1], {1, [2 | 3]}, %{a: 1}, sentinel(:count), %ServerOnly{}] do
        assert hidden_match?(term, term, [])
      end
    end

    test "doesn't match terms that differ in a value that isn't hidden" do
      refute hidden_match?(1, 2, @hidden)
      refute hidden_match?(1, 1.0, @hidden)
      refute hidden_match?(0.0, -0.0, @hidden)
      refute hidden_match?([1, 2], [1], @hidden)
      refute hidden_match?([1], [1, 2], @hidden)
      refute hidden_match?({1, 2}, {1, 2, 3}, @hidden)
      refute hidden_match?({1, 2}, [1, 2], @hidden)
      refute hidden_match?(%{a: 1}, %{b: 1}, @hidden)
      refute hidden_match?(%{a: 1}, %{a: 1, b: 2}, @hidden)
      refute hidden_match?(%{1 => :a}, %{1.0 => :a}, @hidden)
    end

    test "matches a struct with the default of a server-only field hidden" do
      original = %{__struct__: Module1, count: 4242, label: "x", note: nil}
      rewritten = %{original | count: sentinel(:count), note: sentinel(:note)}

      assert hidden_match?(original, rewritten, @hidden)
      refute hidden_match?(original, %{rewritten | label: "y"}, @hidden)
    end

    test "matches a field's placeholder with the default any of the types has for it" do
      assert hidden_match?(4242, sentinel(:count), @hidden)
      assert hidden_match?(7, sentinel(:count), @hidden)
      assert hidden_match?(nil, sentinel(:note), @hidden)
      assert hidden_match?(~D[2031-02-03], sentinel(:expires_on), @hidden)
    end

    test "doesn't match a field's placeholder with another value" do
      refute hidden_match?(4243, sentinel(:count), @hidden)
      refute hidden_match?(4242.0, sentinel(:count), @hidden)
      refute hidden_match?(-0.0, sentinel(:ratio), @hidden)
      refute hidden_match?(4242, sentinel(:token), @hidden)
      refute hidden_match?(nil, sentinel(:label), @hidden)
      refute hidden_match?(4242, sentinel(:count), [])
      refute hidden_match?(sentinel(:count), 4242, @hidden)
    end

    test "doesn't match a value that isn't the default in a server-only field" do
      original = %{__struct__: Module1, count: 1}

      refute hidden_match?(original, %{original | count: sentinel(:count)}, @hidden)
    end

    test "matches options hidden in a list and in a map" do
      original = [default: 5, max: 9, server_only: true, values: [1]]
      rewritten = [default: %ServerOnly{}, server_only: true, values: [1]]

      assert hidden_match?(original, rewritten, [])
      assert hidden_match?(Map.new(original), Map.new(rewritten), [])
    end

    test "matches options hidden in an attribute's tuple, which its placeholder names" do
      original = {:code, :string, [default: "a", max_length: 9, server_only: true]}

      assert hidden_match?(
               original,
               {:code, :string, [default: sentinel(:code), server_only: true]},
               []
             )

      refute hidden_match?(
               original,
               {:code, :string, [default: sentinel(:other), server_only: true]},
               []
             )

      refute hidden_match?(
               original,
               {:code, :string, [default: %ServerOnly{}, server_only: true]},
               []
             )
    end

    test "doesn't match options with another value changed" do
      original = [default: 5, max: 9, server_only: true, values: [1]]

      refute hidden_match?(
               original,
               [default: %ServerOnly{}, server_only: true, values: [2]],
               []
             )

      refute hidden_match?(original, [default: %ServerOnly{}, server_only: true], [])
      refute hidden_match?(original, [default: 6, max: 9, server_only: true, values: [1]], [])
    end

    test "doesn't match options without server_only: true" do
      refute hidden_match?([default: 5], [default: %ServerOnly{}], [])
      refute hidden_match?([max: 9, server_only: false], [server_only: false], [])
    end

    test "doesn't match an option's placeholder outside of options" do
      refute hidden_match?(5, %ServerOnly{}, @hidden)
      refute hidden_match?(4242, %ServerOnly{}, @hidden)
    end

    test "matches hidden values nested in other terms" do
      original =
        {:ok, [%{a: {%{__struct__: Module1, count: 4242}, [default: 5, server_only: true]}}, 1]}

      rewritten =
        {:ok,
         [
           %{
             a:
               {%{__struct__: Module1, count: sentinel(:count)},
                [default: %ServerOnly{}, server_only: true]}
           },
           1
         ]}

      assert hidden_match?(original, rewritten, @hidden)
      refute hidden_match?(original, put_elem(rewritten, 0, :error), @hidden)
    end

    test "matches hidden values in an improper list" do
      assert hidden_match?([1, 4242 | 7], [1, sentinel(:count) | sentinel(:count)], @hidden)

      assert hidden_match?(
               [1 | %{default: 5, server_only: true}],
               [1 | %{default: %ServerOnly{}, server_only: true}],
               @hidden
             )

      refute hidden_match?([1, 2 | 3], [1, 2 | 4], @hidden)
      refute hidden_match?([1, 2 | 3], [1, 2], @hidden)
    end

    test "matches policy rules with the values they compare hidden" do
      original = {:read, nil, nil, [code: {:==, "a"}, id: {:actor}], nil, nil}

      hidden = {:read, nil, nil, [code: {:==, %ServerOnly{}}, id: {:actor}], nil, nil}
      changed = {:read, nil, nil, [code: {:!=, %ServerOnly{}}, id: {:actor}], nil, nil}

      assert hidden_match?(original, hidden, [])
      refute hidden_match?(original, changed, [])
    end

    test "matches allow declarations with the values they compare hidden" do
      original = {:allow, :read, [to: :admin, when: [code: {:==, "a"}]]}

      hidden = {:allow, :read, [to: :admin, when: [code: {:==, %ServerOnly{}}]]}
      changed = {:allow, :read, [to: :owner, when: [code: {:==, %ServerOnly{}}]]}

      assert hidden_match?(original, hidden, [])
      refute hidden_match?(original, changed, [])
    end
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

    test "hides the options of each server-only attribute in __attributes__/0" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))

      # Built before the hidden beam replaces the loaded type.
      expected =
        Enum.map(type.__attributes__(), fn {name, attr_type, opts} ->
          visible_opts = if opts[:server_only], do: Keyword.delete(opts, :optional), else: opts

          if opts[:server_only] == true and Keyword.has_key?(opts, :default) do
            {name, attr_type, Keyword.put(visible_opts, :default, sentinel(name))}
          else
            {name, attr_type, visible_opts}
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

    test "hides the options copied to a struct field's default, in __info__(:struct) too" do
      user = unique_module("User")

      code = """
      defmodule #{inspect(user)} do
        @opts [default: "token-default", max: 4242, server_only: true]

        defstruct improper: [@opts | :tail],
                  list: @opts,
                  map: %{default: 1, max: 2, server_only: true},
                  nested: %{opts: {1, [@opts]}},
                  public: [default: 1, max: 2, server_only: false],
                  range: 1..2,
                  tuple: {:token, :string, @opts}
      end
      """

      beams = compile_modules(code)

      hidden_opts = [default: %ServerOnly{}, server_only: true]

      expected = %{
        __struct__: user,
        improper: [hidden_opts | :tail],
        list: hidden_opts,
        map: %{default: %ServerOnly{}, server_only: true},
        nested: %{opts: {1, [hidden_opts]}},
        public: [default: 1, max: 2, server_only: false],
        range: 1..2,
        tuple: {:token, :string, [default: sentinel(:token), server_only: true]}
      }

      assert [{:ok, ^expected}, {:ok, fields}] =
               run_hidden(beams, user, [{:__struct__, []}, {:__info__, [:struct]}])

      assert Enum.any?(fields, &Map.has_key?(&1, :default))

      for %{default: default, field: name} <- fields do
        assert default == Map.fetch!(expected, name)
      end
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

    test "hides the values the rules in __policies__/0 compare with" do
      {beams, declared} =
        "User"
        |> unique_module()
        |> PolicyValues.rules_code()
        |> compile_policy_values()

      secrets = Enum.map(1..18, &"secret-#{&1}") ++ ["7001", "7002", "7003", "7004", "7005"]

      assert run_hidden(beams, declared, [{:__policies__, []}]) == [
               {:ok, PolicyValues.hidden_policies()}
             ]

      # The server runs the module itself.
      assert hd(declared.__policies__()) == {:read, nil, nil, [code: {:==, "secret-1"}], nil, nil}

      for text <- secrets do
        assert spells?(beams[declared], text)
        refute spells?(hide(beams[declared]), text)
      end
    end

    test "hides the values in the copies of an entity type's rules" do
      functions = """
      def body, do: @policies

      def head(@policies), do: 1
      """

      user = unique_module("User")
      {beams, _declared} = compile_policy_values(PolicyValues.rules_code(user, functions))

      assert run_hidden(beams, user, [{:body, []}, {:head, [PolicyValues.hidden_policies()]}]) ==
               [
                 {:ok, PolicyValues.hidden_policies()},
                 {:ok, 1}
               ]
    end

    test "hides the values the rules in __declarations__/0 compare with, and in their copies" do
      user = unique_module("User")
      {beams, declared} = compile_policy_values(PolicyValues.declarations_code(user))
      expected = PolicyValues.hidden_declarations(declared)

      assert run_hidden(beams, declared, [{:__declarations__, []}]) == [{:ok, expected}]

      assert run_hidden(beams, user, [{:body, []}, {:head, [expected]}]) == [
               {:ok, expected},
               {:ok, 1}
             ]

      # The server runs the module itself.
      assert {:allow, :cancel, [when: [{[:parent, :code], {:!=, "secret-4"}}]]} in declared.__declarations__()

      for module <- [declared, user],
          text <- ["secret-1", "secret-2", "secret-3", "secret-4", "7001", "7002"] do
        assert spells?(beams[module], text)
        refute spells?(hide(beams[module]), text)
      end
    end

    test "keeps the tuples that aren't a copied policy rule or allow declaration" do
      user = unique_module("User")

      code = """
      defmodule #{inspect(user)} do
        def allow_condition, do: {:allow, :read, [when: "a"]}

        def allow_name, do: {:deny, :read, [when: [code: {:==, "a"}]]}

        def allow_operation, do: {:allow, :archive, [when: [code: {:==, "a"}]]}

        def allow_pattern({:allow, :read, [when: [code: {:==, code}]]}), do: code

        def allow_skip({:allow, :read, [to: _, when: [code: {:==, "a"}]]}), do: 1

        def allow_variable(code), do: {:allow, :read, [when: [code: {:==, code}, label: {:==, "a"}]]}

        def allow_variable_operation(role), do: {:allow, {:grant_role, role}, [when: [code: {:==, "a"}]]}

        def rule_fields, do: {:read, nil, nil, [code: {:==, "a"}], nil, [:code]}

        def rule_name, do: {:read, nil, nil, [code: {:==, "a"}], "name", nil}

        def rule_operation, do: {:archive, nil, nil, [code: {:==, "a"}], nil, nil}

        def rule_pattern({:read, nil, nil, [code: {:==, code}], nil, nil}), do: code

        def rule_predicates, do: {:read, nil, nil, "a", nil, nil}

        def rule_skip({:read, _, nil, [code: {:==, "a"}], nil, nil}), do: 1

        def rule_variable(code), do: {:read, nil, nil, [code: {:==, code}, label: {:==, "a"}], nil, nil}
      end
      """

      beam = compile_modules(code)[user]

      assert hide(beam) == beam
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

        # Options a macro can give, with no default and no validation option.
        def tuple_ast_pairs, do: unquote([{:{}, [], [:server_only, true]}])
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
      type = unique_module("Type")
      compile_modules(entity_source(type))

      binary =
        compile_erlang(
          """
          -module(server_only_defaults_test_erlang).
          -export([lit/0]).
          lit() -> \#{'__struct__' => '#{type}', token => <<"token-default">>}.
          """,
          [:debug_info]
        )

      assert hide(binary) == binary
      assert list_hidden(binary) == []
    end

    test "returns the same binary for an Erlang module that exports __info__/1" do
      type = unique_module("Type")
      compile_modules(entity_source(type))

      binary =
        compile_erlang(
          """
          -module(server_only_defaults_test_erlang_info).
          -export(['__info__'/1, lit/0]).
          '__info__'(_Key) -> [].
          lit() -> \#{'__struct__' => '#{type}', token => <<"token-default">>}.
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

    test "raises when the binary is an entity type and the loaded module isn't" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))
      compile_modules("defmodule #{inspect(type)} do\n  defstruct [:token]\nend")

      assert_raise UndefinedFunctionError, ~r/#{inspect(type)}\.__attributes__\/0/, fn ->
        hide(beams[type])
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

  describe "hide_attributes/2" do
    # The values of the persisted attribute :value of a module with the given body, as the client gets
    # them, those of all its entries together. The attribute is registered with the given options.
    defp hidden_values(body, register_opts \\ "persist: true") do
      user = unique_module("User")

      code = """
      defmodule #{inspect(user)} do
        Module.register_attribute(__MODULE__, :value, #{register_opts})
        #{body}
      end
      """

      beam = compile_modules(code)[user]
      attributes = BeamFile.read(beam).info.attributes
      hidden = hide_attributes(attributes, beam)

      # The other attributes, like :vsn, stay.
      assert Keyword.delete(hidden, :value) == Keyword.delete(attributes, :value)

      case Keyword.get_values(hidden, :value) do
        [values] -> values
        entries -> Enum.concat(entries)
      end
    end

    test "hides the options in an attribute's tuple, which its placeholder names" do
      assert hidden_values(
               ~s/@value {:code, :string, [default: "secret", max: 1, server_only: true]}/
             ) == [{:code, :string, [default: sentinel(:code), server_only: true]}]
    end

    test "hides bare options" do
      hidden_opts = [default: %ServerOnly{}, server_only: true]

      assert hidden_values(~s/@value [default: "secret", max: 1, server_only: true]/) ==
               hidden_opts

      assert hidden_values(~s/@value %{default: "secret", max: 1, server_only: true}/) ==
               [Map.new(hidden_opts)]

      assert hidden_values(~s/@value {1, [[default: "secret", server_only: true] | :tail]}/) ==
               [{1, [hidden_opts | :tail]}]
    end

    test "hides options accumulated next to other values" do
      body = """
      @value :first
      @value [server_only: true, default: "secret-1"]
      @value {1, 2}
      @value {:code, :string, [server_only: true, default: "secret-2"]}
      @value [server_only: false, default: "public"]
      @value [server_only: true, default: "secret-3"]
      """

      assert hidden_values(body, "accumulate: true, persist: true") == [
               :first,
               {:server_only, true},
               {:default, %ServerOnly{}},
               {1, 2},
               {:code, :string, [server_only: true, default: sentinel(:code)]},
               {:server_only, false},
               {:default, "public"},
               {:server_only, true},
               {:default, %ServerOnly{}}
             ]
    end

    test "hides options accumulated one by one" do
      register_opts = "accumulate: true, persist: true"
      body = ~s/@value {:default, "secret"}\n@value {:max, 1}\n/

      assert hidden_values(body <> "@value {:server_only, true}", register_opts) ==
               [default: %ServerOnly{}, server_only: true]

      assert hidden_values(body <> "@value {:server_only, false}", register_opts) ==
               [default: "secret", max: 1, server_only: false]
    end

    test "takes the newest server_only: of options accumulated one by one, as code does" do
      register_opts = "accumulate: true, persist: true"
      default = ~s/@value {:default, "secret"}/

      assert hidden_values(
               "@value {:server_only, false}\n#{default}\n@value {:server_only, true}",
               register_opts
             ) == [server_only: false, default: %ServerOnly{}, server_only: true]

      assert hidden_values(
               "@value {:server_only, true}\n#{default}\n@value {:server_only, false}",
               register_opts
             ) == [server_only: true, default: "secret", server_only: false]
    end

    test "hides the values of policy rules and allow declarations" do
      user = unique_module("User")

      {beams, _declared} =
        user
        |> PolicyValues.rules_code("""
        Module.register_attribute(__MODULE__, :value, persist: true)
        @value @policies
        """)
        |> compile_policy_values()

      attributes = BeamFile.read(beams[user]).info.attributes

      assert hide_attributes(attributes, beams[user])[:value] == PolicyValues.hidden_policies()

      assert hidden_values(~s/@value {:allow, :read, [when: [code: {:==, "secret"}]]}/) ==
               [{:allow, :read, [when: [code: {:==, %ServerOnly{}}]]}]
    end

    test "hides the defaults in a struct of an entity type, nested or not" do
      type = unique_module("Type")
      compile_modules(entity_source(type))

      struct_code = "%#{inspect(type)}{}"
      browser_struct = browser_struct(type)

      assert hidden_values("@value #{struct_code}") == [browser_struct]

      assert hidden_values("@value [#{struct_code}, 1 | #{struct_code}]") ==
               [browser_struct, 1 | browser_struct]

      assert hidden_values("@value {:a, %{#{struct_code} => [b: #{struct_code}]}}") ==
               [{:a, %{browser_struct => [b: browser_struct]}}]

      assert hidden_values("@value %#{inspect(type)}{label: #{struct_code}}") ==
               [%{browser_struct | label: browser_struct}]
    end

    test "keeps the values of a struct that aren't the default of a server-only attribute" do
      type = unique_module("Type")
      compile_modules(entity_source(type))

      assert hidden_values(
               ~s/@value %#{inspect(type)}{count: 4242.0, label: "token-default", token: "other"}/
             ) == [
               %{browser_struct(type) | count: 4242.0, label: "token-default", token: "other"}
             ]
    end

    test "keeps the structs of a type that isn't an entity type" do
      assert hidden_values("@value ~D[2031-02-03]") == [~D[2031-02-03]]
      assert hidden_values(~s/@value %{__struct__: "token"}/) == [%{__struct__: "token"}]
    end

    if NativeRecord.supported?() do
      test "hides the values in a native record" do
        type = unique_module("Type")
        beams = compile_modules(entity_source(type))
        beam = beams[type]

        record = fn struct, opts ->
          NativeRecord.from_parts(:my_module, :my_record, true, struct: struct, opts: opts)
        end

        clear_record = record.(type.__struct__(), server_only: true, default: "secret")
        attributes = [value: [clear_record]]

        hidden_record =
          type
          |> browser_struct()
          |> record.(server_only: true, default: %ServerOnly{})

        assert hide_attributes(attributes, beam) == [value: [hidden_record]]
      end
    end

    test "keeps the attributes with nothing to hide" do
      assert hidden_values("@value [1 | 2]") == [1 | 2]

      assert hidden_values(~s/@value [default: "public", max: 1, server_only: false]/) ==
               [default: "public", max: 1, server_only: false]

      assert hidden_values(~s/@value {:code, :string, [default: "public"]}/) ==
               [{:code, :string, [default: "public"]}]
    end

    test "keeps the attributes of an Erlang module, also one that exports __info__/1" do
      for {name, export} <- [{"plain", ""}, {"info", "-export(['__info__'/1])."}] do
        binary =
          compile_erlang(
            """
            -module(server_only_defaults_test_attributes_#{name}).
            #{export}
            -value([{server_only, true}, {default, 1}]).
            -compile(nowarn_unused_function).
            '__info__'(_Key) -> [].
            """,
            [:debug_info]
          )

        attributes = BeamFile.read(binary).info.attributes

        assert attributes[:value] == [server_only: true, default: 1]
        assert hide_attributes(attributes, binary) == attributes
      end
    end

    test "raises only when there's something to hide in a module without debug info" do
      user = unique_module("User")
      beam = compile_modules("defmodule #{inspect(user)} do\nend", false)[user]

      assert hide_attributes([value: [1]], beam) == [value: [1]]

      assert_raise Hologram.CompileError, ~r/#{inspect(user)} has no debug info/, fn ->
        hide_attributes([value: [server_only: true, default: 1]], beam)
      end
    end
  end

  describe "hide/1 on the client" do
    @describetag :tmp_dir

    test "an entity type's struct functions and attribute list give the hidden defaults", %{
      tmp_dir: tmp_dir
    } do
      type = unique_module("Type")
      enforced = unique_module("Enforced")
      beams = compile_modules(entity_source(type) <> enforced_source(enforced))
      blank = browser_struct(type)
      blank_enforced = browser_struct(enforced)

      expected_by_call = [
        {{type, :__struct__, []}, blank},
        {{type, :__struct__, [[label: "x"]]}, %{blank | label: "x"}},
        {{type, :__struct__, [[token: "set"]]}, %{blank | token: "set"}},
        {{type, :__struct__, [[token: "token-default"]]}, %{blank | token: "token-default"}},
        {{type, :__attributes__, []},
         [
           {:count, :integer, default: sentinel(:count), server_only: true},
           {:expires_on, :date, default: sentinel(:expires_on), server_only: true},
           {:flag, :boolean, default: sentinel(:flag), server_only: true},
           {:label, :string, default: "label-default"},
           {:note, :string, server_only: true},
           {:ratio, :float, default: sentinel(:ratio), server_only: true},
           {:token, :string, default: sentinel(:token), server_only: true}
         ]},
        {{enforced, :__struct__, []}, blank_enforced},
        {{enforced, :__struct__, [[secret: "s", name: "x"]]},
         %{blank_enforced | name: "x", secret: "s"}},
        {{enforced, :__attributes__, []},
         [
           {:name, :string, []},
           {:secret, :string, default: sentinel(:secret), server_only: true}
         ]}
      ]

      assert mismatches(beams, expected_by_call, tmp_dir) == []
    end

    test "a derived Inspect implementation lists the fields with a value set", %{tmp_dir: tmp_dir} do
      for optional <- [[:count, :expires_on, :flag, :label, :note, :ratio, :token], :all] do
        type = unique_module("Type")

        beams =
          compile_modules(
            entity_source(type, "@derive {Inspect, optional: #{inspect(optional)}}")
          )

        impl = Module.safe_concat(Inspect, type)
        blank = browser_struct(type)
        server = type.__struct__()

        # The stub of inspect_as_struct/4 returns the fields the implementation lists.
        stubs_js =
          Enum.join(
            [
              stub_js(Macro, :inspect_atom, 2, "a1"),
              stub_js(Inspect.Map, :inspect_as_struct, 4, "a2")
            ],
            "\n"
          )

        calls =
          for value <- [blank, server, %{blank | label: "x", token: "set"}],
              do: {impl, :inspect, [value, %Inspect.Opts{}]}

        assert [{:ok, blank_infos}, {:ok, server_infos}, {:ok, set_infos}] =
                 run_hidden_js(beams, calls, tmp_dir, stubs_js)

        for name <- Map.keys(@defaults) do
          refute Enum.any?(blank_infos, &(&1.field == name))
        end

        for infos <- [server_infos, set_infos] do
          assert Enum.any?(infos, &(&1.field == :token))
        end
      end
    end

    test "struct literals, updates, patterns and comparisons use the hidden defaults", %{
      tmp_dir: tmp_dir
    } do
      type = unique_module("Type")
      enforced = unique_module("Enforced")
      user = unique_module("User")

      beams =
        compile_modules(
          entity_source(type) <> enforced_source(enforced) <> user_source(user, type, enforced)
        )

      blank = browser_struct(type)
      server = type.__struct__()
      other = %{blank | token: "other"}
      token = sentinel(:token)

      # What each function returns for the browser's struct, the server's one, one with another token
      # and nil. The runner lacks the Erlang module that the field read of compare/1 calls for nil,
      # and the error of the struct update for nil depends on the Elixir version.
      expected_by_value =
        for {name, expected} <- [
              blank?: [true, false, false, false],
              compare: [false, true, false],
              field_guard: [:other, :default, :other, :other],
              guard: [:blank, :other, :other, :other],
              in_case: [:whole, :partial, "other", :other],
              in_list: [true, false, false, true],
              param: [:whole, :other, :other, :other],
              partial: [:other, :partial, :other, :other],
              strict_guard: [:blank, :other, :other, :other],
              update: [
                %{blank | token: "token-default"},
                server,
                %{blank | token: "token-default"}
              ]
            ],
            {value, result} <- Enum.zip([blank, server, other, nil], expected),
            do: {{user, name, [value]}, result}

      expected_by_call = [
        {{user, :attr, []}, blank},
        {{user, :computed, []}, Map.from_struct(server)},
        {{user, :date, []}, blank},
        {{user, :enforced, ["x"]}, %{browser_struct(enforced) | name: "x"}},
        {{user, :extra_keys, ["x"]}, %{__struct__: type, token: token, z: "x"}},
        {{user, :folded, ["x"]}, token},
        {{user, :in_fun, []}, [blank]},
        {{user, :lit, []}, blank},
        {{user, :match, [{1, blank}]}, :whole},
        {{user, :missing_keys, []}, %{__struct__: type, token: token}},
        {{user, :negative_zero, []}, %{blank | ratio: -0.0}},
        {{user, :nested, ["x"]}, {"x", [blank, 1]}},
        {{user, :nested_pattern, [{1, [blank, 2]}]}, :whole},
        {{user, :nested_pattern, [{1, [server, 2]}]}, :other},
        {{user, :nested_pattern, [{1, [other, 2]}]}, :other},
        {{user, :nested_pattern, [{1, [nil, 2]}]}, :other},
        {{user, :put_lit, ["x"]}, %{blank | label: "x"}},
        {{user, :read_lit, []}, token},
        {{user, :same_token, []}, %{blank | label: "q"}},
        {{user, :set, ["x"]}, %{blank | label: "x"}},
        {{user, :set_token, ["x"]}, %{blank | token: "x"}},
        {{user, :struct_new, ["x"]}, %{blank | label: "x"}},
        {{user, :two, ["p", "q"]}, [%{blank | label: "p"}, %{blank | label: "q", token: "p"}]},
        {{user, :update_lit, ["x"]}, %{blank | label: "x"}}
      ]

      assert mismatches(beams, expected_by_call ++ expected_by_value, tmp_dir) == []

      no_match_values = [server, other, nil]
      calls = for value <- no_match_values, do: {user, :match, [{1, value}]}

      assert run_hidden_js(beams, calls, tmp_dir) ==
               for(value <- no_match_values, do: {:error, :error, {:badmatch, {1, value}}})
    end

    test "attribute options are hidden where they're an attribute's and kept elsewhere", %{
      tmp_dir: tmp_dir
    } do
      copies = unique_module("Copies")
      declared = unique_module("Declared")
      kept = unique_module("Kept")

      beams = compile_modules(copies_source(declared, copies) <> kept_source(kept))

      server_list = declared.__attributes__()

      hidden_list = [
        {:code, :string, default: sentinel(:code), server_only: true},
        {:kind, :enum, default: sentinel(:kind), server_only: true, values: [:a, :b]},
        {:label, :string, default: "label-default", max_length: 30, server_only: false},
        {:note, :string, default: "note-default", max_length: 40}
      ]

      opts_by_name = fn list -> Map.new(list, fn {name, _type, opts} -> {name, opts} end) end

      opts_maps_by_name = fn opts_by_name ->
        Map.new(opts_by_name, fn {name, opts} -> {name, Map.new(opts)} end)
      end

      server_opts = opts_by_name.(server_list)

      # Only the options in a {name, type, opts} tuple have the attribute's name next to them.
      hidden_opts =
        hidden_list
        |> opts_by_name.()
        |> put_in([:code, :default], %ServerOnly{})
        |> put_in([:kind, :default], %ServerOnly{})

      hidden_code = hidden_opts.code
      kept_opts = [default: 1, max: 2, server_only: true]
      kept_struct = struct!(kept, kept_opts)
      hidden_kept_opts = [default: %ServerOnly{}, server_only: true]

      expected_by_call = [
        {{copies, :bitstring, []}, hidden_kept_opts},
        {{copies, :capture, []}, [:check, :default, :server_only]},
        {{copies, :capture_default, []}, %ServerOnly{}},
        {{copies, :consed, [1]}, [{:extra, 1} | hidden_code]},
        {{copies, :first_false, []}, [server_only: false, default: 1, max: 2, server_only: true]},
        {{copies, :first_true, []},
         [server_only: true, default: %ServerOnly{}, server_only: false]},
        {{copies, :list, []}, hidden_list},
        {{copies, :list_head, [hidden_list]}, :copy},
        {{copies, :list_head, [server_list]}, :other},
        {{copies, :local_capture, []}, [:default, :server_only]},
        {{copies, :opts_by_name, []}, hidden_opts},
        {{copies, :opts_head, [hidden_opts]}, :copy},
        {{copies, :opts_head, [server_opts]}, :other},
        {{copies, :opts_maps_by_name, []}, opts_maps_by_name.(hidden_opts)},
        {{copies, :opts_maps_head, [opts_maps_by_name.(hidden_opts)]}, :copy},
        {{copies, :opts_maps_head, [opts_maps_by_name.(server_opts)]}, :other},
        {{copies, :tuple_ast_pairs, []}, [server_only: true]},
        {{copies, :updated_map, []}, %{default: %ServerOnly{}, server_only: 3}},
        {{kept, :anonymous_function, []}, [:default, :max, :server_only]},
        {{kept, :bind, [kept_opts]}, 1},
        {{kept, :bind, [hidden_kept_opts]}, :other},
        {{kept, :comprehension, []}, [default: 1, max: [1], server_only: true]},
        {{kept, :fun_params, []}, 1},
        {{kept, :params, [{:server_only, true}, {:max, 1}]}, :match},
        {{kept, :pin, [kept_opts, 1]}, :match},
        {{kept, :segment, [1]}, [default: <<1>>, max: 1, server_only: true]},
        {{kept, :segment_size, [8]}, [default: <<1>>, max: 1, server_only: true]},
        {{kept, :skip, [kept_opts]}, :match},
        {{kept, :stacktrace, []}, [:default, :max, :server_only]},
        {{kept, :struct_call, []}, kept_struct},
        {{kept, :struct_literal, []}, kept_struct},
        {{kept, :struct_pattern, [kept_struct]}, :match},
        {{kept, :struct_update, [struct!(kept, [])]}, kept_struct},
        {{kept, :try_after, []}, [default: 1, max: 1, server_only: true]},
        {{kept, :tuple, []}, {{:server_only, true}, {:default, 1}, {:max, 2}}},
        {{kept, :update, [Map.new(kept_opts, fn {name, _value} -> {name, nil} end)]},
         Map.new(kept_opts)},
        {{kept, :variable, [2]}, kept_opts},
        {{kept, :variable_map, [2]}, Map.new(kept_opts)},
        {{kept, :variable_tuple, [2]}, {:code, :integer, kept_opts}},
        {{kept, :with_else, []}, [default: 1, max: 1, server_only: true]}
      ]

      assert mismatches(beams, expected_by_call, tmp_dir) == []
    end

    test "a rewritten function spells a default only where its code does" do
      type = unique_module("Type")
      enforced = unique_module("Enforced")
      user = unique_module("User")

      code =
        entity_source(type, "@derive {Inspect, optional: :all}") <>
          enforced_source(enforced) <> user_source(user, type, enforced)

      beams = compile_modules(code)

      for module <- [type, enforced, Module.safe_concat(Inspect, type)] do
        assert spelling_functions(beams[module], @default_texts) == []
      end

      assert spelling_functions(beams[user], @default_texts) ==
               [compare: 1, computed: 0, field_guard: 1, in_case: 1, partial: 1, update: 1]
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

  describe "list_hidden_of_types/1" do
    test "lists the entity types with their server-only attributes, sorted" do
      base = random_module()
      type_a = unique_module("A", base)
      type_b = unique_module("B", base)

      compile_modules("""
      #{entity_source(type_a)}

      defmodule #{inspect(type_b)} do
        use Hologram.Entity
        attribute :secret, :string, server_only: true
      end
      """)

      assert list_hidden_of_types([type_b, type_a]) == [
               {type_a, @defaults},
               {type_b, %{secret: nil}}
             ]
    end

    test "leaves out a type that isn't an entity type or has no server-only attribute" do
      missing = unique_module("Missing")
      no_server_only = unique_module("NoServerOnly")
      plain = unique_module("Plain")

      compile_modules("""
      defmodule #{inspect(no_server_only)} do
        use Hologram.Entity
        attribute :name, :string, default: "x"
      end

      defmodule #{inspect(plain)} do
        defstruct token: "token-default"
      end
      """)

      assert list_hidden_of_types([missing, no_server_only, plain]) == []
    end

    test "leaves out the grant type without reading the data model" do
      on_exit(&Model.release/0)

      # A read of the data model under a hold refuses.
      Model.hold()

      assert list_hidden_of_types([RoleGrant]) == []
    end
  end

  describe "list_named_types/1" do
    test "lists the types of struct literals in an expression, a guard and a pattern" do
      type = unique_module("Type")
      expression_user = unique_module("ExpressionUser")
      guard_user = unique_module("GuardUser")
      pattern_user = unique_module("PatternUser")

      code = """
      defmodule #{inspect(type)} do
        defstruct [:token]
      end

      defmodule #{inspect(expression_user)} do
        def lit(x), do: {x, [%#{inspect(type)}{token: x}]}
      end

      defmodule #{inspect(guard_user)} do
        @blank %#{inspect(type)}{}
        def guard(x) when x == @blank, do: :blank
      end

      defmodule #{inspect(pattern_user)} do
        def partial(%#{inspect(type)}{token: t}), do: t
      end
      """

      beams = compile_modules(code)

      for user <- [expression_user, guard_user, pattern_user] do
        assert list_named_types(beams[user]) == [type]
      end
    end

    test "lists each type once, sorted, also one that isn't an entity type" do
      base = random_module()
      entity_type = unique_module("B", base)
      plain = unique_module("A", base)
      user = unique_module("User")

      code = """
      #{entity_source(entity_type)}

      defmodule #{inspect(plain)} do
        defstruct [:x]
      end

      defmodule #{inspect(user)} do
        def lit, do: {%#{inspect(plain)}{x: 1}, %#{inspect(plain)}{x: 2}}
        def partial(%#{inspect(entity_type)}{token: t}), do: t
      end
      """

      beams = compile_modules(code)

      assert list_named_types(beams[user]) == [plain, entity_type]
    end

    test "lists an entity type itself, with the types of the structs in its defaults" do
      type = unique_module("Type")
      beams = compile_modules(entity_source(type))

      assert list_named_types(beams[type]) == Enum.sort([Date, Entity.Metadata, type])
    end

    test "lists the types of the structs in persisted attributes, nested ones too" do
      base = random_module()
      [type_1, type_2, type_3] = Enum.map(["A", "B", "C"], &unique_module(&1, base))
      user = unique_module("User")

      type_sources =
        Enum.map_join([type_1, type_2, type_3], fn type ->
          "defmodule #{inspect(type)} do\n  defstruct [:x]\nend\n"
        end)

      code = """
      #{type_sources}

      defmodule #{inspect(user)} do
        Module.register_attribute(__MODULE__, :value, accumulate: true, persist: true)

        @value %#{inspect(type_1)}{x: %#{inspect(type_2)}{}}
        @value {1, [%{a: %#{inspect(type_1)}{}} | %#{inspect(type_2)}{}]}
        @not_persisted %#{inspect(type_3)}{}
        def used?, do: @not_persisted.x == 1
      end
      """

      beams = compile_modules(code)

      assert type_1 in list_named_types(beams[user])
      assert list_named_types(beams[user]) -- [type_3] == [type_1, type_2]
    end

    test "lists the target of an Inspect implementation" do
      type = unique_module("Type")

      code = """
      defmodule #{inspect(type)} do
        defstruct [:x]
      end

      defimpl Inspect, for: #{inspect(type)} do
        def inspect(_struct, _opts), do: "x"
      end
      """

      beams = compile_modules(code)

      assert list_named_types(beams[Module.safe_concat(Inspect, type)]) == [type]
    end

    test "returns [] for an Erlang module" do
      binary =
        compile_erlang(
          """
          -module(server_only_defaults_test_erlang_named).
          -export([lit/0]).
          lit() -> \#{'__struct__' => 'Elixir.Date'}.
          """,
          [:debug_info]
        )

      assert list_named_types(binary) == []
    end

    test "returns [] for the grant type" do
      {:module, RoleGrant} = Code.ensure_loaded(RoleGrant)
      {_module, grant_beam, _path} = :code.get_object_code(RoleGrant)

      assert list_named_types(grant_beam) == []
    end

    test "raises for an Elixir module without debug info" do
      user = unique_module("User")
      beams = compile_modules("defmodule #{inspect(user)} do\nend", false)

      assert_raise Hologram.CompileError, ~r/#{inspect(user)} has no debug info/, fn ->
        list_named_types(beams[user])
      end
    end
  end

  test "validation_opts/0" do
    assert validation_opts() == [
             :format,
             :in,
             :length,
             :max,
             :max_length,
             :min,
             :min_length,
             :optional,
             :unique
           ]
  end
end
