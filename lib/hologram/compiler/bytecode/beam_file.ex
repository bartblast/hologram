defmodule Hologram.Compiler.Bytecode.BeamFile do
  @moduledoc false

  import Bitwise

  alias Hologram.Compiler.Bytecode.BeamFile

  defstruct module: nil, exports: nil, imports: [], functions: []

  @type t :: %BeamFile{
          module: module,
          exports: MapSet.t({atom, arity}),
          imports: [mfa],
          functions: [function_info]
        }

  # A function in BEAM order: entry is the label calls jump to, fail the func_info label (the
  # clause-failure target), location the line of the function's prefix and body the instructions
  # after the entry label.
  @type function_info :: %{
          name: atom,
          arity: arity,
          entry: pos_integer,
          fail: pos_integer,
          location: location | nil,
          body: [instruction]
        }

  @type instruction :: atom | tuple

  @type location :: {charlist, non_neg_integer}

  # Compact term tags (see beam_asm).
  @tag_i 1
  @tag_a 2

  @doc """
  Reads a module's BEAM binary: its name, exports, imports and functions.

  Atoms and literals come resolved inside the instructions. Every line instruction comes in
  OTP 29's form, `{:line, [{:location, file, line}]}` or `{:line, []}`, on every OTP version.
  `executable_line` and `debug_line` instructions keep their line index on every OTP version.

  Raises `ArgumentError` when the binary isn't a BEAM file or beam_disasm reports an error.
  Other damage, like a corrupt Code chunk, can fail with a different error.
  """
  @spec read(binary) :: t
  def read(binary) do
    case :beam_disasm.file(binary) do
      {:beam_file, module, labeled_exports, _attributes, compile_info, code} ->
        {:ok, {^module, [{:imports, imports}, {~c"Line", line_chunk}]}} =
          :beam_lib.chunks(binary, [:imports, ~c"Line"], [:allow_missing_chunks])

        line_table =
          if line_chunk == :missing_chunk,
            do: nil,
            else: decode_line_table(line_chunk, compile_info)

        %BeamFile{
          module: module,
          exports: MapSet.new(labeled_exports, fn {name, arity, _label} -> {name, arity} end),
          imports: imports,
          functions: Enum.map(code, &build_function(&1, line_table))
        }

      {:error, source, reason} when source in [:beam_lib, :beam_disasm] ->
        raise ArgumentError, "invalid BEAM file: #{inspect(reason)}"
    end
  end

  @doc """
  Decodes a BEAM file's raw Line chunk into a tuple of `{file, line}` locations, where the
  element at n - 1 is the location of line index n.

  File index 0 is named after the basename of the compile info's source, or `[]` when there's
  no source, as OTP 29's beam_disasm names it.
  """
  @spec decode_line_table(binary, keyword) :: tuple
  def decode_line_table(line_chunk, compile_info)

  def decode_line_table(
        <<0::32, _flags::32, _num_line_instrs::32, num_lines::32, _num_fnames::32, rest::binary>>,
        compile_info
      ) do
    {locations, file_names_bin} = decode_lines(rest, num_lines, 0, [])

    file_names = decode_file_names(file_names_bin, compile_info)

    locations
    |> Enum.map(fn {file_index, line} -> {elem(file_names, file_index), line} end)
    |> List.to_tuple()
  end

  def decode_line_table(line_chunk, _compile_info) do
    raise ArgumentError, "unsupported Line chunk: #{inspect(line_chunk, limit: 8)}"
  end

  defp build_function({:function, name, arity, entry, instructions}, line_table) do
    {prefix, [{:func_info, _module, _name, _arity}, {:label, ^entry} | body]} =
      Enum.split_while(instructions, &(not match?({:func_info, _module, _name, _arity}, &1)))

    fail =
      Enum.find_value(prefix, fn
        {:label, label} -> label
        _instruction -> nil
      end)

    location =
      Enum.find_value(prefix, fn
        {:line, _location} = instruction ->
          instruction
          |> normalize_line(line_table)
          |> location()

        _instruction ->
          nil
      end)

    %{
      name: name,
      arity: arity,
      entry: entry,
      fail: fail,
      location: location,
      body: Enum.map(body, &normalize_line(&1, line_table))
    }
  end

  defp decode_compact(<<byte, rest::binary>>) do
    tag = byte &&& 0b111

    cond do
      (byte &&& 0b1000) == 0 ->
        {tag, byte >>> 4, rest}

      (byte &&& 0b10000) == 0 ->
        <<next, rest::binary>> = rest
        {tag, (byte >>> 5) <<< 8 ||| next, rest}

      byte >>> 5 == 7 ->
        raise ArgumentError, "unsupported compact term with a nested length in the Line chunk"

      true ->
        decode_compact_bytes(tag, (byte >>> 5) + 2, rest)
    end
  end

  defp decode_compact_bytes(@tag_i, count, rest) do
    <<value::signed-size(^count)-unit(8), rest::binary>> = rest
    {@tag_i, value, rest}
  end

  defp decode_compact_bytes(tag, count, rest) do
    <<value::size(^count)-unit(8), rest::binary>> = rest
    {tag, value, rest}
  end

  # File index 0 is the module's own file, the rest are named in the chunk.
  defp decode_file_names(file_names_bin, compile_info) do
    names =
      for <<len::16, name::binary-size(len) <- file_names_bin>>,
        do: :unicode.characters_to_list(name)

    source = :proplists.get_value(:source, compile_info, [])

    List.to_tuple([:filename.basename(source) | names])
  end

  defp decode_lines(rest, 0, _file_index, acc), do: {Enum.reverse(acc), rest}

  # A line item may be preceded by an item that switches the current file (not counted).
  defp decode_lines(bin, remaining, file_index, acc) do
    case decode_compact(bin) do
      {@tag_a, new_file_index, rest} ->
        {@tag_i, line, rest} = decode_compact(rest)
        decode_lines(rest, remaining - 1, new_file_index, [{new_file_index, line} | acc])

      {@tag_i, line, rest} ->
        decode_lines(rest, remaining - 1, file_index, [{file_index, line} | acc])

      {tag, value, _rest} ->
        raise ArgumentError,
              "unexpected compact term in the Line chunk: tag #{tag}, value #{value}"
    end
  end

  defp location({:line, [{:location, file, line}]}), do: {file, line}
  defp location({:line, []}), do: nil

  # OTP 28's beam_disasm leaves line instructions as indexes into the Line chunk (0 = no location),
  # OTP 29's resolves them.
  defp normalize_line({:line, index}, line_table) when is_integer(index) do
    if index == 0 or line_table == nil do
      {:line, []}
    else
      {file, line} = elem(line_table, index - 1)
      {:line, [{:location, file, line}]}
    end
  end

  defp normalize_line(instruction, _line_table), do: instruction
end
