defmodule Hologram.DB.DriverError do
  @moduledoc false

  # The way from the database driver's errors to the one the app gets. Hologram's own code matches the
  # driver's errors, so they are converted only where a public function of the data layer ends.

  alias Hologram.DatabaseError

  @doc """
  Returns the Hologram.DatabaseError for the given error of the driver, with the driver's whole text
  as its message. The code is nil for an error the server didn't send, and for one whose SQLSTATE the
  driver has no name for.
  """
  @spec to_database_error(Exception.t()) :: DatabaseError.t()
  def to_database_error(error)

  def to_database_error(%Postgrex.Error{postgres: %{code: code}} = error) do
    %DatabaseError{code: code, message: Exception.message(error)}
  end

  # Not only a DBConnection.ConnectionError: the driver answers a statement with a Postgrex.QueryError
  # when it can't handle one of its types, and closes the connection.
  def to_database_error(error) do
    %DatabaseError{code: nil, message: Exception.message(error)}
  end
end
