defmodule HologramSyncTests.Entities.Card do
  use Hologram.Entity

  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Tag

  attribute :title, :string

  relationship :board, Board
  relationship :tags, [Tag]

  allow :read, via: {:read, board}

  # A board's members may write its name and nothing else of it, so a member can't update the board
  # as a whole and the cards ask for the line itself.
  allow :update, only: [title], via: {:rename, board}
end
