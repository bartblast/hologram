defmodule Hologram.Compiler.Bytecode.BeamFile do
  @moduledoc false

  import Bitwise

  alias Hologram.Compiler.Bytecode.BeamFile

  defstruct module: nil,
            md5: nil,
            lambda_md5s: %{},
            attributes: [],
            exports: nil,
            imports: [],
            functions: [],
            records: [],
            info: nil

  # md5 is the module's MD5, the running VM's for a preloaded module (see read/1), nil for a BeamFile
  # built by hand. lambda_md5s holds the new uniq of each lambda, by name and total arity, whose new
  # uniq isn't that MD5: the ones of a rewritten module that don't run the server's code (see
  # Hologram.Compiler.CompiledErlang.beam_file/2). info is what the module's module_info/0,1 answer
  # from, nil for a BeamFile built by hand.
  @type t :: %BeamFile{
          module: module,
          md5: binary | nil,
          lambda_md5s: %{{atom, arity} => binary},
          attributes: keyword,
          exports: MapSet.t({atom, arity}),
          imports: [mfa],
          functions: [function_info],
          records: [record_def],
          info: info | nil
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

  # The attributes and compile info as the BEAM file has them, unlike the attributes field, which
  # beam_disasm sorts. Those of a preloaded module are the running VM's, and so is the MD5 (see
  # read/1). The functions come in BEAM order, and so do the exports and the NIFs, which are the ones
  # the module declares in a -nifs list.
  @type info :: %{
          attributes: keyword,
          compile: keyword,
          exports: [{atom, arity}],
          functions: [{atom, arity}],
          md5: binary,
          nifs: [{atom, arity}]
        }

  @type instruction :: atom | tuple

  @type location :: {charlist, non_neg_integer}

  # A native record definition (OTP 29+), fields in declaration order. A default comes wrapped,
  # so the atom default none doesn't read as a field without a default.
  @type record_def :: %{
          name: atom,
          exported?: boolean,
          fields: [{atom, :none | {:default, term}}]
        }

  # Compact term tags (see beam_asm).
  @tag_u 0
  @tag_i 1
  @tag_a 2
  @tag_z 7

  # Extended tag values (see beam_asm).
  @z_list 1
  @z_literal 4

  # The byte that starts each definition in the Recs chunk.
  @record_def_marker 5

  @doc """
  Returns the literals whose external term format holds the given bytes, like the name of an atom,
  from the BEAM code given as `:beam_lib` takes it: a file path or the binary. The other literals
  aren't decoded.
  """
  @spec literals_with(charlist | binary, binary) :: [term]
  def literals_with(beam_source, bytes) do
    {:ok, {_module, [{~c"LitT", lit_chunk}]}} =
      :beam_lib.chunks(beam_source, [~c"LitT"], [:allow_missing_chunks])

    for encoded_literal <- encoded_literals(lit_chunk),
        :binary.match(encoded_literal, bytes) != :nomatch,
        do: decode_literal(encoded_literal)
  end

  @doc """
  Reads a module's BEAM binary: its name, MD5, attributes, exports, imports, functions, native
  record definitions and the info its `module_info/0,1` answer from.

  Atoms and literals come resolved inside the instructions. Every line instruction comes in
  OTP 29's form, `{:line, [{:location, file, line}]}` or `{:line, []}`, on every OTP version.
  `executable_line` and `debug_line` instructions keep their line index on every OTP version.
  Records come from the Recs chunk in definition order, and are `[]` when the module has none,
  as on OTP versions before 29. In a module that calls `load_nif` without a `-nifs` list the
  `nif_start` instructions are left out, since they don't tell which functions are NIFs there. The
  MD5 is the binary's `:beam_lib.md5/1`, which a module loaded from this binary gives as
  `module_info(:md5)` and as the new_uniq of the funs it makes.

  A module that's preloaded into the VM, like `:erlang`, comes as the running VM has it, which isn't
  always as its BEAM file has it. The MD5, the attributes and the compile info are the ones the VM
  gives. When the VM's copy has no line table, as everywhere but on Windows, the functions and the line
  instructions have no locations.

  Raises `ArgumentError` when the binary isn't a BEAM file or beam_disasm reports an error.
  Other damage, like a corrupt Code chunk, can fail with a different error.
  """
  @spec read(binary) :: t
  def read(binary) do
    case :beam_disasm.file(binary) do
      {:beam_file, module, labeled_exports, attributes, compile_info, code} ->
        {:ok,
         {^module,
          [
            {:imports, imports},
            {~c"Attr", attr_chunk},
            {~c"CInf", cinf_chunk},
            {~c"Line", line_chunk},
            {~c"Recs", recs_chunk}
          ]}} =
          :beam_lib.chunks(
            binary,
            [:imports, ~c"Attr", ~c"CInf", ~c"Line", ~c"Recs"],
            [:allow_missing_chunks]
          )

        {:ok, {^module, md5}} = :beam_lib.md5(binary)

        line_table =
          if line_chunk == :missing_chunk,
            do: nil,
            else: decode_line_table(line_chunk, compile_info)

        functions =
          code
          |> Enum.map(&build_function(&1, line_table))
          |> drop_undeclared_nif_starts()

        exports = MapSet.new(labeled_exports, fn {name, arity, _label} -> {name, arity} end)

        beam_file = %BeamFile{
          module: module,
          md5: md5,
          attributes: attributes,
          exports: exports,
          imports: imports,
          functions: functions,
          records: read_records(binary, module, recs_chunk),
          info: build_info(attr_chunk, cinf_chunk, exports, functions, md5)
        }

        as_in_vm(beam_file)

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

  @doc """
  Decodes a BEAM file's raw Recs chunk into native record definitions, in chunk order.

  `atoms` is the atom table as beam_lib's `:atoms` chunk gives it, `{index, atom}` pairs, and
  `literals` the literal table as a tuple, with literal index i at element i. Raises
  `ArgumentError` on an unsupported chunk version, a truncated chunk header, an unexpected term
  or an atom index missing from the atom table.
  """
  @spec decode_records(binary, [{pos_integer, atom}], tuple) :: [record_def]
  def decode_records(recs_chunk, atoms, literals)

  def decode_records(<<0::32, count::32, _total_fields::32, defs::binary>>, atoms, literals) do
    atom_table = Map.new(atoms)

    {records, _rest} =
      decode_repeated(defs, count, &decode_record_def(&1, atom_table, literals), [])

    records
  end

  def decode_records(<<version::32, _rest::binary>>, _atoms, _literals) when version != 0 do
    raise ArgumentError, "unsupported Recs chunk version #{version}"
  end

  def decode_records(recs_chunk, _atoms, _literals) do
    raise ArgumentError,
          "truncated Recs chunk: #{byte_size(recs_chunk)} bytes, the header needs 12"
  end

  # Gives a preloaded module as the running VM has it (see read/1), and any other one as it is. A
  # preloaded module is always loaded, so module_info/1 loads nothing.
  defp as_in_vm(%BeamFile{module: module} = beam_file) do
    if module in :erlang.pre_loaded() do
      md5 = module.module_info(:md5)

      info = %{
        beam_file.info
        | attributes: module.module_info(:attributes),
          compile: module.module_info(:compile),
          md5: md5
      }

      preloaded = %{beam_file | md5: md5, info: info}

      if preloaded_locations?(module), do: preloaded, else: strip_locations(preloaded)
    else
      beam_file
    end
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

  defp build_info(attr_chunk, cinf_chunk, exports, functions, md5) do
    names = Enum.map(functions, &{&1.name, &1.arity})

    nifs =
      for %{arity: arity, body: body, name: name} <- functions,
          :nif_start in body,
          do: {name, arity}

    %{
      attributes: decode_term_chunk(attr_chunk),
      compile: decode_term_chunk(cinf_chunk),
      exports: Enum.filter(names, &MapSet.member?(exports, &1)),
      functions: names,
      md5: md5,
      nifs: nifs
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

      # More than 8 bytes: a nested unsigned term gives the byte count minus 9.
      byte >>> 5 == 7 ->
        {@tag_u, extra_count, rest} = decode_compact(rest)
        decode_compact_bytes(tag, extra_count + 9, rest)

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

  # The literals come from the BEAM files the compiler reads, as trusted as the code in them.
  # sobelow_skip ["Misc.BinToTerm"]
  defp decode_literal(encoded_literal), do: :erlang.binary_to_term(encoded_literal)

  defp decode_literals(lit_chunk) do
    lit_chunk
    |> encoded_literals()
    |> Enum.map(&decode_literal/1)
    |> List.to_tuple()
  end

  defp decode_record_atom(bin, atom_table) do
    case decode_compact(bin) do
      {@tag_a, index, rest} when index > 0 -> {fetch_record_atom(atom_table, index), rest}
      {tag, value, _rest} -> raise_unexpected_record_term(tag, value)
    end
  end

  defp decode_record_def(<<@record_def_marker, bin::binary>>, atom_table, literals) do
    {name, after_name} = decode_record_atom(bin, atom_table)
    {exported?, after_flag} = decode_record_atom(after_name, atom_table)

    if not is_boolean(exported?) do
      raise ArgumentError, "unexpected export flag in the Recs chunk: #{inspect(exported?)}"
    end

    {fields, rest} = decode_record_fields(after_flag, atom_table, literals)

    {%{name: name, exported?: exported?, fields: fields}, rest}
  end

  defp decode_record_def(<<byte, _rest::binary>>, _atom_table, _literals) do
    raise ArgumentError, "unexpected record definition marker in the Recs chunk: #{byte}"
  end

  defp decode_record_default(bin, atom_table, literals) do
    case decode_compact(bin) do
      {@tag_u, 0, rest} ->
        {:none, rest}

      {@tag_i, value, rest} ->
        {{:default, value}, rest}

      {@tag_a, 0, rest} ->
        {{:default, []}, rest}

      {@tag_a, index, rest} ->
        {{:default, fetch_record_atom(atom_table, index)}, rest}

      {@tag_z, @z_literal, rest} ->
        {index, rest} = decode_record_unsigned(rest)
        {{:default, elem(literals, index)}, rest}

      {tag, value, _rest} ->
        raise_unexpected_record_term(tag, value)
    end
  end

  defp decode_record_field(bin, atom_table, literals) do
    {field, after_field} = decode_record_atom(bin, atom_table)
    {default, rest} = decode_record_default(after_field, atom_table, literals)

    {{field, default}, rest}
  end

  # An extended list of field and default pairs.
  defp decode_record_fields(bin, atom_table, literals) do
    after_list_tag =
      case decode_compact(bin) do
        {@tag_z, @z_list, rest} -> rest
        {tag, value, _rest} -> raise_unexpected_record_term(tag, value)
      end

    {length, pairs} = decode_record_unsigned(after_list_tag)

    decode_repeated(pairs, div(length, 2), &decode_record_field(&1, atom_table, literals), [])
  end

  defp decode_record_unsigned(bin) do
    case decode_compact(bin) do
      {@tag_u, value, rest} -> {value, rest}
      {tag, value, _rest} -> raise_unexpected_record_term(tag, value)
    end
  end

  defp decode_repeated(bin, 0, _decode, acc), do: {Enum.reverse(acc), bin}

  defp decode_repeated(bin, count, decode, acc) do
    {item, rest} = decode.(bin)
    decode_repeated(rest, count - 1, decode, [item | acc])
  end

  # A stripped BEAM file has neither an Attr nor a CInf chunk, and a module loaded from it gives [].
  defp decode_term_chunk(:missing_chunk), do: []

  # The chunks come from the BEAM files the compiler reads, as trusted as the code in them.
  # sobelow_skip ["Misc.BinToTerm"]
  defp decode_term_chunk(chunk), do: :erlang.binary_to_term(chunk)

  # erlc puts nif_start at the start of each function that load_nif can replace: the ones in the
  # module's -nifs list or, in a module that calls load_nif without such a list, all of them,
  # module_info/0 included. There it says nothing about which functions are NIFs, so it's dropped and
  # the functions compile as written. With a list it stays, and marks the declared NIFs.
  defp drop_undeclared_nif_starts(functions) do
    all_marked? =
      Enum.any?(functions, &(&1.name == :module_info and &1.arity == 0 and :nif_start in &1.body))

    if all_marked? do
      Enum.map(functions, fn function ->
        %{function | body: List.delete(function.body, :nif_start)}
      end)
    else
      functions
    end
  end

  # LitT: the uncompressed size (0 when stored uncompressed), then the literal count and each
  # literal in the external term format.
  defp encoded_literals(:missing_chunk), do: []

  defp encoded_literals(<<0::32, _count::32, literals::binary>>) do
    for <<len::32, encoded_literal::binary-size(len) <- literals>>, do: encoded_literal
  end

  # Compressed literals come from the BEAM files the compiler reads, never from a request.
  # sobelow_skip ["DOS.Decompression"]
  defp encoded_literals(<<_size::32, compressed::binary>>) do
    encoded_literals(<<0::32, :zlib.uncompress(compressed)::binary>>)
  end

  defp fetch_record_atom(atom_table, index) do
    case Map.fetch(atom_table, index) do
      {:ok, atom} ->
        atom

      :error ->
        raise ArgumentError, "atom index #{index} in the Recs chunk is not in the atom table"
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

  # Whether the VM's copies of the preloaded modules have locations. All of them are built the same way,
  # and no API tells whether a module has a Line chunk, so an error raised in the Erlang code of one of
  # them shows it. The compile info can't stand in for it: on Windows the copies have none, but keep
  # their locations. The text that isn't an integer is the module's name, since the compiler warns about
  # a literal one.
  defp preloaded_locations?(module) do
    module
    |> Atom.to_string()
    |> :erlang.binary_to_integer()
  rescue
    ArgumentError ->
      [{:erlang, :binary_to_integer, _args, info} | _entries] = __STACKTRACE__
      Keyword.has_key?(info, :line)
  end

  @spec raise_unexpected_record_term(non_neg_integer, integer) :: no_return
  defp raise_unexpected_record_term(tag, value) do
    raise ArgumentError, "unexpected compact term in the Recs chunk: tag #{tag}, value #{value}"
  end

  # Atoms and LitT are read only for a module with records, so reading one without them doesn't
  # deserialize its literal table.
  defp read_records(_binary, _module, :missing_chunk), do: []

  defp read_records(binary, module, recs_chunk) do
    {:ok, {^module, [{:atoms, atoms}, {~c"LitT", lit_chunk}]}} =
      :beam_lib.chunks(binary, [:atoms, ~c"LitT"], [:allow_missing_chunks])

    decode_records(recs_chunk, atoms, decode_literals(lit_chunk))
  end

  # The form that a BEAM file without the Line chunk is read into.
  defp strip_locations(beam_file) do
    functions =
      Enum.map(beam_file.functions, fn function ->
        %{function | location: nil, body: Enum.map(function.body, &strip_line/1)}
      end)

    %{beam_file | functions: functions}
  end

  defp strip_line({:line, _location}), do: {:line, []}
  defp strip_line(instruction), do: instruction
end
