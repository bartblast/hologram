defmodule Hologram.DB.DriverError do
  @moduledoc false

  # The way from the database driver's errors to the one the app gets. Hologram's own code matches the
  # driver's errors, so they are converted only where a public function of the data layer ends.
  #
  # The struct carries an error of the driver that the app's own code raised past that conversion (see
  # wrap/1).

  alias Hologram.DatabaseError

  defexception [:error, :stacktrace]

  @impl Exception
  def message(%__MODULE__{error: error}), do: Exception.message(error)

  @doc """
  Runs the given function and returns its result. A Postgrex.Error or a DBConnection.ConnectionError
  it raises is raised as the Hologram.DatabaseError instead, with the original stacktrace. Any other
  exception passes unchanged.
  """
  @spec convert((-> result)) :: result when result: any
  def convert(fun) do
    fun.()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      reraise to_database_error(error), __STACKTRACE__
  end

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

  @doc """
  Runs the given function and returns its result, raising the driver's error that a wrap/1 inside it
  wrapped, with the original stacktrace.
  """
  @spec unwrap((-> result)) :: result when result: any
  def unwrap(fun) do
    fun.()
  rescue
    wrapped in __MODULE__ -> reraise wrapped.error, wrapped.stacktrace
  end

  @doc """
  Runs the given function of the app's and returns its result. A Postgrex.Error or a
  DBConnection.ConnectionError it raises is wrapped, so that convert/1 lets it pass, and unwrap/1
  around that raises it again. The data layer's functions raise no such error, so it comes from a
  connection of the app's own and isn't a failure of Hologram's database.
  """
  @spec wrap((-> result)) :: result when result: any
  def wrap(fun) do
    fun.()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      reraise %__MODULE__{error: error, stacktrace: __STACKTRACE__}, __STACKTRACE__
  end
end
