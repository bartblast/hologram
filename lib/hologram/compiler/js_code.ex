defmodule Hologram.Compiler.JsCode do
  @moduledoc false

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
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
  # A binary that is not valid UTF-8 is never escaped: a string literal is read back as text, so
  # such bytes have no spelling in one, and the callers write the binary as hex instead.
  @escapable_chars [<<0>>, "\n", "\r", "\"", "<", "\\"]

  # A compiled pattern holds a reference, which no module attribute can carry, and compiling one
  # costs more than escaping a short atom. So it is built once and kept where every process can
  # read it.
  @escapable_chars_pattern_key {__MODULE__, :escapable_chars_pattern}

  @async_manually_ported_elixir_mfas CallGraph.async_manually_ported_elixir_mfas()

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
  Encodes the given string or atom as a JavaScript string literal that can be printed into a script
  element: the quotes and backslashes a literal cannot hold raw, the line breaks it cannot span,
  and the `<` that could spell the closing tag of the element around it are escaped. With `wrap`
  set to false, returns the text of the literal without the quotes around it.

  ## Examples

      iex> encode_as_string(~S|a"b\\c</script>|)
      ~S|"a\\"b\\\\c\\u{3C}/script>"|

      iex> encode_as_string(:my_var, false)
      "my_var"
  """
  @spec encode_as_string(String.t() | atom, boolean) :: String.t()
  def encode_as_string(value, wrap \\ true)

  def encode_as_string(nil, false) do
    "nil"
  end

  def encode_as_string(value, false) do
    value
    |> to_string()
    |> escape_non_printable_and_special_chars()
  end

  def encode_as_string(value, true) do
    value
    |> encode_as_string(false)
    |> StringUtils.wrap("\"", "\"")
  end

  @doc """
  Generates the interpreter function definition JavaScript statement for the async version of the
  given ported Erlang function, the one waiting code calls (see
  `Hologram.Compiler.CallGraph.async_ported_erlang_mfas/0`).

  Raises if the function has no async version.

  ## Examples

      iex> encode_async_erlang_function(:erlang, :apply, 2, "/path/to/erlang")
      "Interpreter.defineAsyncErlangFunction(\\"erlang\\", \\"apply\\", 2, async (fun, args) => { ... });"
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

  If the function is implemented (has corresponding JavaScript code), wraps it in `Interpreter.defineErlangFunction`,
  or in `Interpreter.defineWaitingPort` when it's one of the given ports that wait for a promise (by default the ones of
  `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`).
  If the function is not implemented, generates `Interpreter.defineNotImplementedErlangFunction`.

  ## Examples

      iex> encode_erlang_function(:erlang, :+, 2, "/path/to/erlang")
      "Interpreter.defineErlangFunction(\\"erlang\\", \\"+\\", 2, (left, right) => { ... });"

      iex> encode_erlang_function(:erlang, :not_implemented, 2, "/path/to/erlang")
      "Interpreter.defineNotImplementedErlangFunction(\\"erlang\\", \\"not_implemented\\", 2);"
  """
  @spec encode_erlang_function(module, atom, integer, String.t(), [mfa]) :: String.t()
  def encode_erlang_function(
        module,
        function,
        arity,
        erlang_js_dir,
        waiting_ports \\ CallGraph.waiting_ported_mfas()
      ) do
    js_code = Compiler.get_erlang_function_js(module, function, arity, erlang_js_dir)

    if js_code do
      normalized_js_code = StringUtils.normalize_newlines(js_code)

      define =
        if {module, function, arity} in waiting_ports,
          do: "defineWaitingPort",
          else: "defineErlangFunction"

      ~s/Interpreter.#{define}(#{encode_as_string(module, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity}, #{normalized_js_code});/
    else
      ~s/Interpreter.defineNotImplementedErlangFunction(#{encode_as_string(module, true)}, #{encode_as_string(Atom.to_string(function), true)}, #{arity});/
    end
  end

  @doc """
  Generates the ERTS registration statement carrying the metadata of the given modules.

  Each bundle registers the modules it defines, so a stacktrace frame can name the application a
  module belongs to. The metadata of a module held by the given map (see
  `Hologram.Compiler.build_module_metadata/1`) is taken from it; the VM is asked for any other
  module's, and the map may be nil. Returns an empty string when client stacktraces are disabled, or
  when none of the modules has metadata to register.

  ## Examples

      iex> encode_module_metadata_registration([Aaa.Bbb], %{Aaa.Bbb => %{app: :my_app}})
      "ERTS.registerModuleMetadata({\"Aaa.Bbb\": {app: \"my_app\"}});"
  """
  @spec encode_module_metadata_registration(
          list(module),
          %{module => %{app: atom | nil}} | nil
        ) :: String.t()
  def encode_module_metadata_registration(modules, module_metadata) do
    entries =
      if Hologram.client_stacktraces?() do
        modules
        |> Enum.sort()
        |> Enum.map(fn module -> {module, module_application(module, module_metadata)} end)
        |> Enum.reject(fn {_module, app} -> is_nil(app) end)
        |> Enum.map_join(", ", fn {module, app} ->
          "#{encode_as_string(Reflection.module_name(module), true)}: {app: #{encode_as_string(app, true)}}"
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
  Generates the ERTS registration statement carrying the field names of the struct types the given
  modules define, in the order of their `defstruct`, `:__exception__` included.

  Each bundle registers the types whose `__struct__/0` it defines, and the runtime script also the
  ones the hand-written runtime builds itself, since a struct is a map, which doesn't keep the
  order. Leaves out a module that defines no struct with `defstruct`, like one with a hand-written
  `__struct__/0`. Returns an empty string when no module is left.

  A type is keyed by its name without the `Elixir.` prefix, or with a leading colon when it has no
  such prefix. A type without the prefix gets no chunk of its own, so its names are on the client
  only when a script's code calls its `__struct__/0`. A struct literal alone, which is compiled to a
  finished map, doesn't bring them.

  ## Examples

      iex> encode_struct_fields_registration([Range])
      ~S|ERTS.registerStructFields({"Range": ["first", "last", "step"]});|
  """
  @spec encode_struct_fields_registration(list(module)) :: String.t()
  def encode_struct_fields_registration(modules) do
    entries =
      modules
      |> Enum.sort()
      |> Enum.map(fn module -> {module, struct_field_names(module)} end)
      |> Enum.reject(fn {_module, names} -> is_nil(names) end)
      |> Enum.map_join(", ", fn {module, names} ->
        names_js = Enum.map_join(names, ", ", &encode_as_string/1)
        "#{encode_as_string(struct_type_key(module), true)}: [#{names_js}]"
      end)

    if entries == "" do
      ""
    else
      "ERTS.registerStructFields({#{entries}});"
    end
  end

  @doc """
  Encodes a remote call made from waiting code, given the JavaScript of the callee's module ref,
  the callee's MFA, the JavaScript of the args and the build's async set:

  1. a function in the async set is awaited, called the plain way, since that's its only version
  2. an Elixir function that isn't manually ported or whose port has a waiting version (see
     `Hologram.Compiler.CallGraph.async_manually_ported_elixir_mfas/0`), or an Erlang function with an
     async port, is awaited through its waiting version, keyed "<fun>@async/<arity>"
  3. another Erlang function outside the `:erlang` module is awaited through what
     `Interpreter.waitingFunction()` finds at run time: its waiting copy when it is a compiled
     function that has one, else the function itself
  4. anything else, like any other manually ported Elixir function or an `:erlang` function, is called
     the plain way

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

  defp capitalize_ascii(<<first, rest::binary>>) when first in ?a..?z,
    do: <<first - 32, rest::binary>>

  defp capitalize_ascii(segment), do: segment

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
  # Takes text. The callers never give it a binary that is not valid UTF-8.
  defp escape_non_printable_and_special_chars(str) do
    str
    |> escape_matches(0, :binary.matches(str, escapable_chars_pattern()), [])
    |> IO.iodata_to_binary()
  end

  # The application that owns the module, so client frames render the same "(app vsn)" prefix as
  # server frames - the version comes from ERTS.appVersions, keyed by the application named here.
  defp module_application(module, module_metadata) do
    case module_metadata do
      %{^module => %{app: app}} -> app
      _no_precomputed_metadata -> Application.get_application(module)
    end
  end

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

  # Asks the loaded module, since its IR doesn't keep the order. nil for a module that can't be loaded
  # and for one that defines no struct with defstruct.
  defp struct_field_names(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__info__, 1) do
      case module.__info__(:struct) do
        nil -> nil
        fields -> Enum.map(fields, & &1.field)
      end
    end
  end

  # IMPORTANT!
  # The twin of Type.capturedModuleName() in assets/js/type.mjs, which makes the key a type is looked
  # up by. The colon keeps :Range apart from Range. Always update both together.
  defp struct_type_key(module) do
    case Atom.to_string(module) do
      "Elixir.:" <> _rest = name -> ":" <> name
      "Elixir." <> name -> name
      name -> ":" <> name
    end
  end

  # Whether waiting code calls the given function through its waiting version, keyed
  # "<fun>@async/<arity>": every Elixir function but the manually ported ones has one (its waiting
  # copy, or else an alias of the function itself), and so do the manually ported ones and the Erlang
  # functions that have an async port.
  defp waiting_version?({module, _function, _arity} = mfa) do
    if Reflection.alias?(module) do
      not is_map_key(@manually_ported_elixir_mfas, mfa) or
        mfa in @async_manually_ported_elixir_mfas
    else
      is_map_key(@async_ported_erlang_mfas, mfa)
    end
  end
end
