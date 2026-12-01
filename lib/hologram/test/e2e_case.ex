defmodule Hologram.Test.E2ECase do
  @moduledoc """
  Case template for tests that drive the running app from its UI:

      defmodule MyApp.PostFeature do
        use Hologram.Test.E2ECase, async: true

        test "shows a new post" do
          user_agent = user_agent("Mozilla/5.0 ...")

          # Start a browser with that user agent, and visit the page.
        end
      end

  It imports `Hologram.Test` and takes the options of `ExUnit.Case`. The test helper has to call
  `Hologram.Test.setup/0`.

  An app without entities has no database to give a test, so there the case raises RuntimeError. Use the
  app's own test setup, like Ecto's sandbox.

  Each test starts with an empty database of its own, so tests can run at the same time. What a test
  writes is committed, so live sync works and a worker runs the jobs, as in the running app. When the
  test ends, whether it passes, fails or crashes, the database is emptied for another test. A test
  waits while no database is free, which counts towards its timeout. One that opens no browser runs
  faster in `Hologram.Test.DatabaseCase`.

  The case opens no browser. A browser's requests use the test's database when its user agent is the one
  `Hologram.Test.user_agent/1` returns.

  The processes the test starts use the same database: tasks, spawned processes, those
  `start_supervised!/1` starts and the ones these start. One still running after the test gets
  Hologram.MisuseError when it uses the data layer.

  A process that belongs to no test, like one the app started, gets Hologram.MisuseError when it uses
  the data layer during an async test, and so does a request without the test's user agent. In a test
  that isn't async they use the test's database. In an async test a process uses it once
  `Hologram.Test.claim_process/1` has claimed it.

  Rows go in `setup`. A `setup_all` block has no database, nor has an `on_exit` block of an async
  test.
  """

  use ExUnit.CaseTemplate

  alias Hologram.DB.Instance.Store
  alias Hologram.Test.Databases

  using do
    quote do
      import Hologram.Test
    end
  end

  setup %{async: async?} do
    test_pid = self()

    # Registered first, so it runs after the test's own on_exit callbacks, and also when the test ends
    # while it waits for its database.
    on_exit(fn -> Databases.release(test_pid) end)

    instance = Databases.lease()

    if not async?, do: Store.put_shared(instance)

    :ok
  end
end
