defmodule HologramFeatureTests.ProcessDictionaryTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ProcessDictionaryPage

  feature "Process.put/2 stores a value that Process.get/1 returns", %{session: session} do
    session
    |> visit(ProcessDictionaryPage)
    |> click(button("Put and get"))
    |> assert_text(css("#result"), "{nil, 1, 2}")
  end

  feature "Process.get/2 returns the default for a missing key", %{session: session} do
    session
    |> visit(ProcessDictionaryPage)
    |> click(button("Read missing key"))
    |> assert_text(css("#result"), "{nil, :my_default}")
  end

  feature "a value put in one action is there in a later one", %{session: session} do
    session
    |> visit(ProcessDictionaryPage)
    |> click(button("Store value"))
    |> assert_text(css("#result"), "{:stored, nil}")
    |> click(button("Read value"))
    |> assert_text(css("#result"), ~s({:read, "my_value"}))
  end

  feature "Process.delete/1 returns the value and removes it", %{session: session} do
    session
    |> visit(ProcessDictionaryPage)
    |> click(button("Store value"))
    |> assert_text(css("#result"), "{:stored, nil}")
    |> click(button("Delete value"))
    |> assert_text(css("#result"), ~s({:deleted, "my_value", nil}))
  end

  feature "Process.get_keys/0 and Process.get/0 list what was put", %{session: session} do
    session
    |> visit(ProcessDictionaryPage)
    |> click(button("List entries"))
    |> assert_text(
      css("#result"),
      ~s({[:key_1, :key_2], [key_1: "value_1", key_2: "value_2"]})
    )
  end
end
