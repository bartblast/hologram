defmodule HologramFeatureTests.ServerOnlyDefaultsTest do
  # async: false - each test truncates a shared table.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias Hologram.Reflection
  alias HologramFeatureTests.Entities.Voucher
  alias HologramFeatureTests.ServerOnlyDefaultsPage

  @default "default-value-kept-on-server"
  @rule_value "rule-value-kept-on-server"

  setup do
    truncate_entity_tables([Voucher])

    :ok
  end

  defp await_server_vouchers(attempts_left \\ 100) do
    case DB.read(Voucher) do
      [] when attempts_left > 0 ->
        Process.sleep(50)
        await_server_vouchers(attempts_left - 1)

      vouchers ->
        vouchers
    end
  end

  # The compiler writes a compressed copy next to each bundle, which the server may send instead.
  defp read_built_file(path) do
    content = File.read!(path)

    if Path.extname(path) == ".gz", do: :zlib.gunzip(content), else: content
  end

  feature "a struct built with new/2 in the browser shows the field as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Build with new"))
    |> assert_text(css("#result"), ~r/^new_server_only_alpha$/)
  end

  feature "a struct literal in the browser shows the field as server-only", %{session: session} do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Build with a literal"))
    |> assert_text(css("#result"), ~r/^literal_server_only_alpha$/)
  end

  feature "a struct literal in a module with an Erlang name shows the field as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Build in an Erlang-named module"))
    |> assert_text(css("#result"), ~r/^erlang_named_server_only_alpha$/)
  end

  feature "a struct literal that sets a date to its default shows the field as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Build with the same date"))
    |> assert_text(css("#result"), ~r/^date_server_only$/)
  end

  feature "a row created in the browser holds the default on the server", %{session: session} do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Create a voucher"))
    |> assert_text(css("#result"), ~r/^created_server_only_alpha$/)

    assert [%Voucher{code: @default, name: "alpha"}] = await_server_vouchers()
  end

  feature "the attribute list in the browser shows the default as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Read the attribute list"))
    |> assert_text(css("#result"), ~r/^list_server_only$/)
  end

  feature "a copy of the attribute list made at compile time shows the default as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Read a copied list"))
    |> assert_text(css("#result"), ~r/^copy_server_only$/)
  end

  feature "the policy rules in the browser show the compared value as server-only", %{
    session: session
  } do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Read the policy rules"))
    |> assert_text(css("#result"), ~r/^rules_server_only$/)
  end

  feature "a copy of the policy rules made at compile time shows the compared value as server-only",
          %{session: session} do
    session
    |> visit(ServerOnlyDefaultsPage)
    |> click(button("Read copied rules"))
    |> assert_text(css("#result"), ~r/^copied_rules_server_only$/)
  end

  # The type and its page are in the build, so the values are missing because they stay on the
  # server, not because nothing of the type was built.
  test "no built file holds the default or the value a rule compares with" do
    contents =
      Reflection.bundles_dir()
      |> Path.join("**")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
      |> Map.new(&{Path.basename(&1), read_built_file(&1)})

    assert contents
           |> Map.values()
           |> Enum.any?(&String.contains?(&1, inspect(Voucher)))

    files_with_values =
      for {name, content} <- contents,
          String.contains?(content, [@default, @rule_value]),
          do: name

    assert files_with_values == []
  end
end
