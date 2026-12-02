defmodule Hologram.Test.DatabaseCase do
  @moduledoc """
  Case template for tests that use the data layer and open no browser:

      defmodule MyApp.PostTest do
        use Hologram.Test.DatabaseCase, async: true

        test "publishes a post" do
          post = DB.create!(Post.new(title: "My post"))

          # ...
        end
      end

  It imports `Hologram.Test` and takes the options of `ExUnit.Case`. The test helper has to call
  `Hologram.Test.setup/0`.

  It also brings in what `use Hologram.DB` does: the `DB`, `Entity` and `Job` aliases, and the functions
  that build queries and writes, like `filter/2`, `sort/2`, `put_attribute/3` and `trust/1`.

  An app without entities has no database to give a test, so there the case raises RuntimeError. Use the
  app's own test setup, like Ecto's sandbox.

  Each test starts with an empty database and sees only its own rows, so tests can run at the same
  time. A test runs in a transaction that is rolled back when the test ends, whether it passes,
  fails or crashes. Real live sync isn't covered, nor is the worker picking jobs up by itself, since
  both work on committed rows only. `Hologram.Test.run_jobs/0` runs the jobs a test enqueued.

  The processes the test starts use the same database, in the test's transaction: tasks, spawned
  processes, those `start_supervised!/1` starts and the ones these start. One still running after
  the test gets Hologram.MisuseError when it uses the data layer.

  A process that belongs to no test, like one the app started, gets Hologram.MisuseError when it uses
  the data layer during an async test. In a test that isn't async it uses the test's database.
  In an async test it does once `Hologram.Test.claim_process/1` has claimed it.

  Rows go in `setup`. A `setup_all` block has no database, nor has an `on_exit` block of an async
  test.
  """

  use ExUnit.CaseTemplate

  alias Hologram.DB.Instance.Store
  alias Hologram.Test.Databases

  using do
    quote do
      use Hologram.DB

      import Hologram.Test
    end
  end

  setup %{async: async?} do
    test_pid = self()

    # Registered first, so it runs after the test's own on_exit callbacks, and also when the test ends
    # while it waits for its sandbox.
    on_exit(fn -> Databases.release(test_pid) end)

    instance = Databases.lease_sandbox()

    if not async?, do: Store.put_shared(instance)

    :ok
  end
end
