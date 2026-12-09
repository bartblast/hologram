defmodule HologramFeatureTests.ServerOnlyReport do
  defstruct title: "report"
end

# Calls a function that runs only on the server, which only the server code of a page may run.
defimpl String.Chars, for: HologramFeatureTests.ServerOnlyReport do
  alias Hologram.DB

  def to_string(report) do
    {:ok, %{rows: [[value]]}} = DB.sql("SELECT 1")

    "#{report.title}(#{value})"
  end
end
