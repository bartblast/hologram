defmodule Hologram.Compiler.Bytecode.SharedNames do
  @moduledoc false

  # Gives the output of Hologram.Compiler.Bytecode short names for what it uses from the runtime.
  # esbuild shortens a variable's name, but not a property's, so a bundle would spell out
  # `Type.tupleGet(` or a module's global at every use. The compiled code of a bundle calls variables
  # instead, which one block of declarations at the bundle's compiled modules sets.
  #
  # The names are replaced in the text of the compiled JS, which works because of what the compiler
  # writes: strings only in double quotes, and no comments, template literals or regex literals. So
  # what's not in a double-quoted string is code. Atoms, binaries and function names come from the
  # compiled module and can hold any text, but they are always in such strings.

  # A static method of a runtime class, or the global of a module with its name as a JS string.
  @type name :: {:method, String.t(), String.t()} | {:module, String.t(), String.t()}

  @doc """
  Replaces the calls to static methods of the runtime classes and to `Number.isSafeInteger` in the
  given compiled JS, and the module references `Hologram.Compiler.Encoder.encode_module_ref/2` makes,
  with short names. Returns the new JS and the names it needs declared (see `declarations_js/1`).
  """
  @spec extract(String.t()) :: {String.t(), MapSet.t(name)}
  def extract(js) do
    {parts, names, position} =
      regex()
      |> Regex.scan(js, return: :index)
      |> Enum.reduce({[], MapSet.new(), 0}, fn [{start, length} | groups],
                                               {parts, names, position} ->
        before = binary_part(js, position, start - position)

        case name(groups, js) do
          nil ->
            string = binary_part(js, start, length)
            {[parts, before, string], names, start + length}

          name ->
            {[parts, before, use_js(name)], MapSet.put(names, name), start + length}
        end
      end)

    rest = binary_part(js, position, byte_size(js) - position)

    {IO.iodata_to_binary([parts, rest]), names}
  end

  @doc """
  Returns the JS that declares the given names, one statement per runtime class and per module, or an
  empty string when there are none. The declarations read the classes, so they have to be where the
  classes are in scope.
  """
  @spec declarations_js(Enumerable.t(name)) :: String.t()
  def declarations_js(names) do
    {methods, modules} =
      names
      |> Enum.sort()
      |> Enum.split_with(&match?({:method, _class, _method}, &1))

    methods_js =
      methods
      |> Enum.chunk_by(fn {:method, class, _method} -> class end)
      |> Enum.map(fn [{:method, class, _method} | _rest] = class_methods ->
        fields =
          Enum.map_join(class_methods, ", ", fn {:method, _class, method} = name ->
            "#{method}: #{variable(name)}"
          end)

        "const {#{fields}} = #{class};"
      end)

    # The global is read at every use, since a script that loads later can be the one that defines the
    # module.
    modules_js =
      Enum.map(modules, fn {:module, class, string} = name ->
        "const #{variable(name)} = () => globalThis.#{class} ?? Interpreter.missingModule(#{string});"
      end)

    Enum.join(methods_js ++ modules_js, "\n")
  end

  # The name a match is for, by its groups. A string has none.
  defp name([], _js), do: nil

  defp name([class, string], js), do: {:module, part(js, class), part(js, string)}

  # The groups of a module reference didn't take part in the match.
  defp name([_module_class, _module_string, class, method], js) do
    {:method, part(js, class), part(js, method)}
  end

  defp part(js, {start, length}), do: binary_part(js, start, length)

  # Matches a string first, so that nothing inside one is taken for code. The quantifiers over a
  # string's characters are possessive, so that a long one doesn't run into PCRE's limits.
  # A class name after a word character, a dollar sign or a dot is a part of another name.
  defp regex do
    ~r/
      "[^"\\]*+(?:\\.[^"\\]*+)*+"
      | \(globalThis\.([\w$]+)[ ]\?\?[ ]Interpreter\.missingModule\(("[^"\\]*+(?:\\.[^"\\]*+)*+")\)\)
      | (?<![\w$.])(Type|Interpreter|Bitstring|HologramBoxedError|Number(?=\.isSafeInteger\())\.(\w+)\(
    /xs
  end

  defp use_js({:method, _class, _method} = name), do: variable(name) <> "("

  defp use_js({:module, _class, _string} = name), do: variable(name) <> "()"

  defp variable({:method, class, method}), do: "$#{class}_#{method}"

  defp variable({:module, class, _string}), do: "$module_#{class}"
end
