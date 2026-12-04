defmodule Hologram.DB.DriverErrorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.DriverError

  alias Hologram.DatabaseError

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
end
