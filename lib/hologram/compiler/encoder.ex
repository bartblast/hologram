defmodule Hologram.Compiler.Encoder do
  @moduledoc false

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  # The only characters a term's text cannot carry into the JavaScript this module emits.
  # Everything else - tabs, other control chars, non-printable and astral Unicode - is legal
  # inside a string literal and inside a script element, and travels as itself.
  #
  #   \\   would eat the character after it
  #   "    would close the literal
  #   \n   and \r are not allowed inside a literal at all
  #   NUL  is rewritten to U+FFFD by the HTML parser inside script data
  #   <    so that "</script" can never form in a page's inline script
  #
  # A binary that is not valid UTF-8 is not escaped at all: a string literal is read back as
  # text, so such bytes have no spelling in one, and the binary travels as hex instead - see
  # encode_bytes/1.
  @escapable_chars [<<0>>, "\n", "\r", "\"", "<", "\\"]

  # A compiled pattern holds a reference, which no module attribute can carry, and compiling one
  # costs more than escaping a short atom. So it is built once and kept where every process can
  # read it.
  @escapable_chars_pattern_key {__MODULE__, :escapable_chars_pattern}

  # The literal sets of the code being encoded, each list of literals with the number its set
  # got, kept in the process dictionary: a set is declared once, in front of the code that uses
  # it, and the place that needs one is deep inside that code.
  @literal_sets_key {__MODULE__, :literal_sets}

  # The function clauses whose variables were counted, each with the ones that occur in it once,
  # latest first, kept in the process dictionary: every integer segment of a clause asks for them,
  # and counting walks the whole clause.
  @unused_variables_key {__MODULE__, :unused_variables}

  # Looked up at every call site in waiting code, so they're maps built once at compile time.
  @async_ported_erlang_mfas Map.new(CallGraph.async_ported_erlang_mfas(), &{&1, true})
  @manually_ported_elixir_mfas Map.new(CallGraph.manually_ported_elixir_mfas(), &{&1, true})

  @doc """
  Encodes Elixir or Erlang alias as JavaScript class name.

  ## Examples

      iex> encode_as_class_name(Aaa.Bbb.Ccc)
      "Elixir_Aaa_Bbb_Ccc"

      iex> encode_as_class_name(:erlang)
      "Erlang"

      iex> encode_as_class_name(:aaa_bbb)
      "Erlang_Aaa_Bbb"

      iex> encode_as_class_name(:"my-mod")
      "Erlang$my$2d$mod"
  """
  # Gives every module a distinct name that is a valid JS identifier, the same one the client
  # computes. Interpreter.moduleJsName() in assets/js/interpreter.mjs must stay in step with it.
  @spec encode_as_class_name(module | atom) :: String.t()
  def encode_as_class_name(alias_atom)

  def encode_as_class_name(:erlang), do: "Erlang"

  def encode_as_class_name(alias_atom) do
    name = Atom.to_string(alias_atom)

    case name do
      "Elixir." <> rest ->
        segments = String.split(rest, ".")

        if Enum.all?(segments, &simple_elixir_segment?/1) do
          "Elixir_" <> Enum.join(segments, "_")
        else
          "Elixir$" <> escape_module_name(rest)
        end

      <<first, _rest::binary>> when first in ?a..?z ->
        segments = String.split(name, "_")

        if Enum.all?(segments, &simple_erlang_segment?/1) do
          "Erlang_" <> Enum.map_join(segments, "_", &capitalize_ascii/1)
        else
          "Erlang$" <> escape_module_name(name)
        end

      _name ->
        "Erlang$" <> escape_module_name(name)
    end
  end

  @doc """
  Encodes a reference to the given module's JavaScript class, made in the code of the given
  module. A module the client doesn't have has no class global, so a reference to any module
  other than :erlang and the one the code belongs to, which the client always has, falls back
  to Interpreter.missingModule(), whose functions raise undef.

  ## Examples

      iex> encode_module_ref(:erlang, Aaa.Bbb)
      "Erlang"

      iex> encode_module_ref(Aaa.Bbb, Aaa.Bbb)
      "Elixir_Aaa_Bbb"

      iex> encode_module_ref(Aaa.Ccc, Aaa.Bbb)
      ~S|(globalThis.Elixir_Aaa_Ccc ?? Interpreter.missingModule("Elixir.Aaa.Ccc"))|
  """
  @spec encode_module_ref(module | atom, module | atom | nil) :: String.t()
  def encode_module_ref(module, current_module)

  def encode_module_ref(module, module), do: encode_as_class_name(module)

  def encode_module_ref(:erlang, _current_module), do: "Erlang"

  def encode_module_ref(module, _current_module) do
    class = encode_as_class_name(module)

    "(globalThis.#{class} ?? Interpreter.missingModule(#{encode_as_string(Atom.to_string(module))}))"
  end

  @doc """
  Encodes the given string as a JavaScript string literal that can be printed into a script
  element: the quotes and backslashes a literal cannot hold raw, the line breaks it cannot span,
  and the `<` that could spell the closing tag of the element around it are escaped.

  ## Examples

      iex> encode_as_string(~S|a"b\\c</script>|)
      ~S|"a\\"b\\\\c\\u{3C}/script>"|
  """
  @spec encode_as_string(String.t()) :: String.t()
  def encode_as_string(str) do
    encode_as_string(str, true)
  end

  @doc """
  Generates the interpreter registration statement carrying the clause heads of
  the given manually ported Elixir function.

  A manually ported function has no encoded clauses of its own, so its raise
  sites have nothing to report attempted clauses from - this registers the
  heads the server would blame, without their bodies.

  ## Examples

      iex> encode_elixir_function_clause_heads("Code", :ensure_compiled, 1, :public, clauses, context)
      "Interpreter.defineFunctionClauseHeads(\"Code\", \"ensure_compiled\", 1, \"public\", [...]);"
  """
  @spec encode_elixir_function_clause_heads(
          String.t(),
          atom,
          non_neg_integer,
          :public | :private,
          list(IR.FunctionClause.t()),
          Context.t()
        ) :: String.t()
  def encode_elixir_function_clause_heads(
        module_name,
        function,
        arity,
        visibility,
        clauses,
        context
      ) do
    heads_js = encode_as_array(clauses, context, &encode_clause_head/2)

    declare_literal_sets(
      ~s/Interpreter.defineFunctionClauseHeads(#{encode_as_string(module_name, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity}, "#{visibility}", #{heads_js});/,
      context
    )
  after
    # Taken out whatever happens, so nothing collected on the way outlives the statement.
    Process.delete(@literal_sets_key)
    Process.delete(@unused_variables_key)
  end

  @doc """
  Generates the interpreter function definition JavaScript statement for the async version of the
  given ported Erlang function, the one waiting code calls (see
  `Hologram.Compiler.CallGraph.async_ported_erlang_mfas/0`).

  Raises if the function has no async version.

  ## Examples

      iex> encode_async_erlang_function(:lists, :map, 2, "/path/to/erlang")
      "Interpreter.defineAsyncErlangFunction(\\"lists\\", \\"map\\", 2, async (fun, list) => { ... });"
  """
  @spec encode_async_erlang_function(module, atom, integer, String.t()) :: String.t()
  def encode_async_erlang_function(module, function, arity, erlang_js_dir) do
    case Compiler.get_async_erlang_function_js(module, function, arity, erlang_js_dir) do
      nil ->
        raise ArgumentError,
              "no async version of :#{module}.#{function}/#{arity} in #{erlang_js_dir}"

      js_code ->
        normalized_js_code = StringUtils.normalize_newlines(js_code)

        ~s/Interpreter.defineAsyncErlangFunction(#{encode_as_string(module, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity}, #{normalized_js_code});/
    end
  end

  @doc """
  Generates interpreter function definition JavaScript statement for the given ported Erlang function.

  If the function is implemented (has corresponding JavaScript code), wraps it in `Interpreter.defineErlangFunction`.
  If the function is not implemented, generates `Interpreter.defineNotImplementedErlangFunction`.

  ## Examples

      iex> encode_erlang_function(:erlang, :+, 2, "/path/to/erlang")
      "Interpreter.defineErlangFunction(\\"erlang\\", \\"+\\", 2, (left, right) => { ... });"

      iex> encode_erlang_function(:erlang, :not_implemented, 2, "/path/to/erlang")
      "Interpreter.defineNotImplementedErlangFunction(\\"erlang\\", \\"not_implemented\\", 2);"
  """
  @spec encode_erlang_function(module, atom, integer, String.t()) :: String.t()
  def encode_erlang_function(module, function, arity, erlang_js_dir) do
    js_code = Compiler.get_erlang_function_js(module, function, arity, erlang_js_dir)

    if js_code do
      normalized_js_code = StringUtils.normalize_newlines(js_code)

      ~s/Interpreter.defineErlangFunction(#{encode_as_string(module, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity}, #{normalized_js_code});/
    else
      ~s/Interpreter.defineNotImplementedErlangFunction(#{encode_as_string(module, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity});/
    end
  end

  @doc """
  Encodes a remote call made from waiting code, given the JavaScript of the callee's module ref,
  the callee's MFA, the JavaScript of the args and the build's async set:

  1. a function in the async set is awaited, called the plain way, since that's its only version
  2. an Elixir function that isn't manually ported, or an Erlang function with an async port, is
     awaited through its waiting version, keyed "<fun>@async/<arity>"
  3. another Erlang function outside the `:erlang` module is awaited through what
     `Interpreter.waitingFunction()` finds at run time: its waiting copy when it is a compiled
     function that has one, else the function itself
  4. anything else, like a manually ported Elixir function or an `:erlang` function, is called the
     plain way

  ## Examples

      iex> encode_waiting_remote_call("Erlang_Lists", {:lists, :reverse, 1}, "x", MapSet.new())
      ~s|(await Interpreter.waitingFunction(Erlang_Lists, "reverse", 1)(x))|
  """
  @spec encode_waiting_remote_call(String.t(), mfa, String.t(), MapSet.t(mfa)) :: String.t()
  def encode_waiting_remote_call(class_js, {module, function, arity} = mfa, args_js, async_mfas) do
    function_name = Atom.to_string(function)

    cond do
      MapSet.member?(async_mfas, mfa) ->
        key_js = encode_as_string(function_name <> "/#{arity}", true)
        "(await #{class_js}[#{key_js}](#{args_js}))"

      waiting_version?(mfa) ->
        key_js = encode_as_string(function_name <> "@async/#{arity}", true)
        "(await #{class_js}[#{key_js}](#{args_js}))"

      module != :erlang and not Reflection.alias?(module) ->
        function_js = encode_as_string(function_name, true)

        "(await Interpreter.waitingFunction(#{class_js}, #{function_js}, #{arity})(#{args_js}))"

      true ->
        key_js = encode_as_string(function_name <> "/#{arity}", true)
        "#{class_js}[#{key_js}](#{args_js})"
    end
  end

  @doc """
  Encodes the IR of a param or a guard to JavaScript source code.

  ## Examples

      iex> ir = %IR.ListType{
      ...>   data: [
      ...>     %IR.IntegerType{value: 1},
      ...>     %IR.AtomType{value: :abc}
      ...>   ]
      ...> }
      iex> encode_ir(ir, %Context{})
      "Type.list([Type.integer(1n), Type.atom(\"abc\")])"
  """
  @spec encode_ir(IR.t(), Context.t()) :: String.t()
  def encode_ir(ir, context)

  def encode_ir(%IR.AtomType{value: value}, _context) do
    encode_primitive_type(:atom, value, true)
  end

  # See: https://hexdocs.pm/elixir/Kernel.SpecialForms.html#%3C%3C%3E%3E/1
  def encode_ir(
        %IR.BitstringSegment{value: %IR.StringType{value: value}, modifiers: modifiers},
        context
      ) do
    # Text goes as a string; bytes that are not text go as a bitstring, which the client splices
    # in whole. See encode_bytes/1.
    value_str =
      if String.valid?(value) do
        encode_primitive_type(:string, value, true)
      else
        encode_bytes(value)
      end

    encode_bitstring_segment(value_str, modifiers, context)
  end

  # See: https://hexdocs.pm/elixir/Kernel.SpecialForms.html#%3C%3C%3E%3E/1
  def encode_ir(
        %IR.BitstringSegment{value: value, modifiers: modifiers},
        context
      ) do
    value_ir =
      if unused_integer_segment?(value, modifiers, context) do
        %IR.MatchPlaceholder{}
      else
        value
      end

    value_str = encode_ir(value_ir, context)
    encode_bitstring_segment(value_str, modifiers, context)
  end

  def encode_ir(%IR.BitstringType{segments: segments}, %{pattern?: true} = context) do
    segments
    |> encode_bitstring_segments(context)
    |> StringUtils.wrap("Type.bitstringPattern([", "])")
  end

  def encode_ir(%IR.BitstringType{segments: segments}, %{pattern?: false} = context) do
    segments
    |> encode_bitstring_segments(context)
    |> StringUtils.wrap("Type.bitstring([", "])")
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: true} = context) do
    "Type.consPattern(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: false} = context) do
    "Interpreter.consOperator(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.DotOperator{left: left, right: right}, context) do
    "Interpreter.dotOperator(#{encode_ir(left, context)}, #{encode_ir(right, context)})"
  end

  def encode_ir(%IR.FloatType{value: value}, _context) do
    encode_primitive_type(:float, value, false)
  end

  def encode_ir(%IR.IntegerType{value: value}, _context) do
    encode_primitive_type(:integer, "#{value}n", false)
  end

  def encode_ir(%IR.ListType{data: data}, context) do
    data_str = encode_as_array(data, context)
    "Type.list(#{data_str})"
  end

  def encode_ir(%IR.MapType{data: data}, context) do
    data
    |> Enum.sort()
    |> Enum.map_join(", ", fn {key, value} ->
      "[" <> encode_ir(key, context) <> ", " <> encode_ir(value, context) <> "]"
    end)
    |> StringUtils.wrap("Type.map([", "])")
  end

  # Inside a pattern neither side is a value to match the other against - both
  # constrain the term being matched, and a variable on either side binds to
  # that term. So the match is carried into the pattern, to be matched against
  # each of its sides in turn.
  def encode_ir(%IR.MatchOperator{left: left, right: right}, %{pattern?: true} = context) do
    left_js = encode_ir(left, context)
    right_js = encode_ir(right, context)

    "Type.matchPattern(#{left_js}, #{right_js})"
  end

  def encode_ir(%IR.MatchPlaceholder{}, _context) do
    "Type.matchPlaceholder()"
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: function,
          args: [_left, _right]
        } = ir,
        context
      )
      when function in [:andalso, :orelse] do
    encode_short_circuit(ir, context)
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: module},
          function: function,
          args: args
        },
        context
      ) do
    class_js = encode_module_ref(module, context.module)
    key_js = encode_as_string("#{Atom.to_string(function)}/#{length(args)}", true)
    args_js = Enum.map_join(args, ", ", &encode_ir(&1, context))

    "#{class_js}[#{key_js}](#{args_js})"
  end

  def encode_ir(%IR.StringType{value: value}, _context) do
    if String.valid?(value) do
      encode_primitive_type(:bitstring, value, true)
    else
      encode_bytes(value)
    end
  end

  def encode_ir(%IR.TupleType{data: data}, context) do
    data_js = encode_as_array(data, context)
    "Type.tuple(#{data_js})"
  end

  def encode_ir(%IR.Variable{name: name, version: version}, %{pattern?: true}) do
    var_name = encode_var_name(name, version)
    ~s/Type.variablePattern("#{var_name}")/
  end

  def encode_ir(%IR.Variable{name: name, version: version}, %{pattern?: false}) do
    encode_var(name, version)
  end

  @doc """
  Generates the ERTS registration statement carrying the metadata of the given modules.

  Each bundle registers the modules it defines, so a stacktrace frame can name the application a
  module belongs to and the source file it was compiled from. The metadata of a module held by the
  given map (see `Hologram.Compiler.build_module_metadata/1`) is taken from it; any other module's
  is read from the loaded module, and the map may be nil. Returns an empty string when client
  stacktraces are disabled, or when none of the modules has metadata to register.

  ## Examples

      iex> encode_module_metadata_registration([Aaa.Bbb], %{Aaa.Bbb => %{app: :my_app, file: "lib/aaa/bbb.ex"}})
      "ERTS.registerModuleMetadata({\"Aaa.Bbb\": {app: \"my_app\", file: \"lib/aaa/bbb.ex\"}});"
  """
  @spec encode_module_metadata_registration(
          list(module),
          %{module => %{app: atom | nil, file: String.t() | nil}} | nil
        ) :: String.t()
  def encode_module_metadata_registration(modules, module_metadata) do
    entries =
      if Hologram.client_stacktraces?() do
        modules
        |> Enum.sort()
        |> Enum.map(fn module -> {module, encode_module_metadata(module, module_metadata)} end)
        |> Enum.reject(fn {_module, metadata} -> metadata == "{}" end)
        |> Enum.map_join(", ", fn {module, metadata} ->
          "#{encode_as_string(Reflection.module_name(module), true)}: #{metadata}"
        end)
      else
        ""
      end

    if entries == "" do
      ""
    else
      "ERTS.registerModuleMetadata({#{entries}});"
    end
  end

  # Parses NEWER_REFERENCE_EXT binary format to extract node name, creation number, and ID words
  # See: https://www.erlang.org/doc/apps/erts/erl_ext_dist.html
  #
  # Format structure:
  # - 131: VERSION_NUMBER (Erlang External Term Format version tag)
  # - 90: NEWER_REFERENCE_EXT tag
  # - len: number of ID words (16-bit big-endian)
  # - node: SMALL_ATOM_UTF8_EXT (tag 119, node_len::8) for a name of up to 255 bytes, ATOM_UTF8_EXT
  #   (tag 118, node_len::16) for a longer one, then the name bytes
  # - creation: creation number (32-bit big-endian)
  # - rest: ID words (each 32-bit big-endian)
  #
  # Note: The BEAM always writes a reference as NEWER_REFERENCE_EXT, even one it read from an older
  # format (e.g., NEW_REFERENCE_EXT tag 114). The callers pin minor_version: 2, which writes the
  # node as one of the two UTF-8 atom tags above. Therefore, we only need to handle this format.
  @doc """
  Splits the external term format of a reference into its node name, creation number and ID
  words, the parts the client builds a reference from.
  """
  @spec parse_reference_binary(binary) :: {String.t(), non_neg_integer, [non_neg_integer]}
  def parse_reference_binary(binary) do
    <<131, 90, len::16, rest::binary>> = binary
    {node_name, <<creation::32, id_words::binary>>} = split_node_atom(rest)

    {node_name, creation, parse_id_words(id_words, len)}
  end

  # Parses NEW_PID_EXT, which term_to_binary/2 writes for every PID on the OTP versions Hologram
  # supports:
  # - 131: VERSION_NUMBER
  # - 88: NEW_PID_EXT tag
  # - node: SMALL_ATOM_UTF8_EXT (tag 119, node_len::8) for a name of up to 255 bytes, ATOM_UTF8_EXT
  #   (tag 118, node_len::16) for a longer one, then the name bytes (minor_version: 2)
  # - id::32, serial::32, creation::32
  # See: https://www.erlang.org/doc/apps/erts/erl_ext_dist.html
  @doc """
  Returns the id, serial and creation of the given PID, the fields the external term format
  writes for it next to its node, in that order. The client builds a PID from them.

  ## Examples

      iex> pid_fields(pid("0.11.222"))
      [11, 222, 0]
  """
  @spec pid_fields(pid) :: [non_neg_integer]
  def pid_fields(pid) do
    <<131, 88, rest::binary>> = :erlang.term_to_binary(pid, minor_version: 2)
    {_node_name, <<id::32, serial::32, creation::32>>} = split_node_atom(rest)

    [id, serial, creation]
  end

  # Parses V4_PORT_EXT, which term_to_binary/2 writes for every port, even one with a small id, on
  # the OTP versions Hologram supports:
  # - 131: VERSION_NUMBER
  # - 120: V4_PORT_EXT tag
  # - node: SMALL_ATOM_UTF8_EXT (tag 119, node_len::8) for a name of up to 255 bytes, ATOM_UTF8_EXT
  #   (tag 118, node_len::16) for a longer one, then the name bytes (minor_version: 2)
  # - id::64, creation::32
  # See: https://www.erlang.org/doc/apps/erts/erl_ext_dist.html
  @doc """
  Returns the id and creation of the given port, the fields the external term format writes for
  it next to its node, in that order. The client builds a port from them.

  ## Examples

      iex> port_fields(port("0.11"))
      [11, 0]
  """
  @spec port_fields(port) :: [non_neg_integer]
  def port_fields(port) do
    <<131, 120, rest::binary>> = :erlang.term_to_binary(port, minor_version: 2)
    {_node_name, <<id::64, creation::32>>} = split_node_atom(rest)

    [id, creation]
  end

  defp capitalize_ascii(<<first, rest::binary>>) when first in ?a..?z,
    do: <<first - 32, rest::binary>>

  defp capitalize_ascii(segment), do: segment

  # The operands on the left side of a blamed and/or chain, each paired with its IR, in front of
  # the given ones. The walk follows the blame tree and takes the IR along with it, so it stops
  # where the blame tree does: a leaf can stand for a whole chain of the same operator, which the
  # server renders as one expression.
  defp collect_blame_operands(
         operator,
         {operator, left, right},
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, args: [left_ir, right_ir]},
         acc
       ) do
    collect_blame_operands(operator, left, left_ir, [{right, right_ir} | acc])
  end

  defp collect_blame_operands(_operator, guard, guard_ir, acc), do: [{guard, guard_ir} | acc]

  # The operands of a chain of calls to the given short-circuit operator, in the order they are
  # evaluated. The operator is associative, the boolean check on each tested operand included, so
  # the way the calls are nested in each other makes no difference to the result.
  defp collect_chain_operands(function, ir, acc \\ [])

  defp collect_chain_operands(
         function,
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: function,
           args: [left, right]
         },
         acc
       ) do
    right_acc = collect_chain_operands(function, right, acc)
    collect_chain_operands(function, left, right_acc)
  end

  defp collect_chain_operands(_function, ir, acc), do: [ir | acc]

  # Adds the occurrences of each versioned variable in the given IR to the given counts.
  defp count_variables(%IR.Variable{version: nil}, counts), do: counts

  defp count_variables(%IR.Variable{name: name, version: version}, counts) do
    Map.update(counts, {name, version}, 1, &(&1 + 1))
  end

  defp count_variables(ir, counts) when is_list(ir) do
    Enum.reduce(ir, counts, &count_variables/2)
  end

  defp count_variables(ir, counts) when is_map(ir) do
    ir
    |> Map.values()
    |> count_variables(counts)
  end

  defp count_variables(ir, counts) when is_tuple(ir) do
    ir
    |> Tuple.to_list()
    |> count_variables(counts)
  end

  defp count_variables(_ir, counts), do: counts

  # Puts the declarations of the literal sets collected so far in front of the given statement, in
  # a block that keeps their names to that statement.
  defp declare_literal_sets(statement_js, context) do
    declarations_js =
      @literal_sets_key
      |> Process.get(%{})
      |> encode_literal_set_declarations(context)

    if declarations_js == "" do
      statement_js
    else
      "{\n#{declarations_js}#{statement_js}\n}"
    end
  end

  defp encode_as_array(data, context, encoder \\ &encode_ir/2) do
    data
    |> Enum.map_join(", ", &encoder.(&1, context))
    |> StringUtils.wrap("[", "]")
  end

  defp encode_as_object(properties) do
    properties
    |> Enum.map_join(", ", fn {name, value} -> "#{name}: #{value}" end)
    |> StringUtils.wrap("{", "}")
  end

  defp encode_as_string(value, wrap)

  defp encode_as_string(nil, false) do
    "nil"
  end

  defp encode_as_string(value, false) do
    value
    |> to_string()
    |> escape_non_printable_and_special_chars()
  end

  defp encode_as_string(value, true) do
    value
    |> encode_as_string(false)
    |> StringUtils.wrap("\"", "\"")
  end

  defp encode_bitstring_modifier({:size, size}, context) do
    "size: #{encode_ir(size, context)}"
  end

  defp encode_bitstring_modifier({:unit, unit}, _context) do
    "unit: #{unit}n"
  end

  defp encode_bitstring_modifier({name, value}, _context) do
    ~s(#{name}: "#{value}")
  end

  defp encode_bitstring_segment(value_str, modifiers, context) do
    modifiers_str =
      modifiers
      |> Enum.map_join(", ", &encode_bitstring_modifier(&1, context))
      |> StringUtils.wrap("{", "}")

    "Type.bitstringSegment(#{value_str}, #{modifiers_str})"
  end

  defp encode_bitstring_segments(segments, context) do
    Enum.map_join(segments, ", ", &encode_ir(&1, context))
  end

  # The JavaScript boolean a short-circuit operator tests the given operand by. An operand that
  # is a chain of the other operator is written with that operator, every one of its operands
  # tested - the last one too, since the chain's result is what gets tested.
  defp encode_boolean_test({:literal_run, subject, literals}, context) do
    encode_literal_set_lookup(subject, literals, context)
  end

  defp encode_boolean_test(
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, function: function} = ir,
         context
       )
       when function in [:andalso, :orelse] do
    function
    |> collect_chain_operands(ir)
    |> group_literal_runs(function)
    |> encode_boolean_tests(function, context)
    |> StringUtils.wrap("(", ")")
  end

  defp encode_boolean_test(ir, context) do
    "Interpreter.toBoolean(#{encode_ir(ir, context)})"
  end

  defp encode_boolean_tests(operands, function, context) do
    Enum.map_join(
      operands,
      short_circuit_operator(function),
      &encode_boolean_test(&1, context)
    )
  end

  # A string literal carries text and nothing else: the client reads it back through UTF-8, so a
  # byte that is not valid UTF-8 has no spelling in one - an escape naming the byte comes back as
  # the UTF-8 bytes of the character it named. A binary holding such a byte travels as the hex of
  # its bytes instead, and the client rebuilds them as they were. Lowercase, which is the one
  # spelling of hex the client writes and the server reads. Linear, like the escaping it replaces.
  defp encode_bytes(binary) do
    ~s/Type.bitstring("#{Base.encode16(binary, case: :lower)}", "hex")/
  end

  # The last operand of a chain, which is the chain's value as it is.
  defp encode_chain_value({:literal_run, subject, literals}, context) do
    "Type.boolean(#{encode_literal_set_lookup(subject, literals, context)})"
  end

  defp encode_chain_value(ir, context), do: encode_ir(ir, context)

  # The clause head is rendered at build time, but which of its parts failed to
  # match is known only at raise time, so each guard leaf travels with its own
  # closure for the client to evaluate. The leaves line up with the guard IR,
  # which carries the same and/or structure they were split at. The operands of
  # a chain are written side by side, so the nesting of the output does not grow
  # with the length of the chain. Only the left side of a chain is taken apart,
  # which is the side `in` and a written-out chain nest on.
  defp encode_clause_blame(%IR.FunctionClause{blame: nil}, _context), do: nil

  defp encode_clause_blame(%IR.FunctionClause{blame: blame} = clause, context) do
    if Hologram.client_stacktraces?() do
      encode_clause_blame_properties(blame, clause.guards, context)
    end
  end

  defp encode_clause_blame_properties(blame, guards_ir, context) do
    params = Enum.map_join(blame.params, ", ", &encode_as_string(&1, true))

    guards =
      blame.guards
      |> Enum.zip(guards_ir)
      |> Enum.map_join(", ", fn {guard, guard_ir} ->
        encode_clause_blame_guard(guard, guard_ir, context)
      end)

    encode_as_object(
      params: StringUtils.wrap(params, "[", "]"),
      guards: StringUtils.wrap(guards, "[", "]")
    )
  end

  defp encode_clause_blame_guard(
         {operator, left, right},
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, args: [left_ir, right_ir]},
         context
       ) do
    operands =
      operator
      |> collect_blame_operands(left, left_ir, [{right, right_ir}])
      |> Enum.map_join(", ", fn {operand, operand_ir} ->
        encode_clause_blame_guard(operand, operand_ir, context)
      end)

    encode_as_object(
      operator: encode_as_string(operator, true),
      operands: StringUtils.wrap(operands, "[", "]")
    )
  end

  defp encode_clause_blame_guard({:leaf, source}, guard_ir, context) do
    encode_as_object(
      source: encode_as_string(source, true),
      test: encode_closure(guard_ir, context)
    )
  end

  defp encode_clause_head(%IR.FunctionClause{} = clause, context) do
    clause_context = %{context | clause: clause}
    params_array = encode_as_array(clause.params, %{clause_context | pattern?: true})

    properties =
      Enum.reject(
        [
          params: "(context) => #{params_array}",
          guards: encode_as_array(clause.guards, clause_context, &encode_closure/2),
          blame: encode_clause_blame(clause, clause_context)
        ],
        fn {_name, value} -> is_nil(value) end
      )

    encode_as_object(properties)
  end

  defp encode_closure(ir, context) do
    "(context) => #{encode_ir(ir, context)}"
  end

  # One constant per literal set, named after the set's number, in the order of the numbers. A
  # set builds its literals on its first lookup, so declaring one costs nothing until it is used.
  defp encode_literal_set_declarations(literal_sets, context) do
    literal_sets
    |> Enum.sort_by(fn {_literals, index} -> index end)
    |> Enum.map_join("", fn {literals, index} ->
      literals_js = encode_as_array(literals, context)

      "const s#{index} = Interpreter.literalSet(() => #{literals_js});\n"
    end)
  end

  # Whether the subject is one of the literals, as a JavaScript boolean. The answer is the one
  # the comparisons of the run would give, with the subject read once.
  defp encode_literal_set_lookup(subject, literals, context) do
    set_name = register_literal_set(literals)
    subject_js = encode_ir(subject, context)

    "#{set_name}.has(#{subject_js})"
  end

  # Module-level frame metadata: the module's source file (relative to its
  # source root) and the app that owns it, so client frames render the same
  # "(app vsn) file:line" prefix as server frames - the version comes from
  # ERTS.appVersions, keyed by the app named here.
  # Nil values are omitted rather than encoded as null.
  defp encode_module_metadata(module, module_metadata) do
    entries =
      case module_metadata do
        %{^module => %{app: app, file: file}} -> [app: app, file: file]
        _no_precomputed_metadata -> loaded_module_metadata(module)
      end

    fields =
      entries
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Enum.map_join(", ", fn {key, value} ->
        "#{key}: #{encode_as_string(value, true)}"
      end)

    "{#{fields}}"
  end

  defp encode_primitive_type(type, value, as_string)

  defp encode_primitive_type(type, value, true) do
    value_str = encode_as_string(value, true)
    encode_primitive_type(type, value_str, false)
  end

  defp encode_primitive_type(type, value, false) do
    "Type.#{type}(#{value})"
  end

  # :erlang.andalso/2 and :erlang.orelse/2 are operators, and are written with JavaScript's own.
  # The operands of a chain sit side by side, so the nesting of the output does not grow with the
  # length of the chain. Every operand but the last is tested as a boolean. The last one is the
  # chain's value as it is.
  #
  # A literal run counts as one operand, so a chain that is nothing but a run has no operand to
  # test and is the run's value.
  defp encode_short_circuit(%IR.RemoteFunctionCall{function: function} = ir, context) do
    {tested, [last]} =
      function
      |> collect_chain_operands(ir)
      |> group_literal_runs(function)
      |> Enum.split(-1)

    tests_js = encode_boolean_tests(tested, function, context)
    last_js = encode_chain_value(last, context)

    case {function, tested} do
      {_function, []} -> last_js
      {:andalso, _tested} -> "(#{tests_js} ? #{last_js} : Type.boolean(false))"
      {:orelse, _tested} -> "(#{tests_js} ? Type.boolean(true) : #{last_js})"
    end
  end

  defp encode_var(name, version) do
    var_name = encode_var_name(name, version)

    if String.match?(var_name, ~r/[^a-zA-Z0-9_]+/) do
      ~s'context.vars["#{var_name}"]'
    else
      "context.vars.#{var_name}"
    end
  end

  defp encode_var_name(name, nil) do
    encode_as_string(name, false)
  end

  defp encode_var_name(name, version) do
    encode_as_string(name, false) <> "_#{version}"
  end

  defp escapable_chars_pattern do
    case :persistent_term.get(@escapable_chars_pattern_key, nil) do
      nil ->
        pattern = :binary.compile_pattern(@escapable_chars)
        :persistent_term.put(@escapable_chars_pattern_key, pattern)
        pattern

      pattern ->
        pattern
    end
  end

  defp escape_char(0), do: "\\u{0}"
  defp escape_char(?\n), do: "\\n"
  defp escape_char(?\r), do: "\\r"
  defp escape_char(?"), do: "\\\""
  defp escape_char(?<), do: "\\u{3C}"
  defp escape_char(?\\), do: "\\\\"

  # Every escapable char is one byte, so a match is always one byte wide.
  defp escape_matches(str, position, [], acc) do
    Enum.reverse([binary_part(str, position, byte_size(str) - position) | acc])
  end

  defp escape_matches(str, position, [{index, _length} | rest], acc) do
    run = binary_part(str, position, index - position)
    escaped = escape_char(:binary.at(str, index))

    escape_matches(str, index + 1, rest, [escaped, run | acc])
  end

  # Keeps ASCII letters, digits and underscores, and writes every other code point as its
  # lowercase hex number between two dollar signs.
  defp escape_module_name(name) do
    for <<code_point::utf8 <- name>>, into: "" do
      if code_point in ?a..?z or code_point in ?A..?Z or code_point in ?0..?9 or code_point == ?_ do
        <<code_point>>
      else
        hex = Integer.to_string(code_point, 16)
        "$" <> String.downcase(hex) <> "$"
      end
    end
  end

  # Copies the stretches between the chars that have to be escaped rather than rebuilding the
  # text character by character: one native scan, and each stretch is a sub-binary that is never
  # copied until the result is assembled. Linear in the length of the text, where growing the
  # result with `<>` on the way out of a per-character recursion was quadratic.
  #
  # Takes text. A binary that is not valid UTF-8 never gets here - see encode_bytes/1.
  defp escape_non_printable_and_special_chars(str) do
    str
    |> escape_matches(0, :binary.matches(str, escapable_chars_pattern()), [])
    |> IO.iodata_to_binary()
  end

  # Replaces each literal run among the operands of a chain with one operand that stands for the
  # whole run: {:literal_run, subject, literals}. A literal run is two or more operands in a row
  # of an :erlang.orelse/2 chain that strictly compare the same subject with a literal, which is
  # what `subject in [literals]` expands to in a guard. A run becomes a lookup in a set.
  defp group_literal_runs(operands, :orelse) do
    operands
    |> Enum.chunk_by(&literal_run_subject/1)
    |> Enum.flat_map(&merge_literal_run/1)
  end

  defp group_literal_runs(operands, :andalso), do: operands

  # Whether the given IR is a term written out in the code, with nothing in it to evaluate.
  defp literal?(%IR.AtomType{}), do: true

  defp literal?(%IR.FloatType{}), do: true

  defp literal?(%IR.IntegerType{}), do: true

  defp literal?(%IR.ListType{data: data}), do: Enum.all?(data, &literal?/1)

  defp literal?(%IR.StringType{}), do: true

  defp literal?(%IR.TupleType{data: data}), do: Enum.all?(data, &literal?/1)

  defp literal?(_ir), do: false

  # The subject of a strict comparison with a literal that can be part of a literal run, nil for
  # any other IR. A run reads its subject once where the comparisons read it once each, which
  # changes nothing in a guard, where no expression has side effects.
  defp literal_run_subject(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: :erlang},
         function: :"=:=",
         args: [subject, literal]
       }) do
    if literal?(literal), do: subject
  end

  defp literal_run_subject(_ir), do: nil

  defp loaded_module_metadata(module) do
    if Code.ensure_loaded?(module) do
      [app: Application.get_application(module), file: Reflection.relative_source_path(module)]
    else
      []
    end
  end

  # Turns operands that share a literal run subject into the run's one operand. A single
  # comparison stays a comparison, and so do operands that are no comparison of that kind.
  defp merge_literal_run([first, _second | _rest] = operands) do
    case literal_run_subject(first) do
      nil ->
        operands

      subject ->
        literals =
          Enum.map(operands, fn %IR.RemoteFunctionCall{args: [_subject, literal]} -> literal end)

        [{:literal_run, subject, literals}]
    end
  end

  defp merge_literal_run(operands), do: operands

  # Parses ID words from the binary (each word is 32-bit big-endian)
  defp parse_id_words(binary, count)

  defp parse_id_words(binary, count) do
    parse_id_words(binary, count, [])
  end

  defp parse_id_words(_binary, 0, acc) do
    Enum.reverse(acc)
  end

  defp parse_id_words(<<word::32, rest::binary>>, count, acc) do
    parse_id_words(rest, count - 1, [word | acc])
  end

  # The name of the set of the given literals: the one it already has when the same literals were
  # looked up in before, a new one otherwise. Sets are numbered in the order they are first used.
  defp register_literal_set(literals) do
    literal_sets = Process.get(@literal_sets_key, %{})

    index =
      case literal_sets do
        %{^literals => index} ->
          index

        %{} ->
          index = map_size(literal_sets)
          Process.put(@literal_sets_key, Map.put(literal_sets, literals, index))

          index
      end

    "s#{index}"
  end

  defp short_circuit_operator(:andalso), do: " && "
  defp short_circuit_operator(:orelse), do: " || "

  # A segment of [A-Z][A-Za-z0-9]*.
  defp simple_elixir_segment?(<<first, rest::binary>>) when first in ?A..?Z do
    for(<<char <- rest>>, do: char in ?a..?z or char in ?A..?Z or char in ?0..?9)
    |> Enum.all?()
  end

  defp simple_elixir_segment?(_segment), do: false

  # A segment of [a-z0-9]+.
  defp simple_erlang_segment?(""), do: false

  defp simple_erlang_segment?(segment) do
    for(<<char <- segment>>, do: char in ?a..?z or char in ?0..?9)
    |> Enum.all?()
  end

  # Splits the node atom at the start of a PID, port or reference body in the external term
  # format into the node name and what follows it. term_to_binary/2 with minor_version: 2 writes
  # the node as SMALL_ATOM_UTF8_EXT when its name fits in 255 bytes and as ATOM_UTF8_EXT otherwise.
  defp split_node_atom(<<119, len::8, name::binary-size(len), rest::binary>>), do: {name, rest}
  defp split_node_atom(<<118, len::16, name::binary-size(len), rest::binary>>), do: {name, rest}

  # Whether the given bitstring segment is an integer one in a pattern, whose variable is never
  # read. The BEAM doesn't build the integer of such a segment, so one past its integer size limit
  # still matches, and the segment is encoded like one with `_`. A variable's version is unique in a
  # function clause, nested functions included, so a variable that occurs in the outermost clause
  # once is only bound. A variable read only by code the Erlang compiler drops, like `_ = {x, 1}`,
  # still counts as read here, so an integer past the limit fails the match, unlike on the BEAM.
  defp unused_integer_segment?(
         %IR.Variable{name: name, version: version},
         modifiers,
         %Context{clause: %IR.FunctionClause{} = clause, pattern?: true}
       )
       when version != nil do
    modifiers[:type] == :integer and
      clause
      |> unused_variables()
      |> MapSet.member?({name, version})
  end

  defp unused_integer_segment?(_value, _modifiers, _context), do: false

  # The variables that occur in the given function clause once, as {name, version} tuples.
  defp unused_variables(clause) do
    counted_clauses = Process.get(@unused_variables_key, [])

    case List.keyfind(counted_clauses, clause, 0) do
      {_clause, variables} ->
        variables

      nil ->
        variables =
          for {variable, 1} <- count_variables(clause, %{}), into: MapSet.new(), do: variable

        Process.put(@unused_variables_key, [{clause, variables} | counted_clauses])

        variables
    end
  end

  # Whether waiting code calls the given function through its waiting version, keyed
  # "<fun>@async/<arity>": every Elixir function but the manually ported ones has one (its waiting
  # copy, or else an alias of the function itself), and so do the Erlang functions that have an
  # async port.
  defp waiting_version?({module, _function, _arity} = mfa) do
    if Reflection.alias?(module) do
      not is_map_key(@manually_ported_elixir_mfas, mfa)
    else
      is_map_key(@async_ported_erlang_mfas, mfa)
    end
  end
end
