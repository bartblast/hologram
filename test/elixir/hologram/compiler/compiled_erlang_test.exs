defmodule Hologram.Compiler.CompiledErlangTest do
  # Not async, since a test takes the consolidated protocols dir off the code path.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.CompiledErlang
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_beam: 2, run_js: 3]

  require Hologram.NativeRecord

  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.LambdaMatching
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.FixedOptions
  alias Hologram.Compiler.MFARunners
  alias Hologram.Compiler.OtpBehaviours
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.ServerOnlyFunctions
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.Entity.ServerOnly
  alias Hologram.Framework
  alias Hologram.NativeRecord
  alias Hologram.Policy
  alias Hologram.Reflection
  alias Hologram.Test.EctoRepo
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Protocol1

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The table lookups of :unicode_util. subcat_letter/1 isn't one: it compiles from its bytecode.
  @table_functions [
    case_table: 1,
    compose_pair: 2,
    is_wide_cp: 1,
    lookup_category: 1,
    unicode_table: 1
  ]

  # Writes the module's BEAM file to the dir and puts the dir on the code path. Each test uses a
  # module name of its own, since the code path is shared by the whole VM.
  defp write_beam(source, module, dir) do
    source
    |> compile_erlang()
    |> write_binary(module, dir)
  end

  # Writes the given BEAM to the dir, over an earlier one, and puts the dir on the code path.
  defp write_binary(binary, module, dir) do
    dir
    |> Path.join("#{module}.beam")
    |> File.write!(binary)

    path = String.to_charlist(dir)
    true = :code.add_patha(path)
    on_exit(fn -> :code.del_path(path) end)
  end

  # Gives the BEAM with the data of its chunk with the given id replaced by what the function makes of
  # it.
  defp replace_chunk(binary, id, fun) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(binary)
    {^id, data} = List.keyfind(chunks, id, 0)

    {:ok, new_binary} =
      chunks
      |> List.keyreplace(id, 0, {id, fun.(data)})
      |> :beam_lib.build_module()

    new_binary
  end

  # The source of an Erlang module with a function that returns the given integer. The BEAM files of
  # two one-digit integers have the same size.
  defp run_source(module, result) do
    """
    -module(#{module}).
    -export([run/0]).
    run() -> #{result}.
    """
  end

  defp file_md5(path) do
    path
    |> File.read!()
    |> :erlang.md5()
  end

  # What the info keeps of a file it can tell is still the same one.
  defp file_stamp(path) do
    %{ctime: ctime, inode: inode, mtime: mtime, size: size} = File.stat!(path, time: :posix)
    {ctime, inode, mtime, size}
  end

  # Gives the file an mtime in the future, so that no stamp can be kept for it.
  defp make_too_new(path), do: File.touch!(path, System.os_time(:second) + 3_600)

  # Compiles the source of an entity type with a server-only attribute, see compile_type/2.
  defp compile_entity_type(type, token_opts, other_attributes \\ "") do
    compile_type(type, """
    use Hologram.Entity

    attribute :label, :string
    attribute :token, :string, #{token_opts}
    #{other_attributes}
    """)
  end

  # Waits until a file changed now gets a later ctime than the given one. The clock that file times
  # are taken from can be slightly behind the system clock, so one second later isn't enough.
  defp wait_for_later_ctime(ctime) do
    if System.os_time(:second) <= ctime + 1 do
      Process.sleep(50)
      wait_for_later_ctime(ctime)
    end
  end

  # Compiles a struct type that isn't an entity type, with the fields compile_struct_builder/2
  # names.
  defp compile_plain_type(type) do
    compile_type(type, ~s/defstruct [:label, token: "token-default"]/)
  end

  # Compiles a struct type with the given body, replacing an earlier version of the type, which the
  # compiler warns about. Returns its BEAM, which has debug info.
  defp compile_type(type, body) do
    source = """
    defmodule #{inspect(type)} do
      @compile :debug_info

      #{body}
    end
    """

    {[{^type, binary}], _diagnostics} =
      Code.with_diagnostics(fn -> Code.compile_string(source) end)

    on_exit(fn ->
      :code.purge(type)
      :code.delete(type)
    end)

    binary
  end

  # Compiles an Elixir module with an Erlang name that builds a struct of the given type, with debug
  # info, which code compiled inside the test run carries only when asked for. Returns its BEAM.
  defp compile_struct_builder(module, type) do
    source = """
    defmodule #{inspect(module)} do
      @compile :debug_info

      def build(label), do: %#{inspect(type)}{label: label}

      def builder, do: fn label -> %#{inspect(type)}{label: label} end

      def prefixed_builder(prefix), do: fn label -> %#{inspect(type)}{label: prefix <> label} end

      # Hiding the default drops the first lambda, so the second gets a lower index.
      def pick do
        case %#{inspect(type)}{} do
          %{token: "token-default"} -> fn -> :default end
          _token -> fn -> :other end
        end
      end
    end
    """

    [{^module, binary}] = Code.compile_string(source)

    # Compiling loads the module, which the tests find by its BEAM file instead.
    :code.purge(module)
    :code.delete(module)

    binary
  end

  # Compiles an Elixir module with an Erlang name and the given body, with debug info, and unloads it.
  # Returns its BEAM.
  defp compile_source(module, body) do
    source = """
    defmodule #{inspect(module)} do
      @compile :debug_info

      #{body}
    end
    """

    [{^module, binary}] = Code.compile_string(source)

    :code.purge(module)
    :code.delete(module)

    binary
  end

  # Compiles a module that names the given type only in a persisted attribute, nested in other values,
  # and writes its BEAM to the dir, which goes on the code path. Returns the BEAM.
  defp write_struct_attribute(module, type, dir) do
    binary =
      compile_source(module, """
      Module.register_attribute(__MODULE__, :blank, persist: true)
      @blank {1, [%#{inspect(type)}{}]}
      """)

    write_binary(binary, module, dir)
    binary
  end

  # Writes the BEAM of compile_struct_builder/2 to the dir and puts the dir on the code path.
  defp write_struct_builder(module, type, dir) do
    module
    |> compile_struct_builder(type)
    |> write_binary(module, dir)
  end

  # The BEAM file of the module hide/1 makes of the binary, with the identity erlc gave it.
  defp read_hidden(binary) do
    binary
    |> ServerOnlyDefaults.hide()
    |> BeamFile.read()
  end

  # Whether the functions of the given BEAM file, other than __info__/1 and module_info/0,1, spell
  # the given text.
  defp spells?(beam_file, text) do
    beam_file.functions
    |> Enum.reject(&(&1.name in [:__info__, :module_info]))
    |> inspect(limit: :infinity, printable_limit: :infinity)
    |> String.contains?(text)
  end

  # Compiles a module whose only lambda, the one build/n returns, has the server's name and arity but
  # runs other code, its own or a private function's. Checks that the lambda has the rewritten
  # module's identity, that the client's own fun works, giving client_value where the server's gives
  # server_value, and that calling the server's fun on the client fails.
  defp assert_own_lambda(module, body, {make_args, args}, server_value, client_value, tmp_dir) do
    binary =
      compile_source(module, """
      #{body}

      def call_built(make_args, args) do
        __MODULE__
        |> apply(:build, make_args)
        |> apply(args)
      end

      def call_sent(binary, args) do
        binary
        |> :erlang.binary_to_term()
        |> apply(args)
      end
      """)

    result = beam_file(binary)

    assert [{:ok, fun}, {:ok, ^server_value}] =
             run_beam(binary, [{:build, make_args}, {:call_built, [make_args, args]}])

    calls = [
      {:call_built, [make_args, args]},
      {:call_sent, [:erlang.term_to_binary(fun), args]}
    ]

    assert [{:ok, ^client_value}, {:error, :error, {:badfun, _fun}}] =
             run_js(result, calls, tmp_dir)

    original = BeamFile.read(binary)
    hidden = read_hidden(binary)

    original_identities = fun_identities(original)

    assert [lambda] = Map.keys(original_identities)
    assert result.md5 == original.md5
    assert result.lambda_md5s == %{lambda => hidden.md5}
    assert fun_identities(result) == fun_identities(hidden)
  end

  # The {index, old uniq} of each make_fun3 of the BEAM file, by lambda name and total arity.
  defp fun_identities(beam_file) do
    for function <- beam_file.functions,
        {:make_fun3, {_module, name, total_arity}, index, old_uniq, _dst, _env} <- function.body,
        into: %{},
        do: {{name, total_arity}, {index, old_uniq}}
  end

  # The functions of String whose JS is hand-written.
  defp manually_ported_string_functions do
    for {String, function, arity} <- CallGraph.manually_ported_elixir_mfas(),
        into: MapSet.new(),
        do: {function, arity}
  end

  # The path of the module's BEAM file in the library's ebin dir, for a protocol the one that isn't
  # consolidated.
  defp own_beam_path(module) do
    :hologram
    |> :code.lib_dir()
    |> Path.join("ebin/#{module}.beam")
    |> String.to_charlist()
  end

  # Unloads the protocol and takes the consolidated protocols dir off the code path, as it is during
  # mix compile until Mix puts it there. Puts both back when the test exits. Returns the path of the
  # protocol's consolidated BEAM file.
  defp take_consolidated_protocol_off_code_path(protocol) do
    consolidated_path = :code.which(protocol)
    consolidated_dir = Path.dirname(consolidated_path)

    # The test build consolidates protocols.
    assert Path.basename(consolidated_dir) == "consolidated"

    unload = fn ->
      :code.purge(protocol)
      :code.delete(protocol)
    end

    Code.delete_path(consolidated_dir)
    unload.()

    on_exit(fn ->
      Code.prepend_path(consolidated_dir)
      unload.()
    end)

    consolidated_path
  end

  defp write_port(content, module, dir) do
    js_dir = Path.join(dir, "js")
    File.mkdir_p!(js_dir)

    js_dir
    |> Path.join("#{module}.mjs")
    |> File.write!(content)
  end

  describe "beam_file/2" do
    test "reads the BEAM with the server-only defaults hidden" do
      type = __MODULE__.BeamFileType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      binary = compile_struct_builder(:compiled_erlang_test_beam_file, type)

      assert spells?(BeamFile.read(binary), "token-default")

      result = beam_file(binary)

      assert %BeamFile{} = result
      refute spells?(result, "token-default")
      assert spells?(result, "Hologram.Entity.ServerOnly")
    end

    test "keeps the server's MD5 and fun identities when it hides defaults" do
      type = __MODULE__.BeamFileFunsType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      binary = compile_struct_builder(:compiled_erlang_test_beam_file_funs, type)
      original = BeamFile.read(binary)

      hidden =
        binary
        |> ServerOnlyDefaults.hide()
        |> BeamFile.read()

      {:ok, {_module, md5}} = :beam_lib.md5(binary)
      result = beam_file(binary)

      assert result.md5 == md5
      assert hidden.md5 != md5

      original_identities = fun_identities(original)
      hidden_identities = fun_identities(hidden)

      assert map_size(original_identities) == 4
      refute Map.has_key?(hidden_identities, {:"-pick/0-fun-0-", 0})

      assert elem(hidden_identities[{:"-pick/0-fun-1-", 0}], 0) !=
               elem(original_identities[{:"-pick/0-fun-1-", 0}], 0)

      assert fun_identities(result) == Map.delete(original_identities, {:"-pick/0-fun-0-", 0})
      assert result.lambda_md5s == %{}
    end

    test "keeps the server's module info when it hides defaults" do
      type = __MODULE__.BeamFileInfoType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      binary = compile_struct_builder(:compiled_erlang_test_beam_file_info, type)
      original = BeamFile.read(binary)

      # The rewritten module has other functions and another MD5.
      hidden = read_hidden(binary)
      assert hidden.info.functions != original.info.functions
      assert hidden.info.md5 != original.info.md5

      assert beam_file(binary).info == original.info
    end

    # Only the persisted attributes hold the values in the first module, so its code isn't rewritten.
    test "hides server-only values in the persisted attributes of the module info" do
      for {name, functions} <- [
            {:compiled_erlang_test_attributes_only, ""},
            {:compiled_erlang_test_attributes_and_code, "def opts, do: @opts"}
          ] do
        binary =
          compile_source(name, """
          for name <- [:opts, :plain, :rule, :tuple] do
            Module.register_attribute(__MODULE__, name, persist: true)
          end

          @opts [server_only: true, default: "secret-1", max: 7001]
          @plain [default: "public"]
          @rule {:read, nil, nil, [code: {:==, "secret-2"}], nil, nil}
          @tuple {:code, :string, [server_only: true, default: "secret-3"]}

          #{functions}
          """)

        original = BeamFile.read(binary)
        result = beam_file(binary)

        assert result.md5 == original.md5
        assert Map.delete(result.info, :attributes) == Map.delete(original.info, :attributes)

        assert Keyword.take(result.info.attributes, [:opts, :plain, :rule, :tuple]) == [
                 opts: [server_only: true, default: %ServerOnly{}],
                 plain: [default: "public"],
                 rule: [{:read, nil, nil, [code: {:==, %ServerOnly{}}], nil, nil}],
                 tuple: [
                   {:code, :string,
                    [server_only: true, default: %ServerOnly{__meta__: %{field: :code}}]}
                 ]
               ]

        js = Bytecode.compile(result)

        assert js =~ "defineModuleInfo"
        assert js =~ "public"
        for text <- ["secret-", "7001"], do: refute(js =~ text)
      end
    end

    @tag :tmp_dir
    test "hides the server-only defaults of a struct only a persisted attribute holds", %{
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_attributes_struct
      type = __MODULE__.AttributesStructType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      binary = write_struct_attribute(module, type, tmp_dir)
      result = beam_file(binary)

      assert [{1, [%{label: nil, token: %ServerOnly{__meta__: %{field: :token}}}]}] =
               result.info.attributes[:blank]

      js = Bytecode.compile(result)

      assert js =~ "defineModuleInfo"
      refute js =~ "token-default"
    end

    test "keeps the server's fun identities when it hides a copy of an attribute's options" do
      module = :compiled_erlang_test_beam_file_opts

      source = """
      defmodule #{inspect(module)} do
        @compile :debug_info

        def funs(x) do
          {
            fn -> x end,
            [default: "token-default", max: 1, server_only: true],
            [default: 1, max: fn -> 2 end, server_only: true],
            fn -> 3 end
          }
        end
      end
      """

      [{^module, binary}] = Code.compile_string(source)

      :code.purge(module)
      :code.delete(module)

      original_identities =
        binary
        |> BeamFile.read()
        |> fun_identities()

      result = beam_file(binary)

      refute spells?(result, "token-default")
      assert map_size(original_identities) == 3
      assert fun_identities(result) == original_identities
      assert result.lambda_md5s == %{}
    end

    @tag :tmp_dir
    test "gives a lambda the server's module lacks the rewritten module's MD5", %{
      tmp_dir: tmp_dir
    } do
      # The Erlang compiler works out which clause of pick/0 matches and drops the other one, and
      # without max that's the other clause.
      binary =
        compile_source(:compiled_erlang_test_beam_file_own_lambda, """
        @opts [max: 1, server_only: true]

        def call_keep(x), do: keep(x).()

        def call_pick, do: pick().()

        def keep(x), do: fn -> x end

        def pick do
          case @opts do
            [{:max, max} | _opts] -> fn -> max end
            _opts -> fn -> :no_max end
          end
        end
        """)

      original_identities =
        binary
        |> BeamFile.read()
        |> fun_identities()

      assert %{{:"-keep/1-fun-0-", 1} => keep_identity, {:"-pick/0-fun-0-", 0} => _pick_identity} =
               original_identities

      assert map_size(original_identities) == 2

      hidden = read_hidden(binary)
      result = beam_file(binary)

      assert result.lambda_md5s == %{{:"-pick/0-fun-1-", 0} => hidden.md5}

      assert fun_identities(result) == %{
               {:"-keep/1-fun-0-", 1} => keep_identity,
               {:"-pick/0-fun-1-", 0} => fun_identities(hidden)[{:"-pick/0-fun-1-", 0}]
             }

      assert run_js(result, [{:call_pick, []}, {:call_keep, [5]}], tmp_dir) == [
               {:ok, :no_max},
               {:ok, 5}
             ]
    end

    @tag :tmp_dir
    test "gives a lambda that captures other variables than the server's the rewritten module's MD5",
         %{tmp_dir: tmp_dir} do
      body = """
      @opts [max: 1, server_only: true]

      def build(x, y) do
        a = case @opts do [{:max, _max} | _opts] -> 1; _opts -> x end
        b = case @opts do [{:max, _max} | _opts] -> y; _opts -> 2 end

        fn -> {a, b} end
      end
      """

      assert_own_lambda(
        :compiled_erlang_test_beam_file_captures,
        body,
        {[10, 20], []},
        {1, 20},
        {10, 2},
        tmp_dir
      )
    end

    @tag :tmp_dir
    test "gives a lambda with a literal in place of a captured value the rewritten module's MD5",
         %{tmp_dir: tmp_dir} do
      type = __MODULE__.BeamFileLiteralType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      body = """
      def build(x, y) do
        entity = %#{inspect(type)}{}
        a = case entity do %{token: "token-default"} -> x; _entity -> y end
        b = case entity do %{token: "token-default"} -> y; _entity -> 2 end

        fn -> {a, b} end
      end
      """

      assert_own_lambda(
        :compiled_erlang_test_beam_file_literal,
        body,
        {[10, 20], []},
        {10, 20},
        {20, 2},
        tmp_dir
      )
    end

    @tag :tmp_dir
    test "gives a lambda that calls a private function made for other values the rewritten module's MD5",
         %{tmp_dir: tmp_dir} do
      type = __MODULE__.BeamFileSpecialisedType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      # The lambda's own code is the same on both sides, only wrap/1 differs: it always gets an
      # integer in the rewritten module.
      body = """
      def build(y, first?) do
        b =
          case %#{inspect(type)}{} do
            %{token: "token-default"} -> y
            _entity -> if(first?, do: 1, else: 2)
          end

        fn z -> {z, wrap(b)} end
      end

      defp wrap(value) when is_integer(value), do: {:int, value}
      defp wrap(value), do: {:other, value}
      """

      assert_own_lambda(
        :compiled_erlang_test_beam_file_specialised,
        body,
        {[:y, true], [5]},
        {5, {:other, :y}},
        {5, {:int, 1}},
        tmp_dir
      )
    end

    test "gives a lambda the server's module makes no fun of the rewritten module's MD5" do
      # In the server's module the Erlang compiler calls the lambda as a function, without making a
      # fun of it, so the module has the lambda's code but no fun identity for it.
      binary =
        compile_source(:compiled_erlang_test_beam_file_direct_call, """
        @opts [max: 1, server_only: true]

        def run(x) do
          fun = fn y -> [x, y, length(x), length(y)] end

          case @opts do
            [{:max, _max} | _opts] -> [fun.(x) | fun.([])]
            _opts -> fun
          end
        end
        """)

      original = BeamFile.read(binary)
      result = beam_file(binary)
      identities = fun_identities(result)

      assert [lambda] = Map.keys(identities)

      assert original
             |> LambdaMatching.matching(read_hidden(binary), [])
             |> MapSet.member?(lambda)

      assert fun_identities(original) == %{}
      assert result.lambda_md5s == %{lambda => read_hidden(binary).md5}
    end

    test "gives the lambdas of one module another MD5 when other values are hidden in it" do
      type = __MODULE__.BeamFileOtherHiddenType
      max_uses_attribute = "attribute :max_uses, :integer, default: 5"

      compile_entity_type(
        type,
        ~s/default: "token-default", server_only: true/,
        max_uses_attribute
      )

      binary =
        compile_source(:compiled_erlang_test_beam_file_other_hidden, """
        def build(x, y) do
          entity = %#{inspect(type)}{}
          a = case entity do %{token: "token-default"} -> x; _entity -> 1 end
          b = case entity do %{max_uses: 5} -> y; _entity -> 2 end

          fn -> {a, b} end
        end
        """)

      result = beam_file(binary)

      compile_entity_type(
        type,
        ~s/default: "token-default"/,
        max_uses_attribute <> ", server_only: true"
      )

      other_result = beam_file(binary)

      assert [{lambda, md5}] = Map.to_list(result.lambda_md5s)
      assert [{^lambda, other_md5}] = Map.to_list(other_result.lambda_md5s)

      assert md5 != other_md5
      assert result.md5 == other_result.md5
    end

    test "reads a protocol's BEAM with the dropped implementations pruned" do
      binary =
        String.Chars
        |> :code.which()
        |> File.read!()

      dropped = MapSet.new(["Elixir.String.Chars.Integer", "Elixir.String.Chars.List"])

      impl_for_code = fn beam_file ->
        beam_file.functions
        |> Enum.find(&(&1.name == :impl_for and &1.arity == 1))
        |> inspect(limit: :infinity)
      end

      original =
        binary
        |> BeamFile.read()
        |> impl_for_code.()

      assert String.contains?(original, "String.Chars.Integer")
      assert String.contains?(original, "String.Chars.List")

      result = beam_file(binary, dropped)
      pruned = impl_for_code.(result)

      refute String.contains?(pruned, "String.Chars.Integer")
      refute String.contains?(pruned, "String.Chars.List")
      assert String.contains?(pruned, "String.Chars.Atom")

      {:ok, {String.Chars, md5}} = :beam_lib.md5(binary)

      assert result.md5 == md5
      assert result.info == BeamFile.read(binary).info
    end

    test "reads an Erlang module's BEAM as it is" do
      binary =
        compile_erlang("""
        -module(compiled_erlang_test_beam_file_erlang).
        -export([run/0, make/1]).
        run() -> <<"token-default">>.
        make(X) -> fun(Y) -> {X, Y} end.
        """)

      assert beam_file(binary) == BeamFile.read(binary)
    end

    test "gives :logger the client's function that runs the filters and the handlers" do
      binary =
        :logger
        |> beam_path()
        |> File.read!()

      original = BeamFile.read(binary)
      result = beam_file(binary)

      server_mfa = {:logger_backend, :log_allowed, 3}
      client_mfa = {:hologram_logger, :log_allowed, 3}

      callees = fn beam_file ->
        for function <- beam_file.functions,
            instruction <- function.body,
            is_tuple(instruction),
            {:extfunc, module, name, arity} <- Tuple.to_list(instruction),
            do: {module, name, arity}
      end

      original_callees = callees.(original)
      replace = fn mfa -> if mfa == server_mfa, do: client_mfa, else: mfa end

      assert server_mfa in original_callees
      assert server_mfa in original.imports

      assert callees.(result) == Enum.map(original_callees, replace)
      assert result.imports == Enum.map(original.imports, replace)
      assert %{result | functions: original.functions, imports: original.imports} == original
    end

    test "raises for a :logger that runs the handlers in another way" do
      remote_call = fn name, arity ->
        {:call, 1, {:remote, 1, {:atom, 1, :logger_backend}, {:atom, 1, name}},
         List.duplicate({:atom, 1, :my_arg}, arity)}
      end

      bodies = [
        [{:atom, 1, :ok}],
        [remote_call.(:log_allowed, 4)],
        [remote_call.(:log_allowed, 3), remote_call.(:call_handlers, 3)]
      ]

      for body <- bodies do
        # Only compiled, never loaded.
        {:ok, :logger, binary} =
          :compile.forms([
            {:attribute, 1, :module, :logger},
            {:attribute, 1, :export, [f: 0]},
            {:function, 1, :f, 0, [{:clause, 1, [], [], body}]}
          ])

        assert_error Hologram.CompileError,
                     ":logger doesn't run the log handlers with :logger_backend.log_allowed/3 alone, which Hologram has to replace, so this version of Erlang/OTP isn't supported.",
                     fn -> beam_file(binary) end
      end
    end
  end

  describe "beam_path/1" do
    test "module loaded from a file" do
      path = beam_path(:lists)

      loaded_path =
        :lists
        |> :code.which()
        |> Path.expand()

      assert is_list(path)
      assert Path.basename(path) == "lists.beam"
      assert to_string(path) == loaded_path
    end

    test "preloaded module" do
      assert :code.which(:erlang) == :preloaded

      path = beam_path(:erlang)

      assert Path.basename(path) == "erlang.beam"
      assert File.regular?(path)
    end

    test "missing module" do
      assert beam_path(:compiled_erlang_test_nonexistent) == nil
    end

    @tag :tmp_dir
    test "relative code path directory", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_relative
      relative_dir = Path.relative_to_cwd(tmp_dir)

      write_beam(
        """
        -module(compiled_erlang_test_relative).
        -export([run/0]).
        run() -> ok.
        """,
        module,
        relative_dir
      )

      on_exit(fn ->
        :code.delete(module)
        :code.purge(module)
      end)

      beam_file = Path.join(tmp_dir, "#{module}.beam")

      assert Path.type(relative_dir) == :relative
      assert beam_path(module) == String.to_charlist(beam_file)

      {:module, ^module} = :code.load_file(module)

      assert beam_path(module) == String.to_charlist(beam_file)
    end

    @tag :tmp_dir
    test "cover-compiled module", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_cover

      source = """
      -module(compiled_erlang_test_cover).
      -export([run/0]).
      run() -> ok.
      """

      write_beam(source, module, tmp_dir)

      # Loads the module the way :cover does, without starting it for the whole VM.
      {:module, ^module} = :code.load_binary(module, :cover_compiled, compile_erlang(source))

      on_exit(fn ->
        :code.delete(module)
        :code.purge(module)
      end)

      beam_file = Path.join(tmp_dir, "#{module}.beam")

      assert :code.which(module) == :cover_compiled
      assert beam_path(module) == String.to_charlist(beam_file)
    end

    @tag :tmp_dir
    test "loaded module whose file is gone", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_gone

      write_beam(
        """
        -module(compiled_erlang_test_gone).
        -export([run/0]).
        run() -> ok.
        """,
        module,
        tmp_dir
      )

      {:module, ^module} = :code.load_file(module)

      on_exit(fn ->
        :code.delete(module)
        :code.purge(module)
      end)

      beam_file = Path.join(tmp_dir, "#{module}.beam")
      assert beam_path(module) == String.to_charlist(beam_file)

      File.rm!(beam_file)

      assert is_list(:code.which(module))
      assert beam_path(module) == nil
    end
  end

  describe "compiled?/2" do
    test "compiled function" do
      assert compiled?(info(:queue, @erlang_js_dir), {:in, 2})
    end

    test "skipped function" do
      refute compiled?(info(:lists, @erlang_js_dir), {:reverse, 2})
    end

    test "function the module doesn't define" do
      refute compiled?(info(:queue, @erlang_js_dir), {:nonexistent, 0})
    end

    test "function of a missing module" do
      refute compiled?(info(:compiled_erlang_test_nonexistent, @erlang_js_dir), {:run, 0})
    end
  end

  # A new module of the bytecode compiler has to join the list.
  test "compiler_modules/0" do
    {:ok, modules} = :application.get_key(:hologram, :modules)

    bytecode_modules =
      Enum.filter(modules, fn module ->
        module == Bytecode or String.starts_with?(inspect(module), "Hologram.Compiler.Bytecode.")
      end)

    assert Enum.sort(compiler_modules()) ==
             Enum.sort([
               CompiledErlang,
               FixedOptions,
               MFARunners,
               NativeRecord,
               Hologram.Regex,
               Hologram.Regex.AstFormat,
               Hologram.Regex.AutoPossessifier,
               Hologram.Regex.ClassFolding,
               Hologram.Regex.CrlfStarts,
               Hologram.Regex.LaterCharacter,
               Hologram.Regex.LookbehindCaptures,
               Hologram.Regex.LookbehindLengths,
               Hologram.Regex.MinimumLength,
               Hologram.Regex.NeededCharacter,
               Hologram.Regex.Parser,
               Hologram.Regex.RiskyLength,
               Hologram.Regex.TornStarts,
               OtpBehaviours,
               Policy,
               RegexUnicode,
               RegexUnicode.Names,
               ServerOnlyFunctions,
               StringUnicode,
               UnicodeDifferences,
               UnicodeRuns
               | bytecode_modules
             ])
  end

  describe "consolidated_beams/1" do
    test "lists the consolidated BEAM files when an Elixir module is given" do
      assert consolidated_beams([:lists, String]) == Reflection.list_consolidated_beams()
    end

    test "lists nothing when only Erlang modules are given" do
      assert consolidated_beams([:lists, :maps]) == %{}
    end
  end

  describe "digest/4" do
    setup %{tmp_dir: tmp_dir} = context do
      # Test-only: one module name per test.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = :"compiled_erlang_test_digest_#{context.line}"

      write_beam(
        """
        -module(#{module}).
        -export([run/0]).
        run() -> 1.
        """,
        module,
        tmp_dir
      )

      [js_dir: Path.join(tmp_dir, "js"), module: module]
    end

    @tag :tmp_dir
    test "stays the same when nothing changes", %{js_dir: js_dir, module: module} do
      digest = digest(module, [], js_dir)

      assert is_binary(digest)
      assert digest(module, [], js_dir) == digest
    end

    @tag :tmp_dir
    test "changes with the BEAM file", %{js_dir: js_dir, module: module, tmp_dir: tmp_dir} do
      digest = digest(module, [], js_dir)

      binary =
        compile_erlang("""
        -module(#{module}).
        -export([run/0]).
        run() -> 2.
        """)

      tmp_dir
      |> Path.join("#{module}.beam")
      |> File.write!(binary)

      assert digest(module, [], js_dir) != digest
    end

    @tag :tmp_dir
    test "changes with the ported functions, not with the rest of the port file", %{
      js_dir: js_dir,
      module: module,
      tmp_dir: tmp_dir
    } do
      no_port_digest = digest(module, [], js_dir)

      write_port("// Start run/0\n// End run/0\n", module, tmp_dir)
      port_digest = digest(module, [], js_dir)

      write_port("// Start run/0\n// changed\n// End run/0\n", module, tmp_dir)
      changed_port_digest = digest(module, [], js_dir)

      assert port_digest != no_port_digest
      assert changed_port_digest == port_digest
    end

    @tag :tmp_dir
    test "changes with the path of the BEAM file", %{
      js_dir: js_dir,
      module: module,
      tmp_dir: tmp_dir
    } do
      digest = digest(module, [], js_dir)

      other_dir = Path.join(tmp_dir, "other")
      File.mkdir_p!(other_dir)

      other_path = String.to_charlist(other_dir)
      true = :code.add_patha(other_path)
      on_exit(fn -> :code.del_path(other_path) end)

      tmp_dir
      |> Path.join("#{module}.beam")
      |> File.rename!(Path.join(other_dir, "#{module}.beam"))

      other_digest = digest(module, [], js_dir)

      assert is_binary(other_digest)
      assert other_digest != digest
    end

    @tag :tmp_dir
    test "covers the code of the compiler's modules, the OTP and Elixir versions and the pausable execution setting",
         %{js_dir: js_dir, module: module} do
      path = beam_path(module)

      beam_digest =
        path
        |> File.read!()
        |> :erlang.md5()

      compiler_digests = Enum.map(compiler_modules(), & &1.module_info(:md5))
      otp_version = {System.otp_release(), :erlang.system_info(:version)}

      expected =
        {path, beam_digest, [], [], [], compiler_digests, otp_version, System.version(), true,
         false}
        |> :erlang.term_to_binary([:deterministic, minor_version: 2])
        |> :erlang.md5()

      assert digest(module, [], js_dir) == expected
    end

    @tag :tmp_dir
    test "missing module", %{js_dir: js_dir} do
      assert digest(:compiled_erlang_test_nonexistent, [], js_dir) == {:missing, []}
    end

    @tag :tmp_dir
    test "changes with the default of a server-only attribute of an entity type the module names",
         %{js_dir: js_dir, tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_digest_default
      type = __MODULE__.DigestDefaultType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_builder(module, type, tmp_dir)
      %{digest: digest, named_types: named_types} = info(module, js_dir)

      compile_entity_type(type, ~s/default: "other-default", server_only: true/)

      assert digest(module, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "changes with the default of a server-only attribute of an entity type only a persisted attribute holds",
         %{js_dir: js_dir, tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_digest_attribute
      type = __MODULE__.DigestAttributeType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_attribute(module, type, tmp_dir)
      %{digest: digest, named_types: named_types} = info(module, js_dir)

      assert digest(module, named_types, js_dir) == digest

      compile_entity_type(type, ~s/default: "other-default", server_only: true/)

      assert digest(module, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "changes when an attribute of an entity type the module names becomes server-only", %{
      js_dir: js_dir,
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_digest_server_only
      type = __MODULE__.DigestServerOnlyType

      compile_entity_type(type, ~s/default: "token-default"/)
      write_struct_builder(module, type, tmp_dir)
      %{digest: digest, named_types: named_types} = info(module, js_dir)

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      assert digest(module, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "changes when an entity type the module names gains a field", %{
      js_dir: js_dir,
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_digest_new_field
      type = __MODULE__.DigestNewFieldType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_builder(module, type, tmp_dir)
      %{digest: digest, named_types: named_types} = info(module, js_dir)

      compile_entity_type(
        type,
        ~s/default: "token-default", server_only: true/,
        "attribute :note, :string"
      )

      assert digest(module, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "changes when a struct type the module names becomes an entity type with a server-only attribute",
         %{js_dir: js_dir, tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_digest_plain_type
      type = __MODULE__.DigestPlainType

      compile_plain_type(type)
      write_struct_builder(module, type, tmp_dir)
      %{digest: digest, named_types: named_types} = info(module, js_dir)

      assert digest(module, named_types, js_dir) == digest

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)

      assert digest(module, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "changes with the default of a server-only attribute of the entity type itself", %{
      js_dir: js_dir,
      tmp_dir: tmp_dir
    } do
      type = __MODULE__.DigestOwnType

      type
      |> compile_entity_type(~s/default: "token-default", server_only: true/)
      |> write_binary(type, tmp_dir)

      %{digest: digest, named_types: named_types} = info(type, js_dir)

      assert type in named_types
      assert digest(type, named_types, js_dir) == digest

      # These change the loaded type only, not its BEAM file.
      compile_entity_type(type, ~s/default: "other-default", server_only: true/)
      assert digest(type, named_types, js_dir) != digest

      compile_plain_type(type)
      assert digest(type, named_types, js_dir) != digest
    end

    @tag :tmp_dir
    test "covers the hidden values and the struct keys, in an order that doesn't depend on the VM",
         %{js_dir: js_dir, tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_digest_order
      type = __MODULE__.DigestOrderType

      # The VM creates the atom of token before the other two, but token sorts last.
      compile_entity_type(type, ~s/default: "token-default", server_only: true/, """
      attribute :digest_order_z, :string, default: "z-default", server_only: true
      attribute :digest_order_a, :string, default: "a-default", server_only: true
      """)

      write_struct_builder(module, type, tmp_dir)

      [{^type, defaults}] = hidden = ServerOnlyDefaults.list_hidden_of_types([type])

      # Without the option the order is the VM's own, so this test can tell the two apart.
      assert map_size(defaults) == 3

      assert :erlang.term_to_binary(defaults, minor_version: 2) !=
               :erlang.term_to_binary(defaults, [:deterministic, minor_version: 2])

      keys =
        type
        |> struct!()
        |> Map.keys()
        |> Enum.sort()

      path = beam_path(module)
      beam_digest = info(module, js_dir).beam_md5
      compiler_digests = Enum.map(compiler_modules(), & &1.module_info(:md5))
      otp_version = {System.otp_release(), :erlang.system_info(:version)}

      expected =
        {path, beam_digest, hidden, [{type, keys}], [], compiler_digests, otp_version,
         System.version(), true, false}
        |> :erlang.term_to_binary([:deterministic, minor_version: 2])
        |> :erlang.md5()

      assert digest(module, [type], js_dir) == expected
    end
  end

  describe "digest/4, Elixir modules" do
    test "covers the manually ported functions" do
      path = beam_path(String)
      beam_digest = info(String, @erlang_js_dir).beam_md5
      ported = Enum.sort(manually_ported_string_functions())
      compiler_digests = Enum.map(compiler_modules(), & &1.module_info(:md5))
      otp_version = {System.otp_release(), :erlang.system_info(:version)}

      expected =
        {path, beam_digest, [], [], ported, compiler_digests, otp_version, System.version(), true,
         true}
        |> :erlang.term_to_binary([:deterministic, minor_version: 2])
        |> :erlang.md5()

      assert ported != []
      assert digest(String, [], @erlang_js_dir) == expected
    end

    test "changes with the client stacktraces setting, unlike an Erlang module's" do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      Application.put_env(:hologram, :client_stacktraces, true)
      elixir_digest = digest(Protocol1, [], @erlang_js_dir)
      erlang_digest = digest(:lists, [], @erlang_js_dir)

      Application.put_env(:hologram, :client_stacktraces, false)
      assert digest(Protocol1, [], @erlang_js_dir) != elixir_digest
      assert digest(:lists, [], @erlang_js_dir) == erlang_digest
    end

    test "reads the given consolidated BEAM file" do
      own_path = own_beam_path(Protocol1)

      assert beam_path(Protocol1) != own_path

      digest = digest(Protocol1, [], @erlang_js_dir, %{Protocol1 => own_path})

      assert is_binary(digest)
      assert digest != digest(Protocol1, [], @erlang_js_dir)
    end

    test "falls back to the code path when the given consolidated BEAM file is gone" do
      assert digest(Protocol1, [], @erlang_js_dir, %{Protocol1 => ~c"/nonexistent/protocol.beam"}) ==
               digest(Protocol1, [], @erlang_js_dir)
    end

    @tag :tmp_dir
    test "changes when a consolidated protocol gets a new implementation", %{tmp_dir: tmp_dir} do
      take_consolidated_protocol_off_code_path(Protocol1)
      path = Path.join(tmp_dir, "#{Protocol1}.beam")
      consolidated_beams = %{Protocol1 => String.to_charlist(path)}

      [digest, other_digest] =
        for impls <- [[Any], [Any, Integer]] do
          {:ok, binary} = Protocol.consolidate(Protocol1, impls)
          File.write!(path, binary)

          digest(Protocol1, [], @erlang_js_dir, consolidated_beams)
        end

      assert is_binary(digest)
      assert other_digest != digest
    end
  end

  describe "hand_ported_functions/2" do
    test "module with ports" do
      result = hand_ported_functions(:lists, @erlang_js_dir)

      assert MapSet.member?(result, {:reverse, 2})
      assert MapSet.member?(result, {:member, 2})
      refute MapSet.member?(result, {:map, 2})
      refute MapSet.member?(result, {:nonexistent, 1})
    end

    test "module without a port file" do
      assert hand_ported_functions(:queue, @erlang_js_dir) == MapSet.new()
    end

    @tag :tmp_dir
    test "port file that can't be read", %{tmp_dir: tmp_dir} do
      tmp_dir
      |> Path.join("my_module.mjs")
      |> File.mkdir_p!()

      assert_raise File.Error, fn -> hand_ported_functions(:my_module, tmp_dir) end
    end

    @tag :tmp_dir
    test "functions and operators", %{tmp_dir: tmp_dir} do
      content = """
      const Erlang = {
        // Start map/2
        "map/2": (fun, list) => list,
        // End map/2
        // Deps: []

        // Start /=/2
        "/=/2": (left, right) => left,
        // End /=/2
        // Deps: []
      };
      """

      write_port(content, :my_module, tmp_dir)

      js_dir = Path.join(tmp_dir, "js")

      assert hand_ported_functions(:my_module, js_dir) ==
               MapSet.new(map: 2, "/=": 2)
    end

    # A marked function without code the renderer can extract would be neither compiled nor ported.
    test "every marked function has a port" do
      mfas = Framework.list_ported_erlang_funs(@erlang_js_dir)

      without_port =
        Enum.filter(mfas, fn {module, function, arity} ->
          Compiler.get_erlang_function_js(module, function, arity, @erlang_js_dir) == nil
        end)

      assert mfas != []
      assert without_port == []
    end
  end

  describe "info/3" do
    @tag :tmp_dir
    test "splits the functions into compiled ones with their calls and skipped ones", %{
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_info

      write_beam(
        """
        -module(compiled_erlang_test_info).
        -export([run/1, ported/1, native/0]).
        -nifs([native/0]).
        run(X) -> local(ported(X)).
        local(X) -> queue:in(X, queue:new()).
        ported(X) -> {X}.
        native() -> ok.
        """,
        module,
        tmp_dir
      )

      write_port("// Start ported/1\n// End ported/1\n", module, tmp_dir)
      js_dir = Path.join(tmp_dir, "js")

      info = info(module, js_dir)

      beam_file = Path.join(tmp_dir, "#{module}.beam")

      assert info.beam_path == String.to_charlist(beam_file)
      assert info.digest == digest(module, info.named_types, js_dir)
      refute info.records?
      assert info.skipped == MapSet.new(ported: 1, native: 0)

      assert MapSet.new(info.compiled, fn {function, _calls} -> function end) ==
               MapSet.new(local: 1, module_info: 0, module_info: 1, run: 1)

      assert info.compiled[{:run, 1}] == MapSet.new(local: {:local, 1}, local: {:ported, 1})
      assert info.compiled[{:local, 1}] == MapSet.new([{:queue, :in, 2}, {:queue, :new, 0}])

      assert Map.keys(info.pause_targets) == Map.keys(info.compiled)

      assert info.pause_targets[{:run, 1}] ==
               MapSet.new([{module, :local, 1}, {module, :ported, 1}])

      assert info.pause_targets[{:local, 1}] == MapSet.new([{:queue, :in, 2}, {:queue, :new, 0}])
    end

    if NativeRecord.supported?() do
      @tag :tmp_dir
      test "module that defines native records", %{tmp_dir: tmp_dir} do
        module = :compiled_erlang_test_records

        write_beam(
          """
          -module(compiled_erlang_test_records).
          -export([run/0]).
          -record #point{x = 0}.
          run() -> ok.
          """,
          module,
          tmp_dir
        )

        assert info(module, @erlang_js_dir).records?
      end
    end

    test "C functions are skipped, the others of their module are compiled" do
      info = info(:erlang, @erlang_js_dir)
      hand_ported = hand_ported_functions(:erlang, @erlang_js_dir)

      # Not ported, so only the C check can skip it.
      refute MapSet.member?(hand_ported, {:halt, 2})
      assert MapSet.member?(info.skipped, {:halt, 2})
      refute compiled?(info, {:halt, 2})

      assert compiled?(info, {:halt, 0})
    end

    test "only the hand ports of :unicode_util are skipped" do
      info = info(:unicode_util, @erlang_js_dir)

      # The second one is a helper of other ports, which the module doesn't define.
      assert info.skipped == MapSet.new(gc: 1, _starts_with_non_character: 1)
      refute compiled?(info, {:gc, 1})
      assert compiled?(info, {:cp, 1})
      assert compiled?(info, {:gc_h_lv_lvt, 3})
    end

    test "the table lookups of :unicode_util are compiled and call nothing" do
      info = info(:unicode_util, @erlang_js_dir)

      for function <- @table_functions do
        assert info.compiled[function] == MapSet.new()
        assert info.pause_targets[function] == MapSet.new()
      end
    end

    test "functions the compiler can't compile are skipped" do
      info = info(:re, @erlang_js_dir)

      # Implemented in C.
      assert MapSet.member?(info.skipped, {:internal_run, 4})
      assert compiled?(info, {:replace, 4})
    end

    @tag :tmp_dir
    test "module that builds a struct of an entity type with a server-only default", %{
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_info_entity
      type = __MODULE__.InfoType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_builder(module, type, tmp_dir)

      info = info(module, @erlang_js_dir)

      assert compiled?(info, {:build, 1})
      assert info.digest == digest(module, info.named_types, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "OTP callbacks of a module with an OTP behaviour", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_behaviour

      write_beam(
        """
        -module(#{module}).
        -behaviour(gen_server).
        -export([handle_call/3, handle_cast/2, init/1, start_link/0]).
        start_link() -> gen_server:start_link(#{module}, [], []).
        init(X) -> {ok, X}.
        handle_call(_, _, X) -> {reply, X, X}.
        handle_cast(_, X) -> {noreply, X}.
        terminate(_, X) -> X.
        """,
        module,
        tmp_dir
      )

      assert info(module, @erlang_js_dir).otp_callbacks == [
               handle_call: 3,
               handle_cast: 2,
               init: 1
             ]
    end

    @tag :tmp_dir
    test "OTP callbacks of a module that declares no OTP behaviour", %{tmp_dir: tmp_dir} do
      for {module, callbacks, code} <- [
            {:compiled_erlang_test_undeclared_server, [handle_call: 3, handle_cast: 2, init: 1],
             """
             -export([handle_call/3, handle_cast/2, helper/1, init/1]).
             handle_call(_, _, X) -> {reply, X, X}.
             handle_cast(_, X) -> {noreply, X}.
             """},
            {:compiled_erlang_test_undeclared_bridge, [init: 1, terminate: 2],
             """
             -export([helper/1, init/1, terminate/2]).
             terminate(_, X) -> X.
             """},
            {:compiled_erlang_test_undeclared_handler, [handle_call: 2, handle_event: 2, init: 1],
             """
             -export([handle_call/2, handle_event/2, helper/1, init/1]).
             handle_call(_, X) -> {ok, X, X}.
             handle_event(_, X) -> {ok, X}.
             """}
          ] do
        write_beam(
          """
          -module(#{module}).
          #{code}
          helper(X) -> X.
          init(X) -> {ok, X}.
          """,
          module,
          tmp_dir
        )

        assert {module, info(module, @erlang_js_dir).otp_callbacks} == {module, callbacks}
      end
    end

    @tag :tmp_dir
    test "OTP callbacks of a gen_statem module, declared or not", %{tmp_dir: tmp_dir} do
      for {module, attribute} <- [
            compiled_erlang_test_declared_statem: "-behaviour(gen_statem).",
            compiled_erlang_test_undeclared_statem: "",
            compiled_erlang_test_other_behaviour_statem: "-behaviour(my_behaviour)."
          ] do
        write_beam(
          """
          -module(#{module}).
          #{attribute}
          -export([callback_mode/0, helper/1, ready/3]).
          callback_mode() -> state_functions.
          helper(X) -> X.
          ready(_, _, _) -> keep_state_and_data.
          """,
          module,
          tmp_dir
        )

        assert {module, info(module, @erlang_js_dir).otp_callbacks} ==
                 {module, [callback_mode: 0, ready: 3]}
      end
    end

    @tag :tmp_dir
    test "OTP callbacks of a gen_fsm module that lacks handle_sync_event/4", %{tmp_dir: tmp_dir} do
      for {module, attribute, callbacks} <- [
            {:compiled_erlang_test_behaviour_fsm, "-behaviour(gen_fsm).", [idle: 2, init: 1]},
            {:compiled_erlang_test_behavior_fsm, "-behavior(gen_fsm).", [idle: 2, init: 1]},
            {:compiled_erlang_test_undeclared_fsm, "", [init: 1]}
          ] do
        write_beam(
          """
          -module(#{module}).
          #{attribute}
          -export([helper/1, idle/2, init/1]).
          helper(X) -> X.
          idle(_, X) -> {next_state, idle, X}.
          init(X) -> {ok, idle, X}.
          """,
          module,
          tmp_dir
        )

        assert {module, info(module, @erlang_js_dir).otp_callbacks} == {module, callbacks}
      end
    end

    @tag :tmp_dir
    test "no OTP callbacks of a module with no exported callback_mode/0", %{tmp_dir: tmp_dir} do
      for {module, code} <- [
            compiled_erlang_test_callback_mode_1:
              "-export([callback_mode/1, ready/3]).\ncallback_mode(_) -> state_functions.",
            compiled_erlang_test_private_callback_mode:
              "-export([f/0, ready/3]).\nf() -> callback_mode().\ncallback_mode() -> state_functions."
          ] do
        write_beam(
          """
          -module(#{module}).
          #{code}
          ready(_, _, _) -> keep_state_and_data.
          """,
          module,
          tmp_dir
        )

        assert {module, info(module, @erlang_js_dir).otp_callbacks} == {module, []}
      end
    end

    @tag :tmp_dir
    test "OTP callbacks of an Elixir module that declares no OTP behaviour", %{tmp_dir: tmp_dir} do
      for {module, callbacks, code} <- [
            {CompiledErlangTestUndeclaredServer, [handle_call: 3, init: 1],
             """
             -export([handle_call/3, helper/1, init/1]).
             handle_call(_, _, X) -> {reply, X, X}.
             helper(X) -> X.
             init(X) -> {ok, X}.
             """},
            {CompiledErlangTestUndeclaredStatem, [callback_mode: 0, ready: 3],
             """
             -export([callback_mode/0, ready/3]).
             callback_mode() -> state_functions.
             ready(_, _, _) -> keep_state_and_data.
             """}
          ] do
        write_beam("-module('#{module}').\n#{code}", module, tmp_dir)

        assert {module, info(module, @erlang_js_dir).otp_callbacks} == {module, callbacks}
      end
    end

    @tag :tmp_dir
    test "no server handlers of a page among its OTP callbacks", %{tmp_dir: tmp_dir} do
      module = CompiledErlangTestPageStatem

      write_beam(
        """
        -module('#{module}').
        -behaviour('Elixir.Hologram.Page').
        -export([callback_mode/0, command/3, init/3, ready/3]).
        callback_mode() -> state_functions.
        command(_, _, X) -> X.
        init(_, X, _) -> X.
        ready(_, _, _) -> keep_state_and_data.
        """,
        module,
        tmp_dir
      )

      assert info(module, @erlang_js_dir).otp_callbacks == [callback_mode: 0, ready: 3]
    end

    test "no OTP callbacks of a module that exports none" do
      assert info(:lists, @erlang_js_dir).otp_callbacks == []
    end

    @tag :tmp_dir
    test "exports of a module", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_undefined_handler

      write_beam(
        """
        -module(#{module}).
        -export(['$handle_undefined_function'/2, f/1]).
        '$handle_undefined_function'(_, _) -> ok.
        f(X) -> priv(X).
        priv(X) -> X.
        """,
        module,
        tmp_dir
      )

      assert info(module, @erlang_js_dir).exports ==
               MapSet.new("$handle_undefined_function": 2, f: 1, module_info: 0, module_info: 1)
    end

    @tag :skip_on_windows
    test "MD5 and stamp of an old BEAM file" do
      info = info(:lists, @erlang_js_dir)

      assert info.beam_md5 == file_md5(info.beam_path)
      assert info.beam_stamp == file_stamp(info.beam_path)
    end

    @tag :tmp_dir
    test "no stamp of a BEAM file just written", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_info_new_file
      write_beam(run_source(module, 1), module, tmp_dir)
      path = Path.join(tmp_dir, "#{module}.beam")
      make_too_new(path)

      info = info(module, @erlang_js_dir)

      assert info.beam_md5 == file_md5(path)
      assert info.beam_stamp == nil
    end

    test "missing module" do
      assert info(:compiled_erlang_test_nonexistent, @erlang_js_dir) == %{
               beam_md5: nil,
               beam_path: nil,
               beam_stamp: nil,
               compiled: %{},
               digest: {:missing, []},
               exports: MapSet.new(),
               named_types: [],
               otp_callbacks: [],
               pause_targets: %{},
               records?: false,
               skipped: MapSet.new()
             }
    end

    @tag :tmp_dir
    test "hand ports of a missing module, and of functions a module doesn't define", %{
      tmp_dir: tmp_dir
    } do
      module = :compiled_erlang_test_ported_only
      port = "// Start run/1\n// End run/1\n// Deps: []\n"

      tmp_dir
      |> Path.join("#{module}.mjs")
      |> File.write!(port)

      info = info(module, tmp_dir)
      assert info.digest == {:missing, [run: 1]}
      assert info.skipped == MapSet.new(run: 1)

      refute function_exported?(:io, :_ansi_style_to_css, 1)
      assert {:_ansi_style_to_css, 1} in info(:io, @erlang_js_dir).skipped
    end
  end

  describe "info/3, Elixir modules" do
    @tag :tmp_dir
    test "lists the struct types the module names", %{tmp_dir: tmp_dir} do
      module = :compiled_erlang_test_info_named_types
      type = __MODULE__.InfoNamedType

      compile_plain_type(type)
      write_struct_builder(module, type, tmp_dir)

      assert info(module, @erlang_js_dir).named_types == [type]
    end

    test "lists a manually ported function as compiled and skipped, with no pause targets" do
      info = info(String, @erlang_js_dir)
      ported = manually_ported_string_functions()

      assert {:trim, 1} in ported
      assert info.digest == digest(String, info.named_types, @erlang_js_dir)

      for function <- ported do
        assert compiled?(info, function)
        assert MapSet.member?(info.skipped, function)
        refute Map.has_key?(info.pause_targets, function)
      end

      assert {:local, {:trim_leading, 1}} in info.compiled[{:trim, 1}]
    end

    test "lists a function only the server can run as compiled and skipped, with no pause targets" do
      info = info(EctoRepo, @erlang_js_dir)

      for function <- [all: 1, all: 2, query: 3, start_link: 1] do
        assert compiled?(info, function)
        assert MapSet.member?(info.skipped, function)
        refute Map.has_key?(info.pause_targets, function)
      end

      assert {:local, {:all, 2}} in info.compiled[{:all, 1}]

      for function <- [config: 0, start_for_test!: 1] do
        assert compiled?(info, function)
        refute MapSet.member?(info.skipped, function)
        assert Map.has_key?(info.pause_targets, function)
      end
    end

    test "lists the other functions as either compiled or skipped" do
      info = info(String, @erlang_js_dir)

      compiled =
        info.compiled
        |> Map.keys()
        |> MapSet.new()

      assert MapSet.intersection(compiled, info.skipped) == manually_ported_string_functions()
      assert compiled?(info, {:split, 2})
      assert Map.has_key?(info.pause_targets, {:split, 2})
    end

    test "reads the given consolidated BEAM file" do
      own_path = own_beam_path(Protocol1)
      consolidated_beams = %{Protocol1 => own_path}

      info = info(Protocol1, @erlang_js_dir, consolidated_beams)

      assert info.beam_path == own_path

      assert info.digest ==
               digest(Protocol1, info.named_types, @erlang_js_dir, consolidated_beams)

      # Only the dispatcher that isn't consolidated looks for an implementation that doesn't exist.
      consolidated_info = info(Protocol1, @erlang_js_dir)
      impl = {:module, Protocol1.Atom}

      assert impl in info.compiled[{:impl_for, 1}]
      refute impl in consolidated_info.compiled[{:impl_for, 1}]
    end

    test "falls back to the code path when the given consolidated BEAM file is gone" do
      consolidated_beams = %{Protocol1 => ~c"/nonexistent/protocol.beam"}

      info = info(Protocol1, @erlang_js_dir, consolidated_beams)
      code_path_info = info(Protocol1, @erlang_js_dir)

      # The stamp goes from nil to a value as the file ages.
      assert %{info | beam_stamp: nil} == %{code_path_info | beam_stamp: nil}
    end
  end

  describe "list_changed/2" do
    setup context do
      # Test-only: one module name per test.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      [module: :"compiled_erlang_test_list_changed_#{context.line}"]
    end

    @tag :tmp_dir
    test "leaves out the unchanged modules, also a missing one", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      type = __MODULE__.ListChangedUnchangedType
      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_builder(module, type, tmp_dir)

      entries =
        Map.new(
          [:lists, :compiled_erlang_test_nonexistent, module],
          &{&1, info(&1, @erlang_js_dir)}
        )

      assert type in entries[module].named_types
      assert {[], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "lists a missing module that got a hand port", %{module: module, tmp_dir: tmp_dir} do
      entries = %{module => info(module, tmp_dir)}
      assert {[], _new_stamps} = list_changed(entries, tmp_dir)

      tmp_dir
      |> Path.join("#{module}.mjs")
      |> File.write!("// Start run/1\n// End run/1\n// Deps: []\n")

      assert {[^module], _new_stamps} = list_changed(entries, tmp_dir)
      assert digest(module, [], tmp_dir) == {:missing, [run: 1]}
    end

    @tag :tmp_dir
    test "lists the edited, the removed and the returned modules, sorted", %{tmp_dir: tmp_dir} do
      edited = :compiled_erlang_test_list_changed_edited
      removed = :compiled_erlang_test_list_changed_a_removed
      returned = :compiled_erlang_test_list_changed_z_returned

      for module <- [edited, removed], do: write_beam(run_source(module, 1), module, tmp_dir)

      entries = Map.new([returned, edited, removed, :lists], &{&1, info(&1, tmp_dir)})

      assert entries[returned].digest == {:missing, []}

      write_beam(run_source(edited, 2), edited, tmp_dir)
      write_beam(run_source(returned, 1), returned, tmp_dir)

      tmp_dir
      |> Path.join("#{removed}.beam")
      |> File.rm!()

      assert {[^removed, ^edited, ^returned], _new_stamps} = list_changed(entries, tmp_dir)
    end

    @tag :tmp_dir
    test "lists a module that names another type now", %{module: module, tmp_dir: tmp_dir} do
      type = __MODULE__.ListChangedOldType
      other_type = __MODULE__.ListChangedOtherType

      for type <- [type, other_type] do
        compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      end

      # Compiled before the first BEAM is on the code path, where the compiler would find the module
      # and warn about redefining it.
      other_binary = compile_struct_builder(module, other_type)

      write_struct_builder(module, type, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}

      refute other_type in entries[module].named_types

      write_binary(other_binary, module, tmp_dir)

      assert {[^module], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "lists only the modules that name a changed type", %{module: module, tmp_dir: tmp_dir} do
      type = __MODULE__.ListChangedNamedType
      other_type = __MODULE__.ListChangedUnnamedType
      other_module = :compiled_erlang_test_list_changed_other

      for type <- [type, other_type] do
        compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      end

      write_struct_builder(module, type, tmp_dir)
      write_struct_builder(other_module, other_type, tmp_dir)

      entries = Map.new([module, other_module], &{&1, info(&1, @erlang_js_dir)})

      compile_entity_type(type, ~s/default: "other-default", server_only: true/)

      assert {[^module], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "lists a module that names a changed type only in a persisted attribute", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      type = __MODULE__.ListChangedAttributeType

      compile_entity_type(type, ~s/default: "token-default", server_only: true/)
      write_struct_attribute(module, type, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}

      assert {[], _new_stamps} = list_changed(entries, @erlang_js_dir)

      compile_entity_type(type, ~s/default: "other-default", server_only: true/)

      assert {[^module], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    test "lists the modules a changed setting counts for" do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      Application.put_env(:hologram, :client_stacktraces, true)
      entries = Map.new([Protocol1, :lists], &{&1, info(&1, @erlang_js_dir)})

      Application.put_env(:hologram, :client_stacktraces, false)

      assert {[Protocol1], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "lists a module whose new BEAM file has no debug info", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      binary = compile_source(module, "def run, do: 1")
      write_binary(binary, module, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}

      {:ok, {^module, stripped_binary}} = :beam_lib.strip(binary)
      write_binary(stripped_binary, module, tmp_dir)

      assert {[^module], _new_stamps} = list_changed(entries, @erlang_js_dir)

      assert_raise Hologram.CompileError, ~r/has no debug info/, fn ->
        info(module, @erlang_js_dir)
      end
    end

    @tag :tmp_dir
    test "leaves out a module whose new BEAM file differs only in the type signatures", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      binary = compile_source(module, "def run, do: 1")
      other_binary = replace_chunk(binary, ~c"ExCk", &(&1 <> "other"))
      assert other_binary != binary

      write_binary(binary, module, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}
      write_binary(other_binary, module, tmp_dir)

      assert {[], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "leaves out a module whose new BEAM file has the same debug info written in another way",
         %{module: module, tmp_dir: tmp_dir} do
      binary = compile_source(module, "def run, do: 1")

      # Elixir writes it compressed.
      other_binary =
        replace_chunk(binary, ~c"Dbgi", fn data ->
          data
          |> :erlang.binary_to_term()
          |> :erlang.term_to_binary()
        end)

      assert other_binary != binary

      write_binary(binary, module, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}
      write_binary(other_binary, module, tmp_dir)

      assert {[], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :tmp_dir
    test "lists a module whose new BEAM file is damaged", %{module: module, tmp_dir: tmp_dir} do
      binary = compile_source(module, "def run, do: 1")
      write_binary(binary, module, tmp_dir)
      entries = %{module => info(module, @erlang_js_dir)}

      cut_binary = binary_part(binary, 0, div(byte_size(binary), 2))

      # Raises in :beam_lib, which returns an error for the cut one.
      bad_atoms_binary =
        replace_chunk(binary, ~c"AtU8", &:binary.copy(<<0xFF>>, byte_size(&1)))

      for damaged_binary <- [cut_binary, bad_atoms_binary] do
        write_binary(damaged_binary, module, tmp_dir)

        assert {[^module], _new_stamps} = list_changed(entries, @erlang_js_dir)
      end
    end

    test "reads a protocol's consolidated BEAM file while its dir is off the code path" do
      entries = %{Protocol1 => info(Protocol1, @erlang_js_dir)}
      take_consolidated_protocol_off_code_path(Protocol1)

      assert beam_path(Protocol1) == own_beam_path(Protocol1)
      assert {[], _new_stamps} = list_changed(entries, @erlang_js_dir)
    end

    @tag :skip_on_windows
    test "doesn't read a BEAM file whose stamp is the kept one" do
      info = info(:lists, @erlang_js_dir)

      assert list_changed(%{lists: info}, @erlang_js_dir) == {[], %{}}

      # Listed only when the kept MD5 is used.
      entries = %{lists: %{info | beam_md5: "other_md5"}}
      assert list_changed(entries, @erlang_js_dir) == {[:lists], %{}}
    end

    @tag :skip_on_windows
    test "gives the new stamp of an unchanged module whose stamp moved or that had none" do
      info = info(:lists, @erlang_js_dir)
      {ctime, inode, mtime, size} = info.beam_stamp

      for kept_stamp <- [{ctime - 1, inode, mtime, size}, nil] do
        entries = %{lists: %{info | beam_stamp: kept_stamp}}

        assert list_changed(entries, @erlang_js_dir) == {[], %{lists: info.beam_stamp}}
      end
    end

    @tag :tmp_dir
    test "gives no stamp of a BEAM file that is too new", %{module: module, tmp_dir: tmp_dir} do
      write_beam(run_source(module, 1), module, tmp_dir)

      tmp_dir
      |> Path.join("#{module}.beam")
      |> make_too_new()

      entries = %{module => %{info(module, @erlang_js_dir) | beam_stamp: nil}}

      assert list_changed(entries, @erlang_js_dir) == {[], %{}}
    end

    @tag :skip_on_windows
    @tag :tmp_dir
    test "lists a module edited with its size kept and its mtime set back", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      path = Path.join(tmp_dir, "#{module}.beam")
      [binary, other_binary] = Enum.map([1, 2], &compile_erlang(run_source(module, &1)))
      assert byte_size(binary) == byte_size(other_binary)

      write_binary(binary, module, tmp_dir)
      {ctime, _inode, mtime, _size} = stamp = file_stamp(path)
      entries = %{module => %{info(module, @erlang_js_dir) | beam_stamp: stamp}}

      wait_for_later_ctime(ctime)
      write_binary(other_binary, module, tmp_dir)
      File.touch!(path, mtime)

      assert list_changed(entries, @erlang_js_dir) == {[module], %{}}
    end

    @tag :skip_on_windows
    @tag :tmp_dir
    test "lists a module whose BEAM file was replaced by a rename", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      path = Path.join(tmp_dir, "#{module}.beam")
      other_path = Path.join(tmp_dir, "other.beam")
      [binary, other_binary] = Enum.map([1, 2], &compile_erlang(run_source(module, &1)))

      write_binary(binary, module, tmp_dir)
      File.write!(other_path, other_binary)
      {_ctime, inode, mtime, size} = file_stamp(path)
      info = info(module, @erlang_js_dir)

      File.rename!(other_path, path)
      File.touch!(path, mtime)

      # The ctime a rename in the same second leaves, so that only the inode tells the files apart.
      {ctime, _inode, ^mtime, ^size} = file_stamp(path)
      entries = %{module => %{info | beam_stamp: {ctime, inode, mtime, size}}}

      assert list_changed(entries, @erlang_js_dir) == {[module], %{}}
    end

    test "no modules" do
      assert list_changed(%{}, "/nonexistent") == {[], %{}}
    end

    @tag :tmp_dir
    test "finds a BEAM file added to a cached code path directory", %{
      module: module,
      tmp_dir: tmp_dir
    } do
      path = String.to_charlist(tmp_dir)

      true = :code.add_patha(path, :cache)
      on_exit(fn -> :code.del_path(path) end)

      # The first lookup lists the directory.
      entries = %{module => info(module, tmp_dir)}
      assert {[], _new_stamps} = list_changed(entries, tmp_dir)
      assert digest(module, [], tmp_dir) == {:missing, []}

      binary =
        compile_erlang("""
        -module(#{module}).
        -export([run/0]).
        run() -> 1.
        """)

      tmp_dir
      |> Path.join("#{module}.beam")
      |> File.write!(binary)

      assert digest(module, [], tmp_dir) == {:missing, []}
      assert {[^module], _new_stamps} = list_changed(entries, tmp_dir)
    end
  end

  describe "missing?/1" do
    test "info of a module with no BEAM file" do
      info = info(:compiled_erlang_test_nonexistent, @erlang_js_dir)
      assert missing?(info)
    end

    test "info of a module with a BEAM file" do
      info = info(:lists, @erlang_js_dir)
      refute missing?(info)
    end

    test "info of an unlisted module" do
      info = unlisted_info(Protocol1, @erlang_js_dir)
      refute missing?(info)
    end
  end

  describe "undefined_handler_exports/1" do
    test "module that exports an undefined function handler" do
      exports = MapSet.new("$handle_undefined_function": 2, f: 1)

      assert undefined_handler_exports(%{exports: exports}) == exports
    end

    @tag :tmp_dir
    test "module whose undefined function handler is private or has another arity",
         %{tmp_dir: tmp_dir} do
      for {module, code} <- [
            compiled_erlang_test_private_undefined_handler:
              "-export([f/0]).\nf() -> '$handle_undefined_function'(a, []).\n'$handle_undefined_function'(_, _) -> ok.",
            compiled_erlang_test_undefined_handler_1:
              "-export(['$handle_undefined_function'/1]).\n'$handle_undefined_function'(_) -> ok."
          ] do
        write_beam("-module(#{module}).\n#{code}", module, tmp_dir)

        info = info(module, @erlang_js_dir)
        assert {module, undefined_handler_exports(info)} == {module, nil}
      end
    end

    test "module without the handler" do
      assert :lists
             |> info(@erlang_js_dir)
             |> undefined_handler_exports() == nil
    end
  end

  describe "unlisted?/1" do
    test "info of an unlisted module" do
      info = unlisted_info(Protocol1, @erlang_js_dir)
      assert unlisted?(info)
    end

    test "info with the module's functions" do
      info = info(Protocol1, @erlang_js_dir)
      refute unlisted?(info)
    end
  end

  describe "unlisted_info/3" do
    test "lists no functions and has the module's digest and BEAM file" do
      info = unlisted_info(Protocol1, @erlang_js_dir)
      full_info = info(Protocol1, @erlang_js_dir)

      assert info.beam_md5 == full_info.beam_md5
      assert info.beam_path == full_info.beam_path

      assert info.compiled == %{}
      assert info.skipped == MapSet.new()
      assert info.digest == digest(Protocol1, [], @erlang_js_dir)

      assert {[], _new_stamps} = list_changed(%{Protocol1 => info}, @erlang_js_dir)
    end

    test "is the info of a missing module when there's no BEAM file" do
      module = Hologram.Test.Fixtures.Compiler.NotExisting
      assert unlisted_info(module, @erlang_js_dir) == info(module, @erlang_js_dir)
    end
  end
end
