defmodule Hologram.Test.BytecodeRunner do
  @moduledoc false

  # Runs Erlang functions compiled by the bytecode compiler on the real JS runtime under node, and
  # the same functions on the BEAM, so tests can check the compiled code behaves like the original.

  import ExUnit.Assertions

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.NativeRecord

  @root Path.expand("../../..", __DIR__)

  @result_marker "BYTECODE_RUNNER_RESULT "

  @js_term_types %{
    "anonymous_function" => :anonymous_function,
    "native_record" => :native_record,
    "pid" => :pid,
    "port" => :port,
    "reference" => :reference
  }

  @type call :: {atom, [term | {:js, String.t()}]}

  @type result :: {:ok, term} | {:error, atom, term}

  @families [
    Instructions.Moves,
    Instructions.Calls,
    Instructions.Collections,
    Instructions.Binaries,
    Instructions.Exceptions,
    Instructions.Funs,
    Instructions.Records
  ]

  @doc """
  Compiles Erlang module source, with its own -module and -export, to a BEAM binary.
  """
  @spec compile_erlang(String.t()) :: binary
  def compile_erlang(source) do
    forms =
      source
      |> String.to_charlist()
      |> :merl.quote()

    {:ok, _module, binary} = :compile.forms(forms, [:binary])

    binary
  end

  @doc """
  Returns the keys of the instructions the module's functions use, without module_info/0,1:
  the opcode, or `{opcode, name}` for named instructions like `{:test, :is_list, ...}`.
  """
  @spec instruction_keys(binary | BeamFile.t()) :: MapSet.t(atom | {atom, atom})
  def instruction_keys(binary_or_beam_file) do
    for function <- without_module_info(beam_file(binary_or_beam_file)).functions,
        instruction <- function.body,
        into: MapSet.new(),
        do: instruction_key(instruction)
  end

  @doc """
  Compiles the module with the bytecode compiler, runs the calls on the JS runtime under node
  and returns one result per call: `{:ok, term}` or `{:error, kind, value}` for a raised term.

  An arg is any term `Hologram.Compiler.Bytecode.Constant.encode/1` takes, external funs
  included, or `{:js, expression}` for pids, ports, refs and local funs, which come back as
  `{:js_term, type, inspect_text}`. Any other JS exception or a failed run raises with node's
  output. Options:

    * `:families` - the instruction families to compile with (default: the real ones)
    * `:functions`, `:skip` - the options of `Hologram.Compiler.Bytecode.compile/3` for the main
      module (default: compile all functions, skip none)
    * `:other_modules` - BEAM binaries of modules the main module calls, compiled with the same
      families and put before the main module's JS (default: none)
    * `:setup_js` - JS statements run after the module's JS and before the calls (default: none)
  """
  @spec run_js(binary | BeamFile.t(), [call], Path.t(), keyword) :: [result]
  def run_js(binary_or_beam_file, calls, tmp_dir, opts \\ []) do
    binary_or_beam_file
    |> run_js_with_error_info(calls, tmp_dir, opts)
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Loads the BEAM binary and applies each call, returning one result per call: `{:ok, term}` or
  `{:error, kind, reason}`. Options:

    * `:other_modules` - BEAM binaries of modules the main module calls, loaded before it
      (default: none)
  """
  @spec run_beam(binary, [{atom, [term]}], keyword) :: [result]
  def run_beam(binary, calls, opts \\ []) do
    binary
    |> run_beam_with_error_info(calls, opts)
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Compiles the Erlang source once, runs the calls on the BEAM and on the JS runtime, and asserts
  each call gives the same result: equal values (`===`), or errors with the same kind, reason and
  error_info map of the top stacktrace frame (nil when it has none). Takes the options of
  `run_js/4`, and passes `:other_modules` to `run_beam/3` too. Also:

    * `:beam_results` - a map of calls to the values they return, `{:ok, term}`, that stand in
      for the BEAM's, for calls whose results differ between the BEAM's JITs (default: none)
  """
  @spec assert_runs_like_beam(String.t(), [{atom, [term]}], Path.t(), keyword) :: :ok
  def assert_runs_like_beam(source, calls, tmp_dir, opts \\ []) do
    binary = compile_erlang(source)
    overrides = Keyword.get(opts, :beam_results, %{})

    beam_results =
      binary
      |> run_beam_with_error_info(calls, Keyword.take(opts, [:other_modules]))
      |> Enum.zip_with(calls, fn beam_result, call ->
        case overrides do
          %{^call => result} -> {result, nil}
          %{} -> beam_result
        end
      end)

    js_results = run_js_with_error_info(binary, calls, tmp_dir, opts)

    [calls, beam_results, js_results]
    |> Enum.zip()
    |> Enum.each(fn {call, beam_result, js_result} ->
      assert_same_result(call, beam_result, js_result)
    end)
  end

  # Like run_js/4, with each result paired with the error_info map of the top stacktrace frame
  # (nil for a value or an error without one).
  defp run_js_with_error_info(binary_or_beam_file, calls, tmp_dir, opts) do
    families = Keyword.get(opts, :families, @families)
    beam_file = without_module_info(beam_file(binary_or_beam_file))

    module_js =
      opts
      |> Keyword.get(:other_modules, [])
      |> Enum.map(&other_module_js(&1, families))
      |> Enum.concat([
        Bytecode.compile(beam_file, families, Keyword.take(opts, [:functions, :skip]))
      ])
      |> Enum.join("\n")

    script_path = Path.join(tmp_dir, "run.mjs")

    File.write!(
      script_path,
      script_js(beam_file.module, module_js, Keyword.get(opts, :setup_js, ""), calls)
    )

    {output, status} =
      System.cmd(
        node!(),
        [
          "--no-warnings",
          "--require",
          Path.join(@root, "assets/node_modules/jsdom-global/register.js"),
          script_path
        ],
        cd: tmp_dir,
        stderr_to_stdout: true
      )

    if status != 0 do
      raise "node failed with exit status #{status}:\n#{output}"
    end

    results =
      for line <- String.split(output, ["\r\n", "\n"]),
          String.starts_with?(line, @result_marker),
          do: decode_result(String.replace_prefix(line, @result_marker, ""))

    if length(results) != length(calls) do
      raise "expected #{length(calls)} results from node, got #{length(results)}:\n#{output}"
    end

    results
  end

  # Like run_beam/3, with each result paired with the error_info map of the top stacktrace frame
  # (nil for a value or an error without one).
  defp run_beam_with_error_info(binary, calls, opts) do
    opts
    |> Keyword.get(:other_modules, [])
    |> Enum.each(&load_binary!/1)

    module = load_binary!(binary)

    Enum.map(calls, fn {name, args} ->
      try do
        {{:ok, apply(module, name, args)}, nil}
      catch
        kind, reason -> {{:error, kind, reason}, top_frame_error_info(__STACKTRACE__)}
      end
    end)
  end

  defp top_frame_error_info([{_module, _function, _arity_or_args, location} | _frames]),
    do: Keyword.get(location, :error_info)

  defp top_frame_error_info(_stacktrace), do: nil

  defp assert_same_result(
         call,
         {{:ok, beam_value} = beam_result, nil},
         {js_result, _js_error_info}
       ) do
    assert match?({:ok, js_value} when js_value === beam_value, js_result),
           "#{inspect(call)} gave #{inspect(js_result)} on JS and #{inspect(beam_result)} on the BEAM"
  end

  defp assert_same_result(call, beam_result_with_error_info, js_result_with_error_info) do
    assert js_result_with_error_info === beam_result_with_error_info,
           "#{inspect(call)} gave #{inspect(js_result_with_error_info)} on JS and " <>
             "#{inspect(beam_result_with_error_info)} on the BEAM (result, error_info)"
  end

  defp other_module_js(binary, families) do
    binary
    |> beam_file()
    |> without_module_info()
    |> Bytecode.compile(families)
  end

  defp load_binary!(binary) do
    {:ok, {module, _chunks}} = :beam_lib.chunks(binary, [])
    {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)

    module
  end

  defp beam_file(%BeamFile{} = beam_file), do: beam_file

  defp beam_file(binary) when is_binary(binary), do: BeamFile.read(binary)

  defp without_module_info(beam_file) do
    module_info? = &(&1 in [{:module_info, 0}, {:module_info, 1}])

    %{
      beam_file
      | exports: MapSet.reject(beam_file.exports, module_info?),
        functions: Enum.reject(beam_file.functions, &module_info?.({&1.name, &1.arity}))
    }
  end

  defp instruction_key(opcode) when is_atom(opcode), do: opcode

  defp instruction_key(instruction) do
    opcode = elem(instruction, 0)
    name = if tuple_size(instruction) > 1, do: elem(instruction, 1)

    if is_atom(name) and name != nil, do: {opcode, name}, else: opcode
  end

  defp node! do
    System.find_executable("node") || raise "node is not on the PATH"
  end

  defp script_js(module, module_js, setup_js, calls) do
    calls_js =
      Enum.map_join(calls, ",\n", fn {name, args} ->
        args_js = Enum.map_join(args, ", ", &arg_js/1)
        "  [#{Jason.encode!(Atom.to_string(name))}, [#{args_js}]]"
      end)

    """
    import Bitstring from "#{import_url("assets/js/bitstring.mjs")}";
    import HologramBoxedError from "#{import_url("assets/js/errors/boxed_error.mjs")}";
    import Interpreter from "#{import_url("assets/js/interpreter.mjs")}";
    import Type from "#{import_url("assets/js/type.mjs")}";
    import {defineRuntimeGlobals} from "#{import_url("test/javascript/support/helpers.mjs")}";
    import {runCalls} from "#{import_url("test/javascript/support/bytecode_runner.mjs")}";

    defineRuntimeGlobals();

    #{module_js}
    #{setup_js}
    runCalls(#{Jason.encode!(Atom.to_string(module))}, [
    #{calls_js}
    ]);
    """
  end

  defp arg_js({:js, expression}), do: expression

  defp arg_js(term), do: Constant.encode(term)

  # An absolute file URL, since a path relative to the script breaks when the tmp dir goes through
  # a symlink (node resolves the script's real path). Path.expand/1 gives forward slashes, also on
  # Windows, where the URL needs a third slash before the drive letter. Every character but the
  # unreserved ones and the path and drive separators is escaped, so a # or ? in the path isn't
  # read as a fragment or query.
  defp import_url(path_in_root) do
    path =
      @root
      |> Path.join(path_in_root)
      |> URI.encode(&(URI.char_unreserved?(&1) or &1 in ~c"/:"))

    if String.starts_with?(path, "/"), do: "file://" <> path, else: "file:///" <> path
  end

  defp decode_result(json) do
    case Jason.decode!(json) do
      %{"ok" => term} ->
        {{:ok, decode_term(term)}, nil}

      %{"error" => %{"kind" => kind, "value" => value, "errorInfo" => error_info}} ->
        {{:error, decode_term(kind), decode_term(value)}, decode_error_info(error_info)}
    end
  end

  defp decode_error_info(nil), do: nil

  defp decode_error_info(error_info), do: decode_term(error_info)

  # Test-only: atoms come from our own test modules.
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp decode_term(%{"atom" => name}), do: String.to_atom(name)

  defp decode_term(%{"integer" => digits}), do: String.to_integer(digits)

  defp decode_term(%{"float" => hex}) do
    <<float::float-64>> = Base.decode16!(hex, case: :lower)
    float
  end

  # The last byte is zero-padded when the bit count isn't a multiple of 8.
  defp decode_term(%{"bitstring" => hex, "bitCount" => bit_count}) do
    <<bits::bitstring-size(^bit_count), _padding::bitstring>> = Base.decode16!(hex, case: :lower)
    bits
  end

  defp decode_term(%{"list" => items, "tail" => nil}), do: Enum.map(items, &decode_term/1)

  defp decode_term(%{"list" => items, "tail" => tail}) do
    items
    |> Enum.map(&decode_term/1)
    |> Enum.reverse()
    |> Enum.reduce(decode_term(tail), &[&1 | &2])
  end

  defp decode_term(%{"tuple" => items}) do
    items
    |> Enum.map(&decode_term/1)
    |> List.to_tuple()
  end

  defp decode_term(%{"map" => entries}),
    do: Map.new(entries, fn [key, value] -> {decode_term(key), decode_term(value)} end)

  if NativeRecord.supported?() do
    defp decode_term(%{"native_record" => record}) do
      %{"module" => encoded_module, "name" => encoded_name} = record
      module = decode_term(encoded_module)
      name = decode_term(encoded_name)

      pairs =
        Enum.map(record["fields"], fn [field, value] ->
          {decode_term(field), decode_term(value)}
        end)

      NativeRecord.from_parts(module, name, record["isExported"], pairs)
    end
  else
    defp decode_term(%{"native_record" => %{"text" => text}}),
      do: {:js_term, :native_record, text}
  end

  defp decode_term(%{"js_term" => type, "text" => text}),
    do: {:js_term, Map.fetch!(@js_term_types, type), text}
end
