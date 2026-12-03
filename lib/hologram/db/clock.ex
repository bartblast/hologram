defmodule Hologram.DB.Clock do
  @moduledoc false

  # The stamps the server tier authors as column revisions: microseconds since 1970, which is the
  # moment the write was made. A client stamps its own writes with the same kind of number, and it
  # stays under JavaScript's 53-bit safe integer until the year 2255.
  #
  # Two stamps of one node can be equal, when the system clock hasn't moved between them, or go
  # backwards, when it was set back. What relies on order doesn't rely on that: a column's stored
  # revision goes up on its own when the row is updated, updated_at keeps the later time, and the
  # order of changes across nodes is the seq of the operation log.
  #
  # The exception is a row deleted and made again under its id. Its revisions come straight from the
  # new stamp, so they can be equal to the old row's or below them, and a browser's change based on
  # the old row can then win over the new one. The framework itself makes such rows only for role
  # grants, whose ids are derived from their contents, but server code can give any row an id. This
  # is accepted: it takes a tie or a clock set back, and two nodes whose clocks differ can always
  # cause it.
  #
  # server_updated_at is the plain clock reading, so it can go back when the machine's clock does.
  # server_updated_seq is what to order by.

  @doc """
  Returns the stamp of a write made now.
  """
  @spec stamp() :: pos_integer
  def stamp do
    System.os_time(:microsecond)
  end
end
