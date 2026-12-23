defmodule Hologram.Test.MissingModuleHandler do
  @moduledoc false

  # The error handler (see `:erlang.process_flag/2`) of a process that calls functions with made-up
  # args, like atoms given as calendars. The default one asks the code server to look for a missing
  # module in every folder of the code path on each call, one process at a time, which can take most of
  # a run. This one remembers the modules the code server didn't find, and raises the same undef error
  # for them right away.

  @table_key {__MODULE__, :table}

  @doc """
  Creates the table of missing modules, owned by the calling process.
  """
  @spec new_table() :: :ets.table()
  def new_table, do: :ets.new(__MODULE__, [:public, :set])

  @doc """
  Makes the calling process use this handler with the given table.
  """
  @spec install(:ets.table()) :: :ok
  def install(table) do
    Process.put(@table_key, table)
    Process.flag(:error_handler, __MODULE__)

    :ok
  end

  @doc """
  Called by the BEAM for a call to a function that isn't loaded.
  """
  @spec undefined_function(module, atom, [term]) :: term
  def undefined_function(module, function, args) do
    if missing?(module) do
      :error_handler.raise_undef_exception(module, function, args)
    else
      :error_handler.undefined_function(module, function, args)
    end
  end

  @doc """
  Called by the BEAM for a call to a fun whose module isn't loaded.
  """
  @spec undefined_lambda(module, fun, [term]) :: term
  def undefined_lambda(module, fun, args), do: :error_handler.undefined_lambda(module, fun, args)

  # The tested code can erase the process dictionary, and with it the table.
  defp missing?(module) do
    case Process.get(@table_key) do
      nil ->
        false

      table ->
        :ets.member(table, module) or
          (match?({:error, _reason}, :code.ensure_loaded(module)) and :ets.insert(table, {module}))
    end
  end
end
