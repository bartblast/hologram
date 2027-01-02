defmodule HologramFeatureTests.LogHandlerFixture do
  @moduledoc """
  A log handler that keeps the texts of its events in an agent, so it waits for the agent's answer on
  each event.
  """

  @behaviour :logger_handler

  @agent __MODULE__

  @doc """
  Starts the agent and adds the handler.
  """
  @spec add() :: :ok
  def add do
    {:ok, _pid} = Agent.start(fn -> [] end, name: @agent)
    :ok = :logger.add_handler(__MODULE__, __MODULE__, %{})
  end

  @doc """
  Returns the texts of the events the handler got, the oldest first. Waits until there is one.
  """
  @spec await_texts() :: [String.t()]
  def await_texts do
    case Agent.get(@agent, & &1) do
      [] ->
        Process.sleep(10)
        await_texts()

      texts ->
        Enum.reverse(texts)
    end
  end

  @impl :logger_handler
  def log(%{msg: msg}, _config) do
    text = text(msg)
    Agent.update(@agent, &[text | &1])
  end

  @doc """
  Removes the handler. The texts stay.
  """
  @spec remove() :: :ok
  def remove do
    :ok = :logger.remove_handler(__MODULE__)
  end

  # Logger's translator puts its text in the report.
  defp text({:report, %{elixir_translation: text}}), do: IO.chardata_to_string(text)

  defp text({:string, text}), do: IO.chardata_to_string(text)
end
