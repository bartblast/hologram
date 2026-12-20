defmodule Hologram.Test.StdlibSuite do
  @moduledoc false

  # Compiles a Common Test suite of OTP or an ExUnit test file of Elixir, and lists its cases.
  #
  # The BEAM files go to a dir the caller gives, which holds nothing else and is put on the code
  # path. The caller unloads the suite once it's done with it.

  @compile_script_path Path.join(__DIR__, "stdlib_compile.exs")

  @enforce_keys [:kind, :modules, :beam_dir, :cases]
  defstruct [:kind, :modules, :beam_dir, :cases]

  # The modules include the ones without cases, like the helpers of an ExUnit test file. The cases
  # are in source order, or in the order of all/0 for a Common Test suite.
  @type t :: %__MODULE__{
          kind: :elixir | :otp,
          modules: [module],
          beam_dir: Path.t(),
          cases: [{module, atom}]
        }

  @doc """
  Compiles the ExUnit test file, together with the `test_helper.exs` beside it when there is one,
  and the files they require.
  """
  @spec compile_elixir!(Path.t(), Path.t()) :: t
  def compile_elixir!(path, beam_dir) do
    File.mkdir_p!(beam_dir)

    # In an OS process of its own, since compiling an ExUnit module registers it with the ExUnit
    # that is running, and Elixir's test helper changes the compiler options.
    {output, status} =
      System.cmd(elixir_path(), [@compile_script_path, path, beam_dir], stderr_to_stdout: true)

    if status != 0 do
      raise "compiling #{path} failed with exit status #{status}:\n#{output}"
    end

    Code.prepend_path(beam_dir)

    modules =
      beam_dir
      |> Path.join("modules")
      |> File.read!()
      |> :erlang.binary_to_term()

    cases =
      for module <- modules,
          exports?(module, :__ex_unit__),
          test <- module.__ex_unit__().tests,
          do: {module, test.name}

    %__MODULE__{kind: :elixir, modules: modules, beam_dir: beam_dir, cases: cases}
  end

  @doc """
  Compiles the Common Test suite. A case that is in several groups is listed once.
  """
  @spec compile_otp!(Path.t(), Path.t()) :: t
  def compile_otp!(path, beam_dir) do
    # The suites include its header file.
    Mix.ensure_application!(:common_test)

    File.mkdir_p!(beam_dir)

    include_dir =
      path
      |> Path.dirname()
      |> String.to_charlist()

    opts = [:binary, :debug_info, :return_errors, :nowarn_export_all, {:i, include_dir}]

    result =
      path
      |> String.to_charlist()
      |> :compile.file(opts)

    module =
      case result do
        {:ok, module, binary} ->
          beam_dir
          |> Path.join("#{module}.beam")
          |> File.write!(binary)

          module

        {:error, errors, _warnings} ->
          raise "compiling #{path} failed:\n#{format_errors(errors)}"
      end

    Code.prepend_path(beam_dir)

    groups = if exports?(module, :groups), do: module.groups(), else: []

    cases =
      module.all()
      |> case_names(groups)
      |> Enum.uniq()
      |> Enum.map(&{module, &1})

    %__MODULE__{kind: :otp, modules: [module], beam_dir: beam_dir, cases: cases}
  end

  @doc """
  Takes the suite's BEAM dir off the code path and purges its modules.
  """
  @spec unload(t()) :: :ok
  def unload(suite) do
    Code.delete_path(suite.beam_dir)

    for module <- suite.modules do
      :code.purge(module)
      :code.delete(module)
      :code.purge(module)
    end

    :ok
  end

  defp case_names(members, groups) do
    Enum.flat_map(members, fn
      name when is_atom(name) -> [name]
      {:testcase, name, _props} -> [name]
      {:group, name} -> group_case_names(name, groups)
      {:group, name, _props} -> group_case_names(name, groups)
      {:group, name, _props, _subgroup_props} -> group_case_names(name, groups)
      group -> case_names(group_members(group), groups)
    end)
  end

  defp group_case_names(name, groups) do
    groups
    |> List.keyfind!(name, 0)
    |> group_members()
    |> case_names(groups)
  end

  defp group_members({_name, members}), do: members
  defp group_members({_name, _props, members}), do: members

  # The elixir script of the running Elixir, which may not be the one in PATH.
  defp elixir_path do
    :elixir
    |> :code.lib_dir()
    |> Path.join("../../bin/elixir")
    |> Path.expand()
  end

  defp exports?(module, function) do
    Code.ensure_loaded!(module)
    function_exported?(module, function, 0)
  end

  defp format_errors(errors) do
    for {file, file_errors} <- errors, {location, formatter, reason} <- file_errors do
      "#{file}:#{format_location(location)} #{formatter.format_error(reason)}\n"
    end
  end

  defp format_location({line, column}), do: "#{line}:#{column}:"
  defp format_location(:none), do: ""
  defp format_location(line), do: "#{line}:"
end
