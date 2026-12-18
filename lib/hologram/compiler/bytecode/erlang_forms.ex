defmodule Hologram.Compiler.Bytecode.ErlangForms do
  @moduledoc """
  Compiles a module's rewritten Erlang abstract forms back to a BEAM binary, for the rewrites done
  before the module is compiled to JS (see `Hologram.Compiler.Bytecode.ServerOnlyDefaults` and
  `Hologram.Compiler.Bytecode.ProtocolDispatcher`).
  """

  @doc """
  Compiles the forms of the given module in memory, with the given `:compile` options, and returns
  the BEAM binary. Warnings are ignored.

  Raises `Hologram.CompileError` when the forms don't compile. The rewrite, like `"with its protocol
  dispatcher pruned"`, says in the message what was done to the module.
  """
  @spec compile!([tuple], module, [term], String.t()) :: binary
  def compile!(forms, module, compile_opts, rewrite) do
    opts = [:return, :no_spawn_compiler_process, :no_auto_import | compile_opts]

    case :compile.noenv_forms(forms, opts) do
      {:ok, ^module, binary, _warnings} ->
        binary

      {:error, errors, _warnings} ->
        raise Hologram.CompileError,
          message: "can't compile #{inspect(module)} #{rewrite}:\n" <> format_errors(errors)
    end
  end

  defp format_errors(errors) do
    Enum.map_join(errors, "\n", fn {file, file_errors} ->
      Enum.map_join(file_errors, "\n", fn {location, error_module, description} ->
        "#{file}:#{inspect(location)}: #{error_module.format_error(description)}"
      end)
    end)
  end
end
