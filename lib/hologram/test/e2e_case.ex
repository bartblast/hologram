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

  It also brings in what `use Hologram.DB` does: the `DB`, `Entity` and `Job` aliases, and the functions
  that build queries and writes, like `filter/2`, `sort/2`, `put_attribute/3` and `trust/1`.

  An app without entities has no database to give a test, so there the case raises RuntimeError. Use the
  app's own test setup, like Ecto's sandbox.

  Each test starts with an empty database of its own, so tests can run at the same time. What a test
  writes is committed, so live sync works and a worker runs the jobs, as in the running app. When the
  test ends, whether it passes, fails or crashes, the database is emptied for another test. A test
  waits while no database is free, which counts towards its timeout. One that opens no browser runs
  faster in `Hologram.Test.DatabaseCase`.

  The case opens no browser. With Wallaby's Chrome driver, put `use Wallaby.Feature` after the case, and
  the browsers it starts use the test's database:

      defmodule MyApp.PostFeature do
        use Hologram.Test.E2ECase, async: true
        use Wallaby.Feature

        feature "shows a new post", %{session: session} do
          # ...
        end
      end

  A module that calls `count/1` on a query and imports `Wallaby.Query`, which has a `count/1` too, needs
  `import Wallaby.Query, except: [count: 1]`.

  The case can be used next to Ecto's sandbox, as the metadata Wallaby adds to the user agent stays in it.
  Wallaby adds it only when the `chromeOptions` of the capabilities have a `--user-agent=` switch. A
  user agent set by `mobileEmulation` gets no marker, so such a browser's requests don't count as the
  test's.

  Any other browser's requests, and those of a Wallaby session the test starts itself, use the test's
  database when the user agent is the one `Hologram.Test.user_agent/1` returns.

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

  # Wallaby is not a Hologram dependency. An app that tests with it brings its own.
  @compile {:no_warn_undefined, Wallaby.WebdriverClient}

  alias Hologram.DB.Instance.Store
  alias Hologram.Test.BrowserSession
  alias Hologram.Test.Databases
  alias Hologram.Test.RequestToken
  alias Wallaby.WebdriverClient

  using do
    quote do
      use Hologram.DB

      import Hologram.Test
    end
  end

  setup %{async: async?} = context do
    test_pid = self()

    # Registered first, so it runs after the test's own on_exit callbacks, and also when the test ends
    # while it waits for its database.
    on_exit(fn -> Databases.release(test_pid) end)

    instance = Databases.lease()

    if not async?, do: Store.put_shared(instance)

    # Wallaby.Feature starts its browsers with the function of this name in the context.
    create_session_fn =
      BrowserSession.with_user_agent(
        context[:create_session_fn] || (&WebdriverClient.create_session/2),
        &RequestToken.put(&1, instance.id)
      )

    [create_session_fn: create_session_fn]
  end
end
