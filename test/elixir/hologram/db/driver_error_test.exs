defmodule Hologram.DB.DriverErrorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.DriverError

  alias Hologram.DatabaseError
  alias Hologram.DB.DriverError

  @stacktrace [{MyModule, :my_fun, 1, [file: ~c"my_file.ex", line: 1]}]

  # The exception the function raises, with its stacktrace.
  defp rescue_with_stacktrace(fun) do
    fun.()
  rescue
    error -> {error, __STACKTRACE__}
  end

  describe "convert/1" do
    test "returns the function's result" do
      assert convert(fn -> {:ok, :my_result} end) == {:ok, :my_result}
    end

    test "raises a server error as the DatabaseError, with the original stacktrace" do
      error = %Postgrex.Error{
        postgres: %{
          code: :undefined_table,
          message: "my message",
          pg_code: "42P01",
          severity: "ERROR"
        }
      }

      assert rescue_with_stacktrace(fn ->
               convert(fn -> reraise error, @stacktrace end)
             end) ==
               {%DatabaseError{
                  code: :undefined_table,
                  message: "ERROR 42P01 (undefined_table) my message"
                }, @stacktrace}
    end

    test "raises a connection error as the DatabaseError, with the original stacktrace" do
      error = DBConnection.ConnectionError.exception("my message")

      assert rescue_with_stacktrace(fn ->
               convert(fn -> reraise error, @stacktrace end)
             end) == {%DatabaseError{code: nil, message: "my message"}, @stacktrace}
    end

    test "lets a DatabaseError pass" do
      error = %DatabaseError{code: :deadlock_detected, message: "my message"}

      assert rescue_with_stacktrace(fn ->
               convert(fn -> reraise error, @stacktrace end)
             end) == {error, @stacktrace}
    end

    test "lets any other exception pass" do
      error = %RuntimeError{message: "my message"}

      assert rescue_with_stacktrace(fn ->
               convert(fn -> reraise error, @stacktrace end)
             end) == {error, @stacktrace}
    end
  end

  describe "message/1" do
    test "returns the message of the wrapped error" do
      error = DBConnection.ConnectionError.exception("my message")

      assert message(%DriverError{error: error, stacktrace: []}) == "my message"
    end
  end

  describe "to_database_error/1" do
    test "keeps the code, table, constraint and detail of a server error" do
      error = %Postgrex.Error{
        postgres: %{
          code: :unique_violation,
          constraint: "my_table_pkey",
          detail: "Key (id)=(1) already exists.",
          message: ~s|duplicate key value violates unique constraint "my_table_pkey"|,
          pg_code: "23505",
          severity: "ERROR",
          table: "my_table"
        }
      }

      expected_msg =
        """
        ERROR 23505 (unique_violation) duplicate key value violates unique constraint "my_table_pkey"

            table: my_table
            constraint: my_table_pkey

        Key (id)=(1) already exists.\
        """

      assert to_database_error(error) ==
               %DatabaseError{code: :unique_violation, message: expected_msg}
    end

    test "keeps the query of a server error" do
      error = %Postgrex.Error{
        postgres: %{
          code: :undefined_table,
          message: ~s|relation "my_table" does not exist|,
          pg_code: "42P01",
          severity: "ERROR"
        },
        query: "SELECT * FROM my_table"
      }

      expected_msg =
        ~s|ERROR 42P01 (undefined_table) relation "my_table" does not exist| <>
          "\n\n    query: SELECT * FROM my_table"

      assert to_database_error(error) ==
               %DatabaseError{code: :undefined_table, message: expected_msg}
    end

    test "gives no code for an SQLSTATE the driver has no name for, and keeps it in the message" do
      error =
        Postgrex.Error.exception(
          postgres: %{code: "AB123", message: "my message", severity: "ERROR"}
        )

      assert %DatabaseError{code: nil, message: message} = to_database_error(error)
      assert message =~ "AB123"
      assert message =~ "my message"
    end

    test "gives no code for a driver error the server didn't send" do
      error = %Postgrex.Error{message: "my message"}

      assert to_database_error(error) == %DatabaseError{code: nil, message: "my message"}
    end

    test "gives no code for a connection error" do
      error = DBConnection.ConnectionError.exception("my message")

      assert to_database_error(error) == %DatabaseError{code: nil, message: "my message"}
    end

    test "gives no code for a type the driver can't handle" do
      error = Postgrex.QueryError.exception("my message")

      assert to_database_error(error) == %DatabaseError{code: nil, message: "my message"}
    end
  end

  describe "unwrap/1" do
    test "returns the function's result" do
      assert unwrap(fn -> {:ok, :my_result} end) == {:ok, :my_result}
    end

    test "lets an error that isn't wrapped pass" do
      error = DBConnection.ConnectionError.exception("my message")

      assert rescue_with_stacktrace(fn ->
               unwrap(fn -> reraise error, @stacktrace end)
             end) == {error, @stacktrace}
    end
  end

  describe "wrap/1" do
    test "returns the function's result" do
      assert wrap(fn -> {:ok, :my_result} end) == {:ok, :my_result}
    end

    test "gets both errors of the driver past convert/1 to unwrap/1, with the original stacktrace" do
      errors = [
        DBConnection.ConnectionError.exception("my message"),
        %Postgrex.Error{message: "my message"}
      ]

      for error <- errors do
        assert rescue_with_stacktrace(fn ->
                 unwrap(fn ->
                   convert(fn -> wrap(fn -> reraise error, @stacktrace end) end)
                 end)
               end) == {error, @stacktrace}
      end
    end

    test "lets any other exception pass" do
      error = %DatabaseError{code: :deadlock_detected, message: "my message"}

      assert rescue_with_stacktrace(fn ->
               wrap(fn -> reraise error, @stacktrace end)
             end) == {error, @stacktrace}
    end
  end
end
