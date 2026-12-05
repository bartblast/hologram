defmodule HologramFeatureTests.Entities.Label do
  use Hologram.Entity

  import Hologram.Query, only: [filter: 2]

  alias Hologram.Query
  alias HologramFeatureTests.Entities.Message

  attribute :name, :string

  relationship :messages, [Message], inverse: labels

  # Calls count/1 below rather than the query word, which would count the drafts too.
  derived :sent_count, :integer, fn messages -> count(messages) end

  allow :read

  def count(messages) do
    messages
    |> filter(position > 0)
    |> Query.count()
  end
end
