defmodule HologramFeatureTests.ControlFlow.RaisingTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ControlFlow.RaisingPage
  alias HologramFeatureTests.CustomExceptionFixture

  feature "raise with module", %{session: session} do
    assert_client_error session,
                        RuntimeError,
                        "my message",
                        fn ->
                          session
                          |> visit(RaisingPage)
                          |> click(button("Raise Module"))
                        end
  end

  feature "raise with module held in a variable, with message", %{session: session} do
    assert_client_error session,
                        Version.InvalidVersionError,
                        ~s/invalid version: "abc"/,
                        fn ->
                          session
                          |> visit(RaisingPage)
                          |> click(button("Raise Variable Module With Message"))
                        end
  end

  feature "raise with app's own module held in a variable, with opts", %{session: session} do
    assert_client_error session,
                        CustomExceptionFixture,
                        "custom exception: my detail",
                        fn ->
                          session
                          |> visit(RaisingPage)
                          |> click(button("Raise Variable Custom Module With Opts"))
                        end
  end

  feature "raise with app's own module held in a variable, without opts", %{session: session} do
    assert_client_error session,
                        CustomExceptionFixture,
                        "custom exception: no detail",
                        fn ->
                          session
                          |> visit(RaisingPage)
                          |> click(button("Raise Variable Custom Module Without Opts"))
                        end
  end

  feature "raise with string", %{session: session} do
    assert_client_error session,
                        RuntimeError,
                        "my string",
                        fn ->
                          session
                          |> visit(RaisingPage)
                          |> click(button("Raise String"))
                        end
  end

  feature "throw", %{session: session} do
    assert_js_error session,
                    ~s/(throw) "my value"/,
                    fn ->
                      session
                      |> visit(RaisingPage)
                      |> click(button("Throw"))
                    end
  end

  feature "exit", %{session: session} do
    assert_js_error session,
                    ~s/(exit) "my reason"/,
                    fn ->
                      session
                      |> visit(RaisingPage)
                      |> click(button("Exit"))
                    end
  end
end
