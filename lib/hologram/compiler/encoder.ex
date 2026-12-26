defmodule Hologram.Compiler.Encoder do
  @moduledoc false

  if Application.compile_env(:hologram, :debug_encoder) do
    use Interceptor.Annotated,
      config: %{
        {Hologram.Compiler.Encoder, :encode_ir, 2} => [
          on_success: {Hologram.Compiler.Encoder, :debug, 3},
          on_error: {Hologram.Compiler.Encoder, :debug, 3}
        ]
      }
  end

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Entity
  alias Hologram.Reflection

  # See Hologram.Compiler.IR: a `%Context{}` default MapSet reads as concrete and won't unify
  # with the opaque `MapSet.t()` in the spec.
  @dialyzer {:no_opaque, {:encode_term!, 1}}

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
  # latest first, kept in the process dictionary: a clause is encoded again for its waiting copy,
  # and counting walks the whole clause.
  @unused_variables_key {__MODULE__, :unused_variables}

  # Number.MAX_SAFE_INTEGER, the largest integer a JavaScript Number holds exactly.
  @max_safe_integer 9_007_199_254_740_991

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
  Encodes an Elixir term bound for the client into JavaScript.
  Returns {:ok, js}, or {:error, message} when the term can't be encoded into JavaScript.
  Values of attributes declared server_only never reach the output - every entity struct in the term, at any nesting depth, has them replaced with the Hologram.Entity.ServerOnly placeholder first.
  """
  @spec encode_client_term(any) :: {:ok, String.t()} | {:error, String.t()}
  def encode_client_term(term) do
    {:ok, encode_client_term!(term)}
  rescue
    e in ArgumentError ->
      {:error, e.message}
  end

  @doc """
  Encodes an Elixir term bound for the client into JavaScript, erroring out if the term can't be encoded into JavaScript.
  Values of attributes declared server_only never reach the output - every entity struct in the term, at any nesting depth, has them replaced with the Hologram.Entity.ServerOnly placeholder first.
  """
  @spec encode_client_term!(any) :: String.t()
  def encode_client_term!(term) do
    term
    |> Entity.strip_server_only_deep()
    |> encode_term!()
  end

  @doc """
  Encodes an Elixir function into a JavaScript statement, with its waiting copy when it is in the
  copy set (see `encode_elixir_function_versions/6`).
  """
  @spec encode_elixir_function(
          String.t(),
          atom,
          non_neg_integer,
          :public | :private,
          list(IR.FunctionClause.t()),
          Context.t()
        ) :: String.t()
  def encode_elixir_function(module_name, function, arity, visibility, clauses, context) do
    {plain_js, with_copy_js} =
      encode_elixir_function_versions(module_name, function, arity, visibility, clauses, context)

    with_copy_js || plain_js
  end

  @doc """
  Encodes an Elixir function into the two JavaScript statements a bundle picks from: the function
  alone, and the function followed by its waiting copy, nil when the function isn't in the copy set
  (see `CallGraph.list_async_copy_mfas/2`). A bundle whose waiting code can't reach the function
  leaves the copy out. Each statement declares the literal sets it uses, so the copy's sets aren't
  declared in the plain one.
  """
  @spec encode_elixir_function_versions(
          String.t(),
          atom,
          non_neg_integer,
          :public | :private,
          list(IR.FunctionClause.t()),
          Context.t()
        ) :: {String.t(), String.t() | nil}
  def encode_elixir_function_versions(module_name, function, arity, visibility, clauses, context) do
    mfa = {context.module, function, arity}
    async? = MapSet.member?(context.async_mfas, mfa)

    # A waiting function is waiting code, like a copy, so its closures get a waiting body too.
    clause_context = %{context | arity: arity, async?: async?, copy?: async?, function: function}
    sets_context = %{clause_context | literal_sets?: true}

    module_name_js = encode_as_string(module_name, true)
    function_name_js = encode_as_string(Atom.to_string(function), true)

    try do
      clauses_js = encode_as_array(clauses, sets_context)

      function_js =
        ~s/Interpreter.defineElixirFunction(#{module_name_js}, #{function_name_js}, #{arity}, "#{visibility}", #{clauses_js});/

      plain_js = declare_literal_sets(function_js, clause_context)

      # The copy's sets are numbered after the function's, so the function's keep their names in
      # both statements.
      with_copy_js =
        if MapSet.member?(context.async_copy_mfas, mfa) do
          copy_clauses_js = encode_as_array(clauses, %{sets_context | async?: true, copy?: true})

          declare_literal_sets(
            function_js <>
              "\n" <>
              ~s/Interpreter.defineElixirFunctionCopy(#{module_name_js}, #{function_name_js}, #{arity}, "#{visibility}", #{copy_clauses_js});/,
            clause_context
          )
        end

      {plain_js, with_copy_js}
    after
      Process.delete(@literal_sets_key)
      Process.delete(@unused_variables_key)
    end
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
    with_literal_sets(%{context | async?: false}, fn sets_context ->
      heads_js = encode_as_array(clauses, sets_context, &encode_clause_head/2)

      ~s/Interpreter.defineFunctionClauseHeads(#{encode_as_string(module_name, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity}, "#{visibility}", #{heads_js});/
    end)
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
  Encodes Elixir IR to JavaScript source code.

  ## Examples

      iex> ir = %IR.ListType{
      ...>   data: [
      ...>     %IR.IntegerType{value: 1},
      ...>     %IR.AtomType{value: :abc}
      ...>   ]
      ...> }
      iex> encode_ir(ir, %Context{})
      "Type.list([Type.integer(1), Type.atom(\"abc\")])"
  """
  @intercept true
  @spec encode_ir(IR.t(), Context.t()) :: String.t()
  def encode_ir(ir, context)

  def encode_ir(%IR.AnonymousFunctionCall{function: function, args: args, line: line}, context) do
    function_js = encode_called_function(function, args, context)
    args_js = encode_as_array(args, context)

    awaited_call =
      if context.async? do
        "(await Interpreter.asyncCallAnonymousFunction(#{function_js}, #{args_js}))"
      else
        "Interpreter.callAnonymousFunctionSync(#{function_js}, #{args_js})"
      end

    maybe_encode_frame_line(awaited_call, line, context)
  end

  def encode_ir(
        %IR.AnonymousFunctionType{
          arity: arity,
          captured_function: nil,
          captured_module: nil,
          clauses: clauses
        } = ir,
        context
      ) do
    free_variables = IR.free_variables(clauses)
    frame_arity = arity + MapSet.size(free_variables)
    frame_arity_js = if frame_arity != arity, do: to_string(frame_arity)

    encode_anonymous_function(ir, frame_arity_js, %{context | fun_arity: frame_arity})
  end

  def encode_ir(
        %IR.AnonymousFunctionType{
          arity: arity,
          captured_function: captured_function,
          captured_module: captured_module,
          clauses: clauses
        },
        context
      ) do
    captured_function_js = encode_as_string(captured_function, true)

    # The name alone decides the form, the same way as in Interpreter.buildFunctionCapture(), so
    # every capture of a function has the same module name, also when the module doesn't exist.
    captured_module_str =
      case Atom.to_string(captured_module) do
        # A name like Elixir.:foo keeps its full spelling, since ":foo" would mean the atom :foo.
        "Elixir." <> name = full -> if String.starts_with?(name, ":"), do: ":#{full}", else: name
        name -> ":#{name}"
      end

    captured_module_js = encode_as_string(captured_module_str, true)

    # Waiting code calls a capture's named function's waiting version, so its clauses are encoded
    # as outside waiting code.
    async? = has_async_call?(clauses, context)
    clause_context = %{context | async?: async?, capture?: true, copy?: false}
    clauses_js = encode_as_array(clauses, clause_context)

    "Type.functionCapture(#{captured_module_js}, #{captured_function_js}, #{arity}, #{clauses_js}, context)"
  end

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

  def encode_ir(%IR.BitstringType{segments: segments, line: line}, %{pattern?: false} = context) do
    segments
    |> encode_bitstring_segments(context)
    |> StringUtils.wrap("Type.bitstring([", "])")
    |> maybe_encode_frame_line(line, context)
  end

  def encode_ir(%IR.Block{} = block, %{async?: true} = context) do
    "(await (#{encode_closure(block, context)})(context))"
  end

  def encode_ir(%IR.Block{} = block, context) do
    "(#{encode_closure(block, context)})(context)"
  end

  def encode_ir(%IR.Case{condition: condition, clauses: clauses, line: line}, context) do
    condition_js =
      case condition do
        %IR.Block{} = block -> encode_closure(block, context)
        expr -> encode_ir(expr, context)
      end

    clauses_js = encode_as_array(clauses, context)

    call =
      if context.async? do
        "(await Interpreter.asyncCase(#{condition_js}, #{clauses_js}, context))"
      else
        "Interpreter.case(#{condition_js}, #{clauses_js}, context)"
      end

    maybe_encode_frame_line(call, line, context)
  end

  def encode_ir(%IR.Clause{} = clause, context) do
    clause
    |> encode_clause_properties(context)
    |> encode_as_object()
  end

  def encode_ir(%IR.Comprehension{reducer: nil} = comprehension, context) do
    {qualifiers, body_context} = encode_comprehension_qualifiers(comprehension, context)

    collectable = encode_ir(comprehension.collectable, context)
    unique = comprehension.unique.value
    mapper = encode_closure(comprehension.mapper, body_context)
    name = encode_optional_args([encode_generated_function_name(context)])

    call =
      if context.async? do
        "(await Interpreter.asyncComprehension(#{qualifiers}, #{collectable}, #{unique}, #{mapper}, context#{name}))"
      else
        "Interpreter.comprehension(#{qualifiers}, #{collectable}, #{unique}, #{mapper}, context#{name})"
      end

    maybe_encode_frame_line(call, comprehension.line, context)
  end

  def encode_ir(%IR.Comprehension{} = comprehension, context) do
    {qualifiers, body_context} = encode_comprehension_qualifiers(comprehension, context)

    initial_value = encode_ir(comprehension.reducer.initial_value, context)
    clauses = encode_as_array(comprehension.reducer.clauses, body_context)
    name = encode_optional_args([encode_generated_function_name(context)])

    call =
      if context.async? do
        "(await Interpreter.asyncComprehensionReduce(#{qualifiers}, #{initial_value}, #{clauses}, context#{name}))"
      else
        "Interpreter.comprehensionReduce(#{qualifiers}, #{initial_value}, #{clauses}, context#{name})"
      end

    maybe_encode_frame_line(call, comprehension.line, context)
  end

  def encode_ir(%IR.Cond{clauses: clauses_ir, line: line}, context) do
    clauses_js = encode_as_array(clauses_ir, context)

    call =
      if context.async? do
        "(await Interpreter.asyncCond(#{clauses_js}, context))"
      else
        "Interpreter.cond(#{clauses_js}, context)"
      end

    maybe_encode_frame_line(call, line, context)
  end

  def encode_ir(%IR.CondClause{condition: condition_ir, body: body_ir}, context) do
    condition_js = encode_closure(condition_ir, context)
    body_js = encode_closure(body_ir, context)

    "{condition: #{condition_js}, body: #{body_js}}"
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: true} = context) do
    "Type.consPattern(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.ConsOperator{head: head, tail: tail}, %{pattern?: false} = context) do
    "Interpreter.consOperator(#{encode_ir(head, context)}, #{encode_ir(tail, context)})"
  end

  def encode_ir(%IR.DotOperator{left: left, right: right, line: line}, context) do
    left_js = encode_ir(left, context)
    right_js = encode_ir(right, context)

    # In waiting code a module's function is called through its waiting version.
    js =
      if context.async? do
        "(await Interpreter.asyncDotOperator(#{left_js}, #{right_js}))"
      else
        "Interpreter.dotOperator(#{left_js}, #{right_js})"
      end

    maybe_encode_frame_line(js, line, context)
  end

  def encode_ir(%IR.FloatType{value: value}, _context) do
    encode_primitive_type(:float, value, false)
  end

  def encode_ir(%IR.FunctionClause{} = clause, %{clause: nil} = context) do
    encode_ir(clause, %{context | clause: clause})
  end

  def encode_ir(%IR.FunctionClause{} = clause, context) do
    params_array = encode_as_array(clause.params, %{context | pattern?: true})
    params_closure = "(context) => #{params_array}"

    # Guards are never async — Elixir guards are restricted to a safe subset of functions.
    guards_context = %{context | async?: false, guard?: true}
    guards = encode_as_array(clause.guards, guards_context, &encode_closure/2)

    body = encode_closure(clause.body, context)

    properties =
      Enum.reject(
        [
          params: params_closure,
          guards: guards,
          body: body,
          line: encode_clause_line(clause),
          blame: encode_clause_blame(clause, guards_context)
        ],
        fn {_name, value} -> is_nil(value) end
      )

    encode_as_object(properties)
  end

  def encode_ir(%IR.IntegerType{value: value}, _context) do
    encode_primitive_type(:integer, "#{value}n", false)
  end

  def encode_ir(%IR.ListType{data: data}, context) do
    data_str = encode_as_array(data, context)
    "Type.list(#{data_str})"
  end

  def encode_ir(
        %IR.LocalFunctionCall{function: function, args: args, line: line},
        %{module: module} = context
      ) do
    module_ir = %IR.AtomType{value: module}

    module_ir
    |> encode_named_function_call(function, args, context)
    |> maybe_encode_frame_line(line, context)
  end

  def encode_ir(%IR.MapType{data: data}, context) do
    data
    |> Enum.sort()
    |> Enum.map_join(", ", fn {key, value} ->
      "[" <> encode_ir(key, context) <> ", " <> encode_ir(value, context) <> "]"
    end)
    |> StringUtils.wrap("Type.map([", "])")
  end

  # Pairs keep source order, which is evaluation order. The line goes to the helper,
  # not through maybe_encode_frame_line/3, so a value on a later line can't overwrite it.
  def encode_ir(%IR.MapUpdateOperator{map: map, data: data, line: line}, context) do
    map_js = encode_ir(map, context)

    pairs_js =
      data
      |> Enum.map_join(", ", fn {key, value} ->
        "[" <> encode_ir(key, context) <> ", " <> encode_ir(value, context) <> "]"
      end)
      |> StringUtils.wrap("[", "]")

    if frame_line?(line, context) do
      "Interpreter.mapUpdateOperator(#{map_js}, #{pairs_js}, #{line})"
    else
      "Interpreter.mapUpdateOperator(#{map_js}, #{pairs_js})"
    end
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

  def encode_ir(
        %IR.MatchOperator{left: left, right: right, line: line},
        %{match_operator?: true} = context
      ) do
    left = encode_ir(left, %{context | pattern?: true})
    right = encode_ir(right, context)

    maybe_encode_frame_line(
      "Interpreter.matchOperator(#{right}, #{left}, context)",
      line,
      context
    )
  end

  def encode_ir(%IR.MatchOperator{left: left, right: right, line: line}, context) do
    left = encode_ir(left, %{context | match_operator?: true, pattern?: true})
    right = encode_ir(right, %{context | match_operator?: true})

    maybe_encode_frame_line(
      "Interpreter.matchOperator(#{right}, #{left}, context)",
      line,
      context
    )
  end

  def encode_ir(%IR.MatchPlaceholder{}, _context) do
    "Type.matchPlaceholder()"
  end

  def encode_ir(%IR.ModuleAttributeOperator{name: name}, _context) do
    encode_var("@#{name}", nil)
  end

  def encode_ir(%IR.ModuleDefinition{module: module} = module_def, context) do
    module_name = Reflection.module_name(module.value)

    module_def
    |> IR.aggregate_module_funs()
    |> Enum.reduce([], fn {{function, arity}, {visibility, clauses}}, acc ->
      [encode_elixir_function(module_name, function, arity, visibility, clauses, context) | acc]
    end)
    |> Enum.reverse()
    |> Enum.join("\n\n")
  rescue
    error ->
      message =
        StringUtils.normalize_newlines("""
        can't encode #{Reflection.module_name(module.value)} module definition
        #{Exception.message(error)}\
        """)

      reraise RuntimeError, [message: message], __STACKTRACE__
  end

  def encode_ir(%IR.PIDType{value: value}, context) do
    encode_identifier(:pid, value, pid_fields(value), context)
  end

  def encode_ir(%IR.PinOperator{variable: variable}, context) do
    encode_ir(variable, %{context | pattern?: false})
  end

  def encode_ir(%IR.PortType{value: value}, context) do
    encode_identifier(:port, value, port_fields(value), context)
  end

  def encode_ir(%IR.ReferenceType{value: value}, context) do
    binary = :erlang.term_to_binary(value, minor_version: 2)
    {node_name, creation, id_words} = parse_reference_binary(binary)

    node_js = encode_as_string(node_name, true)
    creation_js = to_string(creation)
    id_words_js = encode_as_array(id_words, context, fn word, _ctx -> to_string(word) end)

    "Type.reference(#{node_js}, #{creation_js}, #{id_words_js})"
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: function,
          args: [_left, _right],
          line: line
        } = ir,
        context
      )
      when function in [:andalso, :orelse] do
    ir
    |> encode_short_circuit(context)
    |> maybe_encode_frame_line(line, context)
  end

  def encode_ir(
        %IR.RemoteFunctionCall{
          module: module,
          function: function,
          args: args,
          line: line
        },
        context
      ) do
    module
    |> encode_named_function_call(function, args, context)
    |> maybe_encode_frame_line(line, context)
  end

  # __STACKTRACE__ - the interpreter binds the boxed trace captured on the
  # handled error to the context's stacktrace field in rescue/catch clause
  # scope.
  def encode_ir(%IR.Stacktrace{}, _context) do
    "context.stacktrace"
  end

  def encode_ir(%IR.StringType{value: value}, _context) do
    if String.valid?(value) do
      encode_primitive_type(:bitstring, value, true)
    else
      encode_bytes(value)
    end
  end

  # TODO: catch_clauses, else_clauses, after_block
  def encode_ir(%IR.Try{} = ir, context) do
    body_js = encode_closure(ir.body, context)
    rescue_clauses_js = encode_as_array(ir.rescue_clauses, context)
    catch_clauses_js = encode_as_array(ir.catch_clauses, context)
    else_clauses_js = encode_as_array(ir.else_clauses, context)
    after_block_js = encode_closure(ir.after_block, context)

    args_js =
      "#{body_js}, #{rescue_clauses_js}, #{catch_clauses_js}, #{else_clauses_js}, #{after_block_js}, context"

    call =
      if context.async? do
        "(await Interpreter.asyncTry(#{args_js}))"
      else
        "Interpreter.try(#{args_js})"
      end

    maybe_encode_frame_line(call, ir.line, context)
  end

  def encode_ir(%IR.TryCatchClause{} = ir, context) do
    kind_js = encode_ir(ir.kind, %{context | pattern?: true})
    value_js = encode_ir(ir.value, %{context | pattern?: true})

    # Guards are never async - Elixir guards are restricted to a safe subset of functions.
    guards_js =
      encode_as_array(ir.guards, %{context | async?: false, guard?: true}, &encode_closure/2)

    body_js = encode_closure(ir.body, context)

    "{kind: #{kind_js}, value: #{value_js}, guards: #{guards_js}, body: #{body_js}}"
  end

  def encode_ir(%IR.TryRescueClause{} = ir, context) do
    variable_js =
      if ir.variable do
        encode_ir(ir.variable, %{context | pattern?: true})
      else
        "null"
      end

    modules_js = encode_as_array(ir.modules, context)
    body_js = encode_closure(ir.body, context)

    "{variable: #{variable_js}, modules: #{modules_js}, body: #{body_js}}"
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

  def encode_ir(
        %IR.With{body: body, clauses: clauses, else_clauses: else_clauses, line: line},
        context
      ) do
    body_js = encode_closure(body, context)
    clauses_js = encode_as_array(clauses, context)

    # The BEAM makes a function of the else clauses, whose own arg is the unmatched value.
    else_free_variables = IR.free_variables(else_clauses)
    else_arity = 1 + MapSet.size(else_free_variables)
    else_clauses_js = encode_as_array(else_clauses, %{context | fun_arity: else_arity})

    else_frame_args_js =
      if else_clauses != [] and generated_function_frame?(context) do
        encode_optional_args([encode_generated_function_name(context), else_arity])
      end

    call =
      if context.async? do
        "(await Interpreter.asyncWith(#{body_js}, #{clauses_js}, #{else_clauses_js}, context#{else_frame_args_js}))"
      else
        "Interpreter.with(#{body_js}, #{clauses_js}, #{else_clauses_js}, context#{else_frame_args_js})"
      end

    maybe_encode_frame_line(call, line, context)
  end

  def encode_ir(%IR.WithBareClause{expression: expression}, context) do
    expression_js = encode_closure(expression, context)

    "{expression: #{expression_js}}"
  end

  def encode_ir(
        %IR.WithMatchClause{match: match, guards: guards, expression: expression},
        context
      ) do
    match_js = encode_ir(match, %{context | pattern?: true})

    # Guards are never async — Elixir guards are restricted to a safe subset of functions.
    guards_js =
      encode_as_array(guards, %{context | async?: false, guard?: true}, &encode_closure/2)

    expression_js = encode_closure(expression, context)

    "{match: #{match_js}, guards: #{guards_js}, expression: #{expression_js}}"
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

  @doc """
  Encodes Elixir term into JavaScript.
  If the term can be encoded into JavaScript then the result is in the shape of {:ok, js}.
  If the term can't be encoded into JavaScript then an error message is returned in the shape of {:error, message}.
  """
  @spec encode_term(any) :: {:ok, String.t()} | {:error, String.t()}
  def encode_term(term) do
    {:ok, encode_term!(term)}
  rescue
    e in ArgumentError ->
      {:error, e.message}
  end

  @doc """
  Encodes Elixir term into JavaScript, erroring out if the term can't be encoded into JavaScript.
  """
  @spec encode_term!(any) :: String.t()
  def encode_term!(term) do
    term
    |> IR.for_term!()
    |> encode_ir(%Context{})
  end

  @doc """
  Prints debug info for intercepted encode_ir/2 calls.
  """
  @spec debug(
          {module, atom, list(IR.t() | Context.t())},
          String.t() | %{__struct__: FunctionClauseError},
          integer
        ) :: :ok
  def debug({_module, _function, [ir, context] = _args}, result, _start_timestamp) do
    # credo:disable-for-lines:10 /Credo.Check.Refactor.IoPuts|Credo.Check.Warning.IoInspect/
    IO.puts("\nENCODE IR...............................\n")
    IO.puts("ir")
    IO.inspect(ir)
    IO.puts("")
    IO.puts("context")
    IO.inspect(context)
    IO.puts("")
    IO.puts("result")
    IO.inspect(result)
    IO.puts("\n........................................\n")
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

  # The BEAM names an anonymous function after the definition it appears in,
  # numbering the ones defined there. The index is left at zero, because the
  # BEAM's counts every generated function in the module - comprehensions and
  # captures included - and it shows up in no message, only in the name itself.
  defp anonymous_function_name(%Context{arity: arity, function: function}) do
    "-#{function}/#{arity}-fun-0-"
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
  #
  # Each operand comes with the line of the call that tests it, which is the line the BEAM reports
  # when the operand is not a boolean. A call tests the last operand of its left side. The last
  # operand of its right side is the call's own result, so it is tested by whatever tests the
  # call: last_line, which is nil when nothing does.
  defp collect_chain_operands(function, ir, last_line \\ nil, acc \\ [])

  defp collect_chain_operands(
         function,
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: function,
           args: [left, right],
           line: line
         },
         last_line,
         acc
       ) do
    right_acc = collect_chain_operands(function, right, last_line, acc)
    collect_chain_operands(function, left, line, right_acc)
  end

  defp collect_chain_operands(_function, ir, last_line, acc), do: [{ir, last_line} | acc]

  # The arity of the function the BEAM makes of each generator, without the outer variables the
  # function uses: the item, the accumulator unless Elixir compiles the comprehension to a plain
  # map, and the collector function when there is one.
  defp comprehension_own_arity(%IR.Comprehension{} = comprehension) do
    arity = if mapping_comprehension?(comprehension), do: 1, else: 2

    if inline_collectable?(comprehension.collectable), do: arity, else: arity + 1
  end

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

  # Whether the given IR is a capture of a function in a module held in a variable, like
  # &mod.my_fun/1. The BEAM never shows such a capture, whatever args it's called with. Its params
  # are named $1, $2 and so on, as in any & function, so one that calls a function of its own
  # param's module, like & &1.my_fun(&1), is told apart by that.
  defp dynamic_module_capture?(%IR.AnonymousFunctionType{
         clauses: [
           %IR.FunctionClause{
             params: [%IR.Variable{name: :"$1"} | _rest] = params,
             guards: [],
             body: %IR.Block{
               expressions: [
                 %IR.RemoteFunctionCall{module: %IR.Variable{} = module, args: params}
               ]
             }
           }
         ]
       }),
       do: module not in params

  defp dynamic_module_capture?(_ir), do: false

  # Whether the given IR is one of the shapes of an empty MapSet that Elixir recognizes when it
  # compiles a comprehension: MapSet.new(), MapSet.new([]), %MapSet{} and a module attribute with
  # an empty MapSet, which is written out as a map.
  defp empty_map_set?(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: MapSet},
         function: :new,
         args: args
       }) do
    args in [[], [%IR.ListType{data: []}]]
  end

  defp empty_map_set?(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: MapSet},
         function: :__struct__,
         args: [
           %IR.ListType{
             data: [%IR.TupleType{data: [%IR.AtomType{value: :map}, %IR.MapType{data: []}]}]
           }
         ]
       }),
       do: true

  defp empty_map_set?(%IR.MapType{
         data: [
           {%IR.AtomType{value: :__struct__}, %IR.AtomType{value: MapSet}},
           {%IR.AtomType{value: :map}, %IR.MapType{data: []}}
         ]
       }),
       do: true

  defp empty_map_set?(_ir), do: false

  # The clauses are encoded with the context's fun_arity. frame_arity_js is the arity shown in the
  # function's stacktrace frame, nil when it is the function's own arity.
  defp encode_anonymous_function(
         %IR.AnonymousFunctionType{arity: arity, clauses: clauses},
         frame_arity_js,
         context
       ) do
    # The clauses JavaScript, the ports and plain code call are encoded as outside waiting code,
    # so closures inside them get no waiting body. A closure whose own body waits already is
    # waiting code, so in waiting code that one body is the waiting body too.
    async? = has_async_call?(clauses, context)
    clause_context = %{context | async?: async?, copy?: async? and context.copy?}
    clauses_js = encode_as_array(clauses, clause_context)

    name_js =
      if context.function, do: encode_as_string(anonymous_function_name(context), true)

    # A closure built in waiting code also carries a waiting body, the one waiting code that calls
    # it runs (see Interpreter.asyncCallAnonymousFunction()).
    async_clauses_js =
      if context.copy? and not async? do
        encode_as_array(clauses, %{context | async?: true})
      end

    # Only stacktrace frames use the frame arity.
    present_frame_arity_js = if generated_function_frame?(context), do: frame_arity_js

    optional_args_js = encode_optional_args([name_js, async_clauses_js, present_frame_arity_js])

    "Type.anonymousFunction(#{arity}, #{clauses_js}, context#{optional_args_js})"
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

  defp encode_block_body(%IR.Block{expressions: exprs}, context) do
    exprs =
      if exprs == [] do
        [%IR.AtomType{value: nil}]
      else
        exprs
      end

    expr_count = Enum.count(exprs)

    body =
      exprs
      |> Enum.with_index()
      |> Enum.map_join("", fn {expr, idx} ->
        expr_js = encode_ir(expr, context)

        last_expr? = idx == expr_count - 1
        has_match_operator? = has_match_operator?(expr)

        encode_block_expr(expr_js, last_expr?, has_match_operator?)
      end)

    "{#{body}\n}"
  end

  defp encode_block_expr(expr_js, last_expr?, has_match_operator?)

  defp encode_block_expr(expr_js, true, true) do
    StringUtils.normalize_newlines("""

    globalThis.Hologram.return = #{expr_js};
    Interpreter.updateVarsToMatchedValues(context);
    return globalThis.Hologram.return;\
    """)
  end

  defp encode_block_expr(expr_js, true, false) do
    "\nreturn #{expr_js};"
  end

  defp encode_block_expr(expr_js, false, true) do
    StringUtils.normalize_newlines("""

    #{expr_js};
    Interpreter.updateVarsToMatchedValues(context);\
    """)
  end

  defp encode_block_expr(expr_js, false, false) do
    "\n#{expr_js};"
  end

  # The JavaScript boolean a short-circuit operator tests the given operand by. An operand that
  # is a chain of the other operator is written with that operator, every one of its operands
  # tested - the last one too, since the chain's result is what gets tested. The line is that of
  # the call doing the testing, and the check carries it wherever a call would record its own.
  defp encode_boolean_test({:literal_run, subject, literals}, _line, context) do
    encode_literal_set_lookup(subject, literals, context)
  end

  defp encode_boolean_test(
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: :erlang}, function: function} = ir,
         line,
         context
       )
       when function in [:andalso, :orelse] do
    function
    |> collect_chain_operands(ir, line)
    |> group_literal_runs(function, context)
    |> encode_boolean_tests(function, context)
    |> StringUtils.wrap("(", ")")
  end

  defp encode_boolean_test(ir, line, context) do
    term_js = encode_ir(ir, context)

    if frame_line?(line, context) do
      "Interpreter.toBoolean(#{term_js}, #{line})"
    else
      "Interpreter.toBoolean(#{term_js})"
    end
  end

  defp encode_boolean_tests(operands, function, context) do
    Enum.map_join(operands, short_circuit_operator(function), fn {operand, line} ->
      encode_boolean_test(operand, line, context)
    end)
  end

  # A string literal carries text and nothing else: the client reads it back through UTF-8, so a
  # byte that is not valid UTF-8 has no spelling in one - an escape naming the byte comes back as
  # the UTF-8 bytes of the character it named. A binary holding such a byte travels as the hex of
  # its bytes instead, and the client rebuilds them as they were. Lowercase, which is the one
  # spelling of hex the client writes and the server reads. Linear, like the escaping it replaces.
  defp encode_bytes(binary) do
    ~s/Type.bitstring("#{Base.encode16(binary, case: :lower)}", "hex")/
  end

  # The port of :erlang.error/1,2,3 takes the function that raises as an extra argument.
  defp encode_call_args(mfa, args, context) do
    args_js = Enum.map_join(args, ", ", &encode_ir(&1, context))

    if raiser?(mfa, args, context) do
      "#{args_js}, #{encode_raiser(context)}"
    else
      args_js
    end
  end

  # The BEAM merges an anonymous function called right where it's written into the function around
  # it when the args are simple, so its body raises as that function and has no stacktrace frame of
  # its own, which a null frame arity tells the client.
  defp encode_called_function(
         %IR.AnonymousFunctionType{captured_function: nil} = ir,
         args,
         context
       ) do
    if dynamic_module_capture?(ir) or Enum.all?(args, &simple_arg?(&1, context)) do
      encode_anonymous_function(ir, "null", context)
    else
      encode_ir(ir, context)
    end
  end

  defp encode_called_function(ir, _args, context), do: encode_ir(ir, context)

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
    guard_context = %{clause_context | guard?: true}

    properties =
      Enum.reject(
        [
          params: "(context) => #{params_array}",
          guards: encode_as_array(clause.guards, guard_context, &encode_closure/2),
          blame: encode_clause_blame(clause, guard_context)
        ],
        fn {_name, value} -> is_nil(value) end
      )

    encode_as_object(properties)
  end

  defp encode_clause_line(%IR.FunctionClause{line: nil}), do: nil

  defp encode_clause_line(%IR.FunctionClause{line: line}) do
    if Hologram.client_stacktraces?() do
      to_string(line)
    end
  end

  defp encode_clause_properties(%IR.Clause{} = clause, context, body_context \\ nil) do
    match = encode_ir(clause.match, %{context | pattern?: true})

    # Guards are never async — Elixir guards are restricted to a safe subset of functions.
    guards =
      encode_as_array(clause.guards, %{context | async?: false, guard?: true}, &encode_closure/2)

    body = encode_closure(clause.body, body_context || context)

    [match: match, guards: guards, body: body]
  end

  defp encode_closure(ir, context)

  defp encode_closure(nil, _context), do: "null"

  defp encode_closure(%IR.Block{} = ir, %{async?: true} = context) do
    "async (context) => #{encode_block_body(ir, context)}"
  end

  defp encode_closure(%IR.Block{} = ir, context) do
    "(context) => #{encode_block_body(ir, context)}"
  end

  defp encode_closure(ir, %{async?: true} = context) do
    "async (context) => #{encode_ir(ir, context)}"
  end

  defp encode_closure(ir, context) do
    "(context) => #{encode_ir(ir, context)}"
  end

  # A generator's source is encoded with the source context, everything else with the context.
  defp encode_comprehension_qualifier(%IR.Clause{} = clause, context, source_context) do
    type_js = encode_as_string("generator", true)

    encode_as_object(
      [type: type_js] ++
        encode_clause_properties(clause, context, source_context) ++
        generator_frame_properties(context)
    )
  end

  defp encode_comprehension_qualifier(
         %IR.ComprehensionBitstringGenerator{} = generator,
         context,
         source_context
       ) do
    type_js = encode_as_string("bitstring_generator", true)
    match_js = encode_ir(generator.match, %{context | pattern?: true})
    body_js = encode_closure(generator.body, source_context)

    encode_as_object(
      [type: type_js, match: match_js, body: body_js] ++ generator_frame_properties(context)
    )
  end

  defp encode_comprehension_qualifier(
         %IR.ComprehensionFilter{expression: expr},
         context,
         _source_context
       ) do
    type_js = encode_as_string("filter", true)
    encode_as_object(type: type_js, filter: encode_closure(expr, context))
  end

  # The BEAM makes a function of each generator. It runs the generator's guards, the filters after
  # it and the source of the next generator, whose function is nested in it. The last one runs the
  # body. The first generator's source runs in the function around the comprehension.
  #
  # Returns the encoded qualifiers and the context to encode the body with.
  defp encode_comprehension_qualifiers(comprehension, context) do
    own_arity = comprehension_own_arity(comprehension)
    reducer_clauses = comprehension.reducer && comprehension.reducer.clauses
    body = [comprehension.mapper, reducer_clauses]

    {qualifiers_js, body_context} =
      encode_comprehension_qualifiers(comprehension.qualifiers, own_arity, body, context)

    {"[#{Enum.join(qualifiers_js, ", ")}]", body_context}
  end

  defp encode_comprehension_qualifiers([], _own_arity, _body, context), do: {[], context}

  defp encode_comprehension_qualifiers([qualifier | rest], own_arity, body, context) do
    qualifier_context =
      case qualifier do
        %IR.ComprehensionFilter{} ->
          context

        generator ->
          free_variables = IR.free_variables([%{generator | body: nil}, rest, body])
          %{context | fun_arity: own_arity + MapSet.size(free_variables)}
      end

    qualifier_js = encode_comprehension_qualifier(qualifier, qualifier_context, context)

    {rest_js, body_context} =
      encode_comprehension_qualifiers(rest, own_arity, body, qualifier_context)

    {[qualifier_js | rest_js], body_context}
  end

  defp encode_dynamic_named_function_call(module, function, args, context) do
    module_js = encode_ir(module, context)
    function_js = encode_ir(function, context)
    args_js = encode_ir(args, context)

    # In waiting code the function is called through its waiting version.
    if context.async? do
      "(await Interpreter.asyncCallNamedFunction(#{module_js}, #{function_js}, #{args_js}, context))"
    else
      "Interpreter.callNamedFunction(#{module_js}, #{function_js}, #{args_js}, context)"
    end
  end

  # The name in the stacktrace frames of the functions that the BEAM makes of parts of a definition,
  # like a comprehension's generators or the else clauses of a with, nil when they have none.
  defp encode_generated_function_name(context) do
    if generated_function_frame?(context) do
      context
      |> anonymous_function_name()
      |> encode_as_string(true)
    end
  end

  defp encode_identifier(type, value, fields, context) do
    encoded_node = encode_as_string(node(value), true)

    encoded_fields = encode_as_array(fields, context, &encode_identifier_field/2)

    "Type.#{type}(#{encoded_node}, #{encoded_fields})"
  end

  # A Number, or a BigInt literal when a Number can't hold it exactly (a port id over 2^53), the
  # same form the client's binary_to_term/2 decoder and deserializer give it.
  defp encode_identifier_field(integer, _context) when integer > @max_safe_integer do
    "#{integer}n"
  end

  defp encode_identifier_field(integer, _context), do: to_string(integer)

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

  # Encoded as Interpreter.callNamedFunction() or asyncCallNamedFunction() instead of
  # Erlang["apply/3"]() because we can't pass the runtime context to the ported function.
  # A call spelled out in full to a server-only function raises, like a direct call to it does.
  defp encode_named_function_call(
         %IR.AtomType{value: :erlang},
         :apply,
         [module, function, args],
         context
       ) do
    with %IR.AtomType{value: module_value} <- module,
         %IR.AtomType{value: function_value} <- function,
         %IR.ListType{data: args_data} <- args,
         true <- server_only_call?({module_value, function_value, length(args_data)}, context) do
      encode_server_only_call(module, function_value, args_data, context)
    else
      _ordinary_call -> encode_dynamic_named_function_call(module, function, args, context)
    end
  end

  defp encode_named_function_call(%IR.AtomType{} = module, function, args, context) do
    arity = Enum.count(args)
    mfa = {module.value, function, arity}

    if server_only_call?(mfa, context) do
      encode_server_only_call(module, function, args, context)
    else
      class = encode_module_ref(module.value, context.module)
      args_js = encode_call_args(mfa, args, context)

      # A function in the async set is awaited wherever it's called, though code calling one is
      # waiting code anyway (see has_async_call?/2).
      if context.async? or MapSet.member?(context.async_mfas, mfa) do
        encode_waiting_remote_call(class, mfa, args_js, context.async_mfas)
      else
        key_js = encode_as_string(Atom.to_string(function) <> "/#{arity}", true)
        "#{class}[#{key_js}](#{args_js})"
      end
    end
  end

  defp encode_named_function_call(module_ir, function, args, context) do
    function_ir =
      if is_atom(function) do
        %IR.AtomType{value: function}
      else
        function
      end

    args_ir =
      if is_list(args) do
        %IR.ListType{data: args}
      else
        args
      end

    encode_dynamic_named_function_call(module_ir, function_ir, args_ir, context)
  end

  # The trailing args of a JavaScript call, each with the comma before it. The missing ones, given
  # as nil, are left out at the end and passed as null in front of a present one.
  defp encode_optional_args(args) do
    args
    |> Enum.reverse()
    |> Enum.drop_while(&is_nil/1)
    |> Enum.reverse()
    |> Enum.map_join(&", #{&1 || "null"}")
  end

  defp encode_primitive_type(type, value, as_string)

  defp encode_primitive_type(type, value, true) do
    value_str = encode_as_string(value, true)
    encode_primitive_type(type, value_str, false)
  end

  defp encode_primitive_type(type, value, false) do
    "Type.#{type}(#{value})"
  end

  # The function that raises, as an array with the atom texts of its module and name, and its arity.
  # It names the raising frame when client stacktraces are off, as messages depend on it.
  defp encode_raiser(context) do
    {function, arity} =
      if context.fun_arity do
        {anonymous_function_name(context), context.fun_arity}
      else
        {context.function, context.arity}
      end

    "[#{encode_as_string(context.module, true)}, #{encode_as_string(function, true)}, #{arity}]"
  end

  # No bundle defines a server-only function (see CallGraph.server_only_mfas/0), so a call to one
  # raises an error that names the function making it. The args are evaluated first, as in any call.
  defp encode_server_only_call(module, function, args, context) do
    module_js = encode_ir(module, context)
    function_js = encode_as_string(function, true)
    args_js = encode_as_array(args, context)

    caller_js =
      context.module
      |> Exception.format_mfa(context.function, context.arity)
      |> encode_as_string(true)

    "Interpreter.raiseServerOnlyCallError(#{module_js}, #{function_js}, #{args_js}, #{caller_js})"
  end

  # :erlang.andalso/2 and :erlang.orelse/2 are operators, and are written with JavaScript's own.
  # The operands of a chain sit side by side, so the nesting of the output does not grow with the
  # length of the chain, and each is a plain expression, which can hold an await. Every operand but
  # the last is tested as a boolean. The last one is the chain's value as it is.
  #
  # A literal run counts as one operand, so a chain that is nothing but a run has no operand to
  # test and is the run's value.
  defp encode_short_circuit(%IR.RemoteFunctionCall{function: function} = ir, context) do
    {tested, [{last, _line}]} =
      function
      |> collect_chain_operands(ir)
      |> group_literal_runs(function, context)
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

  defp has_async_call?(clauses, context) do
    MapSet.size(context.async_mfas) > 0 and
      IR.has_call_to?(clauses, context.module, context.async_mfas)
  end

  # Whether the given IR is a literal, or a map or struct with only such values in it.
  defp fixed_value?(%IR.ListType{data: data}), do: Enum.all?(data, &fixed_value?/1)

  defp fixed_value?(%IR.MapType{data: data}) do
    Enum.all?(data, fn {key, value} -> fixed_value?(key) and fixed_value?(value) end)
  end

  # %MyStruct{...}, which the transformer turns into this call.
  defp fixed_value?(%IR.RemoteFunctionCall{
         module: %IR.AtomType{},
         function: :__struct__,
         args: [%IR.ListType{} = fields]
       }),
       do: fixed_value?(fields)

  defp fixed_value?(%IR.TupleType{data: data}), do: Enum.all?(data, &fixed_value?/1)

  defp fixed_value?(ir), do: literal?(ir)

  # Whether a call to :erlang.error/1 or :erlang.error/2 with the given reason can give an error
  # whose message names the function that raises. A reason that isn't written out in the code may be one.
  defp frame_dependent_reason?(%IR.AtomType{value: value}),
    do: value in [:function_clause, :undef]

  defp frame_dependent_reason?(%struct{})
       when struct in [
              IR.AnonymousFunctionType,
              IR.BitstringType,
              IR.FloatType,
              IR.IntegerType,
              IR.ListType,
              IR.MapType,
              IR.StringType,
              IR.TupleType
            ],
       do: false

  defp frame_dependent_reason?(_ir), do: true

  # Whether the given line is written into the code: there is one, the code is not a guard, and
  # the client keeps stacktraces.
  defp frame_line?(nil, _context), do: false

  defp frame_line?(_line, %Context{guard?: true}), do: false

  defp frame_line?(_line, _context), do: Hologram.client_stacktraces?()

  # Whether the functions that the BEAM makes of parts of a definition get what the client needs for
  # their stacktrace frames.
  defp generated_function_frame?(context) do
    context.function != nil and Hologram.client_stacktraces?()
  end

  # The generator's properties that only stacktrace frames use. The context is the one its function
  # is encoded with.
  defp generator_frame_properties(context) do
    if generated_function_frame?(context), do: [arity: context.fun_arity], else: []
  end

  # Replaces each literal run among the operands of a chain with one operand that stands for the
  # whole run: {:literal_run, subject, literals}. A literal run is two or more operands in a row
  # of an :erlang.orelse/2 chain that strictly compare the same subject with a literal, which is
  # what `subject in [literals]` expands to in a guard. A run becomes a lookup in a set, and a set
  # is only named where it gets declared, so no run is looked for anywhere else.
  defp group_literal_runs(operands, :orelse, %Context{literal_sets?: true} = context) do
    operands
    |> Enum.chunk_by(fn {ir, _line} -> literal_run_subject(ir, context) end)
    |> Enum.flat_map(&merge_literal_run(&1, context))
  end

  defp group_literal_runs(operands, _function, _context), do: operands

  defp has_match_operator?(ir)

  defp has_match_operator?(%IR.MatchOperator{}), do: true

  defp has_match_operator?(ir) when is_list(ir) do
    Enum.any?(ir, &has_match_operator?/1)
  end

  defp has_match_operator?(ir) when is_tuple(ir) do
    ir
    |> Tuple.to_list()
    |> has_match_operator?()
  end

  defp has_match_operator?(ir) when is_struct(ir) do
    ir
    |> Map.values()
    |> has_match_operator?()
  end

  defp has_match_operator?(ir) when is_map(ir) do
    Enum.any?(ir, fn {key, value} -> has_match_operator?(key) || has_match_operator?(value) end)
  end

  defp has_match_operator?(_ast), do: false

  # Whether Elixir compiles a comprehension that collects into the given IR without the collector
  # function of the collectable.
  defp inline_collectable?(%IR.ListType{data: []}), do: true

  defp inline_collectable?(%IR.MapType{data: []}), do: true

  defp inline_collectable?(%IR.StringType{value: ""}), do: true

  defp inline_collectable?(%IR.BitstringType{segments: []}), do: true

  # The app's modules are compiled with the Elixir version that runs this code.
  defp inline_collectable?(ir) do
    empty_map_set?(ir) and Version.match?(System.version(), ">= 1.20.0")
  end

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
  # changes nothing for a variable, and nothing in a guard, where no expression has side effects.
  defp literal_run_subject(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :"=:=",
           args: [subject, literal]
         },
         context
       ) do
    if literal?(literal) and (context.guard? or match?(%IR.Variable{}, subject)) do
      subject
    end
  end

  defp literal_run_subject(_ir, _context), do: nil

  defp loaded_module_metadata(module) do
    if Code.ensure_loaded?(module) do
      [app: Application.get_application(module), file: Reflection.relative_source_path(module)]
    else
      []
    end
  end

  # Whether Elixir compiles the given comprehension to a plain map over its items, whose function
  # takes no accumulator. The BEAM's own comprehensions, which Elixir uses for bitstring generators,
  # count as one.
  defp mapping_comprehension?(%IR.Comprehension{
         reducer: nil,
         unique: %IR.AtomType{value: false},
         qualifiers: [
           %IR.Clause{match: %match_struct{}, guards: []}
         ],
         collectable: collectable,
         unused?: false
       })
       when match_struct in [IR.MatchPlaceholder, IR.Variable] do
    collectable in [%IR.ListType{data: []}, %IR.MapType{data: []}]
  end

  defp mapping_comprehension?(%IR.Comprehension{
         reducer: nil,
         unique: %IR.AtomType{value: false},
         qualifiers: qualifiers,
         collectable: %IR.ListType{data: []}
       }) do
    not Enum.any?(qualifiers, &is_struct(&1, IR.Clause))
  end

  defp mapping_comprehension?(_comprehension), do: false

  # A stacktrace frame reports the line the function currently running has
  # reached, so each call records its own line before it is made - the way the
  # BEAM does it. A call the AST gave no line to records nothing, and the frame
  # keeps the line it already had.
  defp maybe_encode_frame_line(js, line, context) do
    if frame_line?(line, context) do
      "(Interpreter.setFrameLine(#{line}), #{js})"
    else
      js
    end
  end

  # Turns operands that share a literal run subject into the run's one operand. A single
  # comparison stays a comparison, and so do operands that are no comparison of that kind.
  defp merge_literal_run([{first_ir, _first_line}, _second | _rest] = operands, context) do
    case literal_run_subject(first_ir, context) do
      nil ->
        operands

      subject ->
        literals =
          Enum.map(operands, fn {%IR.RemoteFunctionCall{args: [_subject, literal]}, _line} ->
            literal
          end)

        [{{:literal_run, subject, literals}, nil}]
    end
  end

  defp merge_literal_run(operands, _context), do: operands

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

  # Whether the given IR is the reason of an expanded raise, which is always an exception struct.
  defp raise_reason?(%IR.RemoteFunctionCall{function: :exception, args: [_attrs]}), do: true

  defp raise_reason?(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: Kernel.Utils},
         function: :raise,
         args: [_term]
       }),
       do: true

  defp raise_reason?(_ir), do: false

  # Whether a call passes the function that raises (see encode_raiser/1). A call whose message can't
  # depend on it doesn't, which keeps the code small. The message of an exception struct depends on
  # it only when the frame holds args, as FunctionClauseError.blame/2 then reads them. An expanded
  # raise never passes any. The body of a capture doesn't pass it either, as the BEAM's frame
  # there is the function that calls the capture, and code outside a function definition has no
  # function to name.
  defp raiser?(_mfa, _args, %Context{capture?: true}), do: false

  defp raiser?(_mfa, _args, %Context{function: nil}), do: false

  defp raiser?({:erlang, :error, 1}, [reason], _context) do
    frame_dependent_reason?(reason) and not raise_reason?(reason)
  end

  defp raiser?({:erlang, :error, 2}, [reason, _args], _context) do
    frame_dependent_reason?(reason) or struct_literal?(reason)
  end

  defp raiser?({:erlang, :error, 3}, [reason, %IR.AtomType{value: :none}, _options], _context) do
    not raise_reason?(reason)
  end

  defp raiser?({:erlang, :error, 3}, _args, _context), do: true

  defp raiser?(_mfa, _args, _context), do: false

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

  # Code encoded outside a function definition has no caller to name.
  defp server_only_call?(_mfa, %Context{function: nil}), do: false

  defp server_only_call?(mfa, _context), do: mfa in CallGraph.server_only_mfas()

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

  # Whether the BEAM merges an anonymous function called right where it's written with the given arg
  # into the function around it. These are the shapes known to be merged, any other isn't taken as
  # one. A capture from the module being compiled may be a local one, which isn't merged.
  defp simple_arg?(%IR.Variable{}, _context), do: true

  defp simple_arg?(%IR.ListType{data: data}, context) do
    Enum.all?(data, &simple_arg?(&1, context))
  end

  defp simple_arg?(%IR.TupleType{data: data}, context) do
    Enum.all?(data, &simple_arg?(&1, context))
  end

  defp simple_arg?(%IR.ConsOperator{head: head, tail: tail}, context) do
    simple_arg?(head, context) and simple_arg?(tail, context)
  end

  defp simple_arg?(%IR.AnonymousFunctionType{captured_module: module}, context) do
    module not in [nil, context.module]
  end

  defp simple_arg?(ir, _context), do: fixed_value?(ir)

  # Splits the node atom at the start of a PID, port or reference body in the external term
  # format into the node name and what follows it. term_to_binary/2 with minor_version: 2 writes
  # the node as SMALL_ATOM_UTF8_EXT when its name fits in 255 bytes and as ATOM_UTF8_EXT otherwise.
  defp split_node_atom(<<119, len::8, name::binary-size(len), rest::binary>>), do: {name, rest}
  defp split_node_atom(<<118, len::16, name::binary-size(len), rest::binary>>), do: {name, rest}

  defp struct_literal?(%IR.MapType{data: data}) do
    Enum.any?(data, &match?({%IR.AtomType{value: :__struct__}, _module}, &1))
  end

  defp struct_literal?(_ir), do: false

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

  # Encodes a statement whose code can look values up in literal sets, and declares the sets it
  # used in front of it, in a block that keeps their names to that statement. The encoder is given
  # the context that says so. The sets collected in the process dictionary on the way are taken
  # out again whatever happens, so none outlives the statement it belongs to.
  defp with_literal_sets(context, encoder) do
    context
    |> Map.put(:literal_sets?, true)
    |> encoder.()
    |> declare_literal_sets(context)
  after
    Process.delete(@literal_sets_key)
    Process.delete(@unused_variables_key)
  end

  # Puts the declarations of the literal sets collected so far in front of the given statement, in
  # a block of its own.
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
end
