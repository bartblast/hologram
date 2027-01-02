defmodule Hologram.Compiler.Bytecode.OnDemandServers do
  @moduledoc false

  # Tells which of the servers that the client starts on demand a compiled function names. The client
  # starts such a server the first time something asks for its name (see lib/hologram/kernel.ex), so
  # code that names it needs the function that starts it, which no code calls.
  #
  # elixir_config and logger aren't among them, since code also names them to read settings without the
  # server. The call graph has edges from the functions that call them instead (see
  # Hologram.Compiler.CallGraph). hologram_log_events isn't either: only :hologram_logger names it, in
  # a function that most pages never run, and the call graph has an edge from that one.

  alias Hologram.Compiler.Bytecode.Atoms
  alias Hologram.Compiler.Bytecode.BeamFile

  @starters %{
    erl_signal_server: {:hologram_kernel, :start_erl_signal_server, 0},
    global_name_server: {:hologram_kernel, :start_global_name_server, 0},
    kernel_sup: {:hologram_kernel, :start_kernel_sup, 0}
  }

  @doc """
  Returns the function that starts the server with the given name on the client, or nil when naming
  it isn't enough to need one: the client starts no such server on demand, or it's elixir_config,
  hologram_log_events or logger.
  """
  @spec starter(atom) :: mfa | nil
  def starter(name), do: @starters[name]

  @doc """
  Returns the functions that start the servers whose names the given instructions have as an operand,
  or in a literal. Each function is listed once.
  """
  @spec starters([BeamFile.instruction()]) :: [mfa]
  def starters(instructions) do
    starters =
      for atom <- Atoms.list(instructions),
          starter = starter(atom),
          do: starter

    Enum.sort(starters)
  end
end
