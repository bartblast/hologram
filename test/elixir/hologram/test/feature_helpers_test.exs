defmodule Hologram.Test.FeatureHelpersTest do
  # async: false - Wallaby's driver is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.FeatureHelpers, only: [start_sessions: 1]

  alias Hologram.Test.BrowserSession

  # Tells what a session is started with, and starts none.
  defmodule StandInDriver do
    @spec start_session(keyword) :: {:error, :not_started}
    def start_session(opts) do
      send(self(), {:start_session, opts})

      {:error, :not_started}
    end
  end

  describe "start_sessions/1" do
    setup do
      driver = Application.fetch_env(:wallaby, :driver)
      Application.put_env(:wallaby, :driver, StandInDriver)

      on_exit(fn ->
        case driver do
          {:ok, driver} -> Application.put_env(:wallaby, :driver, driver)
          :error -> Application.delete_env(:wallaby, :driver)
        end
      end)

      :ok
    end

    test "creates the sessions with the function in the context" do
      create_session_fn = fn _base_url, _capabilities -> {:error, :not_created} end

      assert_raise MatchError, fn ->
        start_sessions(%{async: false, create_session_fn: create_session_fn})
      end

      assert_received {:start_session, opts}
      assert opts[:create_session_fn] == create_session_fn
    end

    test "creates the sessions with retries when the context has no function" do
      assert_raise MatchError, fn -> start_sessions(%{async: false}) end

      assert_received {:start_session, opts}
      assert opts[:create_session_fn] == (&BrowserSession.create_session/2)
    end
  end
end
