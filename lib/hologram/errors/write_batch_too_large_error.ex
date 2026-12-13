defmodule Hologram.WriteBatchTooLargeError do
  @moduledoc """
  Raised in the browser when a write would make the writes of the running action too big to send to
  the server in one batch.

  The refused write adds nothing to the batch, so the action can rescue the error and go on with
  the writes it made before.
  """

  defexception [:message]
end
