defmodule Hologram.ExJsConsistency.Erlang.PersistentTermTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/persistent_term_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  alias Hologram.ExJsConsistency.Erlang.PersistentTermTest

  @moduletag :consistency

  # Persistent terms are shared by the whole node, so each test has its own key and erases it.
  setup context do
    key = {PersistentTermTest, context.test}
    on_exit(fn -> :persistent_term.erase(key) end)

    [key: key]
  end

  describe "erase/1" do
    test "key exists", %{key: key} do
      :persistent_term.put(key, 123)

      assert :persistent_term.erase(key) == true
      assert :persistent_term.get(key, 234) == 234
    end

    test "key doesn't exist", %{key: key} do
      assert :persistent_term.erase(key) == false
    end
  end

  describe "get/0" do
    test "returns the key and value of each persistent term", %{key: key_1} do
      key_2 = {key_1, 2}
      on_exit(fn -> :persistent_term.erase(key_2) end)

      :persistent_term.put(key_1, 123)
      :persistent_term.put(key_2, 234)

      result = :persistent_term.get()

      assert is_list(result)
      assert {key_1, 123} in result
      assert {key_2, 234} in result
    end
  end

  describe "get/1" do
    test "key exists", %{key: key} do
      :persistent_term.put(key, 123)

      assert :persistent_term.get(key) == 123
    end

    test "key doesn't exist", %{key: key} do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "no persistent term stored with this key"),
                   {:persistent_term, :get, [key]}
    end
  end

  describe "get/2" do
    test "key exists", %{key: key} do
      :persistent_term.put(key, 123)

      assert :persistent_term.get(key, 234) == 123
    end

    test "key exists with value 0", %{key: key} do
      :persistent_term.put(key, 0)

      assert :persistent_term.get(key, 234) == 0
    end

    test "key doesn't exist", %{key: key} do
      assert :persistent_term.get(key, 234) == 234
    end
  end

  describe "info/0" do
    # Only the shape: the numbers cover the whole node, and the client estimates the memory in the
    # browser.
    test "returns the count and memory" do
      result = :persistent_term.info()

      assert %{count: count, memory: memory} = result
      assert map_size(result) == 2

      assert is_integer(count) and count >= 0
      assert is_integer(memory) and memory >= 0
    end
  end

  describe "put/2" do
    test "new key", %{key: key} do
      assert :persistent_term.put(key, 123) == :ok
      assert :persistent_term.get(key, nil) == 123
    end

    test "existing key", %{key: key} do
      :persistent_term.put(key, 123)

      assert :persistent_term.put(key, 234) == :ok
      assert :persistent_term.get(key, nil) == 234
    end
  end

  describe "put_new/2" do
    test "new key", %{key: key} do
      assert :persistent_term.put_new(key, 123) == :ok
      assert :persistent_term.get(key, nil) == 123
    end

    test "existing key, strictly equal value", %{key: key} do
      :persistent_term.put_new(key, {1})

      assert :persistent_term.put_new(key, {1}) == :ok
      assert :persistent_term.get(key, nil) == {1}
    end

    test "existing key, value that is not strictly equal", %{key: key} do
      :persistent_term.put_new(key, 1)

      assert_error ArgumentError, "argument error", {:persistent_term, :put_new, [key, 1.0]}
      assert :persistent_term.get(key, nil) === 1
    end
  end
end
