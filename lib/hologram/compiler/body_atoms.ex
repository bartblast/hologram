defmodule Hologram.Compiler.BodyAtoms do
  @moduledoc false

  # Finds the atoms that rendered JS names only inside function bodies, like the "archived" of a
  # clause head. On the BEAM such an atom exists once the module is loaded, but the client makes its
  # term only when the code runs, or never when the code just compares the atom's text.
  #
  # The atoms are found in the JS text, by the forms that Hologram.Compiler.Bytecode and
  # Hologram.Compiler.JsCode write and the ones hand-written ports use. A wrong hit only gives an
  # atom too many. Calls to the runtime classes can have their short names (see
  # Hologram.Compiler.Bytecode.SharedNames).

  # A double-quoted string. The compiler escapes line breaks, so a lone quote in a comment or a regex
  # of a port can throw off the matching only up to the end of its line. The quantifiers are
  # possessive, so that a long string doesn't run into PCRE's limits.
  @string ~S/"[^"\\\n]*+(?:\\.[^"\\\n]*+)*+"/

  @interpreter ~S/(?<![\w$])\$?Interpreter[._]/

  @type_class ~S/(?<![\w$])\$?Type[._]/

  # The helpers of the runtime's own JS that make the alias of the module named by their first arg.
  # Interpreter.raiseFunctionClauseError() makes it when the stacktrace is boxed.
  @alias_helper "(?:#{@type_class}(?:errorStruct|struct)" <>
                  "|#{@interpreter}(?:raiseError|raiseFunctionClauseError)" <>
                  "|(?<![\\w$])\\$\\.#exceptionStruct)"

  @missing_module "#{@interpreter}missingModule\\(\\s*"

  # A module's global, plain or in the forms Hologram.Compiler.JsCode.encode_module_ref/2 and
  # Hologram.Compiler.Bytecode.SharedNames give it.
  @module_ref "(?:[\\w$]+(?:\\(\\))?|\\(globalThis\\.[\\w$]+ \\?\\? #{@missing_module}#{@string}\\)\\))"

  # The define functions that put a function on a module.
  @define_erlang "#{@interpreter}define(?:(?:Async|NotImplemented)?Erlang|Pausable)Function(?:Copy)?\\(\\s*"

  @doc """
  Returns the sorted texts of the atoms that the function bodies in the given JS name, without the
  ones that the JS makes anyway as it loads: the atoms in the constants of compiled modules, and the
  names of the modules and functions it defines.
  """
  @spec list(String.t()) :: [String.t()]
  def list(js) do
    made_on_load =
      js
      |> made_on_load()
      |> MapSet.new()

    js
    |> body_atoms()
    |> MapSet.new()
    |> MapSet.difference(made_on_load)
    |> Enum.sort()
  end

  @doc """
  Returns the sorted texts of the atoms that the function bodies in the given JS name and of the ones
  that the JS makes as it loads (see `list/1`). For JS whose atoms must be known before it loads.
  """
  @spec list_all(String.t()) :: [String.t()]
  def list_all(js) do
    (body_atoms(js) ++ made_on_load(js))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the sorted texts of the atoms that the given JS makes with literal `Type.atom("...")` and
  `Type.alias("...")` calls, wherever they are, with the helpers that take a module's name as their
  first arg, like `Type.struct("...", data)`, and with `Type.isStruct(term, "...")`. For the runtime's
  own JS files, whose other strings are mostly not atoms.
  """
  @spec list_literals(String.t()) :: [String.t()]
  def list_literals(js) do
    helper_aliases =
      strings("#{@alias_helper}\\(\\s*(#{@string})", js) ++ struct_check_names(js)

    js
    |> atoms_and_aliases()
    |> Enum.concat(Enum.map(helper_aliases, &"Elixir.#{&1}"))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp atoms_and_aliases(js) do
    atoms = strings("#{@type_class}atom\\(\\s*(#{@string})", js)
    aliases = strings("#{@type_class}alias\\(\\s*(#{@string})", js)

    atoms ++ Enum.map(aliases, &"Elixir.#{&1}")
  end

  defp body_atoms(js) do
    bodies_js = Regex.replace(constants_regex(), js, "")

    Enum.concat([
      atoms_and_aliases(bodies_js),
      strings("\\bcase (#{@string}):", bodies_js),
      strings("#{@type_class}isRecordTuple\\(\\s*[\\w$]+,\\s*(#{@string})", bodies_js),
      native_record_names(bodies_js),
      call_target_names(bodies_js),
      port_words(bodies_js)
    ])
  end

  # The line a compiled module declares its constants on.
  defp constants_regex, do: ~r/^const c0 = .*$/m

  # The names of the modules and functions that the JS defines. The code of a compiled module has its
  # name in the variable m.
  defp defined_names(js) do
    erlang_modules = strings("#{@define_erlang}(#{@string})", js)
    compiled_modules = strings("(?m:^)const m = (#{@string});", js)
    functions = strings("#{@define_erlang}(?:m|#{@string}),\\s*(#{@string})", js)

    # The entries that Hologram.Compiler.render_ported_functions/2 writes name a function like "map/2".
    ported_functions =
      for key <- strings("\\[#{@string}, (#{@string}), \"(?:public|private)\", ", js),
          do: String.replace(key, ~r'/\d+\z', "")

    erlang_modules ++ compiled_modules ++ functions ++ ported_functions
  end

  # The atoms in the constants of compiled modules, and the names of the modules and functions.
  defp made_on_load(js) do
    constants_js =
      constants_regex()
      |> Regex.scan(js)
      |> Enum.join("\n")

    atoms_and_aliases(constants_js) ++ defined_names(js)
  end

  # The module, record and field names in the native record calls. The fields are the first array of a
  # call that has them, and nothing before its end but these names is a string.
  defp native_record_names(js) do
    record_call =
      "(?:#{@interpreter}(?:isNativeRecordOf|getNativeRecordField|createNativeRecord|updateNativeRecord)" <>
        "|#{@type_class}nativeRecordGet)"

    strings_in("#{record_call}\\(((?:#{@string}|[^\"()\\]]++)*+)", js)
  end

  # The modules and functions that the JS calls or captures.
  defp call_target_names(js) do
    # The key a function has on its module, like "map/2" or "map@async/2".
    keyed_functions =
      for key <- strings("\\[(#{@string})\\]", js),
          [_key, name] <- [Regex.run(~r'\A(.*?)(?:@async)?/\d+\z's, key)],
          do: name

    server_only_functions =
      strings(
        "#{@interpreter}raiseServerOnlyCallError\\(\\s*(?:[\\w$]+|[\\w$.]+\\(#{@string}\\)),\\s*(#{@string})",
        js
      )

    waiting_functions =
      strings("#{@interpreter}waitingFunction\\(\\s*#{@module_ref},\\s*(#{@string})", js)

    missing_modules = strings("#{@missing_module}(#{@string})", js)

    keyed_functions ++ server_only_functions ++ waiting_functions ++ missing_modules
  end

  # The words in the hand-written ports that look like atoms. A port can name an atom in many ways, like
  # in a variable, a comparison or an arg of a helper, so every string counts. The code of a port is
  # indented, so it ends at the next statement that isn't.
  defp port_words(js) do
    for port_js <- Regex.split(~r/^(?=\$?Interpreter[._]|\(\(\) => |const )/m, js),
        port_js =~ ~r/\AInterpreter\.define(?:Async)?ErlangFunction\("/,
        word <- all_strings(port_js),
        word =~ ~r/\A[a-z_][A-Za-z0-9_@]*[?!]?\z/,
        do: word
  end

  # The module names in the Type.isStruct(term, "...") calls. The term can be any expression, so the
  # whole arg list is matched first, up to its closing parenthesis. It's matched in a lookahead, so
  # that a call inside the term is found too.
  defp struct_check_names(js) do
    args = "(?<args>\\((?:#{@string}|[^\"()]|(?&args))*+\\))"

    for args_js <- captures("#{@type_class}isStruct(?=#{args})", js),
        [_match, name] <- [Regex.run(~r/,\s*(#{@string})\s*,?\s*\)\z/, args_js)],
        do: string_text(name)
  end

  # The texts of the strings that the pattern's group captures.
  defp strings(pattern, js) do
    pattern
    |> captures(js)
    |> Enum.map(&string_text/1)
  end

  # The texts of all strings in the parts of the JS that the pattern's group captures.
  defp strings_in(pattern, js) do
    pattern
    |> captures(js)
    |> Enum.flat_map(&all_strings/1)
  end

  defp all_strings(js) do
    ~r/#{@string}/
    |> Regex.scan(js)
    |> Enum.map(fn [string] -> string_text(string) end)
  end

  # What the pattern's group captures. A string that the pattern doesn't match from outside is skipped
  # whole, so nothing in it is taken for code. The patterns are all written in this module.
  # sobelow_skip ["DOS.Regex"]
  defp captures(pattern, js) do
    "#{pattern}|#{@string}(*SKIP)(*FAIL)"
    |> Regex.compile!()
    |> Regex.scan(js, capture: :all_but_first)
    |> List.flatten()
  end

  # The text of a string, without its quotes and with the escapes that
  # Hologram.Compiler.JsCode.encode_as_string/2 writes undone.
  defp string_text(string) do
    text = binary_part(string, 1, byte_size(string) - 2)

    Regex.replace(~r/\\(?:u\{([0-9A-Fa-f]+)\}|(.))/, text, fn
      _match, "", "n" -> "\n"
      _match, "", "r" -> "\r"
      _match, "", char -> char
      _match, code_point, _char -> <<String.to_integer(code_point, 16)::utf8>>
    end)
  end
end
