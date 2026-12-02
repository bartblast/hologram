defmodule Hologram.TestUserAgentTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test, only: [user_agent: 1]

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError

  setup do
    start_supervised!(Store)

    :ok
  end

  describe "user_agent/1" do
    test "adds the marker of the test to the given user agent" do
      instance = Instance.new("my_db")
      Store.put_owner(self(), instance)

      assert user_agent("Mozilla/5.0") == "Mozilla/5.0 HologramTest (#{instance.id})"
    end

    test "can be called in a process of the test" do
      instance = Instance.new("my_db")
      Store.put_owner(self(), instance)
      task = Task.async(fn -> user_agent("Mozilla/5.0") end)

      assert Task.await(task) == "Mozilla/5.0 HologramTest (#{instance.id})"
    end

    test "raises outside a test that has an instance" do
      expected_msg =
        "user_agent/1 works only in a test that uses Hologram.Test.DatabaseCase or Hologram.Test.E2ECase."

      assert_error MisuseError, expected_msg, fn -> user_agent("Mozilla/5.0") end
    end
  end
end
