# credo:disable-for-this-file Credo.Check.Readability.Specs
# A log handler that formats with Logger's formatter and sends the text to a process.
defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module12 do
  @behaviour :logger_handler

  @impl :logger_handler
  def adding_handler(config) do
    formatter = Logger.Formatter.new(format: "$metadata[$level] $message\n", metadata: [:my_key])
    {:ok, %{config | formatter: formatter}}
  end

  @impl :logger_handler
  def log(event, %{config: %{to: pid}, formatter: {formatter, config}}) do
    text =
      event
      |> formatter.format(config)
      |> IO.chardata_to_string()

    send(pid, text)
  end
end
