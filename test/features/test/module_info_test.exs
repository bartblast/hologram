defmodule HologramFeatureTests.ModuleInfoTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.InfoFunctionFixture
  alias HologramFeatureTests.ModuleInfoFixture
  alias HologramFeatureTests.ModuleInfoPage
  alias HologramFeatureTests.UnnamedModuleInfoFixture

  defp assert_result(session, button_text, expected) do
    session
    |> visit(ModuleInfoPage)
    |> click(button(button_text))
    |> assert_text(css("#result"), inspect(expected))
  end

  # The browser leaves out the attribute that holds paths.
  defp client_attributes(attributes) do
    assert Keyword.has_key?(attributes, :external_resource)

    Keyword.delete(attributes, :external_resource)
  end

  # The browser gets neither the source path nor the compiler options.
  defp client_compile(compile) do
    assert Keyword.has_key?(compile, :source)

    Keyword.take(compile, [:version])
  end

  feature "module_info/0", %{session: session} do
    expected =
      ModuleInfoPage.info_result()
      |> Keyword.update!(:attributes, &client_attributes/1)
      |> Keyword.update!(:compile, &client_compile/1)

    assert_result(session, "Read info", expected)
  end

  describe "module_info/1" do
    feature "attributes", %{session: session} do
      expected = client_attributes(ModuleInfoFixture.module_info(:attributes))

      assert expected[:label] == ["first"]

      assert_result(session, "Read attributes", expected)
    end

    feature "compile", %{session: session} do
      expected = client_compile(ModuleInfoFixture.module_info(:compile))

      assert_result(session, "Read compile", expected)
    end

    feature "exports", %{session: session} do
      assert_result(session, "Read exports", ModuleInfoPage.exports_result())
    end

    feature "md5", %{session: session} do
      assert_result(session, "Read md5", ModuleInfoFixture.module_info(:md5))
    end

    feature "unknown item", %{session: session} do
      assert_result(session, "Read unknown item", ModuleInfoPage.unknown_item_result())
    end
  end

  feature "__info__/1 with a key that needs the module's info", %{session: session} do
    assert_result(session, "Call __info__/1", InfoFunctionFixture.__info__(:md5))
  end

  # The hint is in the report of an uncaught error, a rescued one has the server's message.
  describe "module that client code doesn't name in the call" do
    feature "module_info/0", %{session: session} do
      message =
        "function #{inspect(UnnamedModuleInfoFixture)}.module_info/0 is undefined or private. " <>
          "A module's module_info/0 is bundled only when client code names the module in the call, " <>
          "such as MyModule.module_info()."

      assert_client_error session, UndefinedFunctionError, message, fn ->
        session
        |> visit(ModuleInfoPage)
        |> click(button("Unnamed module, arity 0"))
      end
    end

    feature "module_info/1", %{session: session} do
      message =
        "function #{inspect(UnnamedModuleInfoFixture)}.module_info/1 is undefined or private. " <>
          "A module's module_info/1 is bundled only when client code names the module in the call, " <>
          "such as MyModule.module_info(:exports) or MyModule.__info__(:attributes)."

      assert_client_error session, UndefinedFunctionError, message, fn ->
        session
        |> visit(ModuleInfoPage)
        |> click(button("Unnamed module, arity 1"))
      end
    end
  end
end
