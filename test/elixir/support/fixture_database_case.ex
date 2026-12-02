defmodule Hologram.Test.FixtureDatabaseCase do
  @moduledoc false

  # Case template for tests that touch the database. A dedicated owner process (see
  # Hologram.Test.SandboxOwner) checks out a connection from the suite-wide ownership pool and opens
  # a transaction that is never committed, and the test process is allowed to use its connection -
  # so every write a test makes stays uncommitted. After the test process exits, on_exit has the
  # owner roll the transaction back and check the connection in clean. Safe under async: true,
  # because uncommitted writes are invisible to the connections of other test processes.

  use ExUnit.CaseTemplate

  alias DBConnection.Ownership
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Test.SandboxOwner

  using do
    quote do
      import Hologram.Commons.TestUtils
      import Hologram.Test.Helpers

      # What a run selects the database tests by: they are the ones that need a server.
      @moduletag :database

      @fixtures_dir Path.join([File.cwd!(), "test", "elixir", "support", "fixtures"])
    end
  end

  setup do
    pool_name = DB.pool_name()
    owner_pid = SandboxOwner.start!(pool_name)

    on_exit(fn -> SandboxOwner.stop!(owner_pid) end)

    :ok = Ownership.ownership_allow(pool_name, owner_pid, self(), [])

    # Route the gateway's transaction machinery through the sandbox: transaction/2
    # emulates the outermost transaction with a savepoint instead of BEGIN/COMMIT.
    Connection.enter_sandbox()

    :ok
  end
end
