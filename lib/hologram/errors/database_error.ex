defmodule Hologram.DatabaseError do
  @moduledoc """
  A failure of the database, as the data layer's functions give it: `Hologram.DB.sql/3` returns it
  under `{:error, ...}`, and every other function raises it.

  The code field is PostgreSQL's condition name for the failure as an atom (`:deadlock_detected`,
  `:undefined_table`, `:query_canceled`). It is nil when the failure did not come from the server,
  such as a lost connection or a pool with no free one. It is also nil when the database driver has
  no name for the server's SQLSTATE, like one an app's own trigger raises with
  `RAISE ... USING ERRCODE = 'AB123'`, and the message carries the SQLSTATE then.

  The message is the whole text of the failure, with the statement, the table, the constraint and
  the detail where PostgreSQL gives them, so it can hold values from the database. The one exception
  is a statement `Hologram.DB.sql/3` refuses because it writes, whose message is Hologram's.
  """

  @type t :: %__MODULE__{code: atom | nil, message: String.t()}

  defexception [:code, :message]
end
