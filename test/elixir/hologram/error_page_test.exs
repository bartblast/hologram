defmodule Hologram.ErrorPageTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Component
  alias Hologram.Server

  # Error pages are defined inline rather than in file fixtures, because file fixtures would be error
  # pages of the app the compile.hologram Mix task tests compile.
  defp define_error_page(name, body) do
    {{:module, module, _binary, _result}, _bindings} =
      name
      |> error_page_code(body)
      |> Code.eval_string()

    module
  end

  defp error_page_code(name, body) do
    """
    defmodule Hologram.Test.Fixtures.ErrorPage.#{name} do
      use Hologram.ErrorPage

      #{body}

      layout Hologram.Test.Fixtures.LayoutFixture

      @impl Page
      def template do
        ~HOLO""
      end
    end
    """
  end

  # The message of the diagnostic the compiler gives for an error page with the given body.
  defp error_page_diagnostic(name, body) do
    {_result, [diagnostic | _rest]} =
      Code.with_diagnostics(fn ->
        assert_raise CompileError, fn -> define_error_page(name, body) end
      end)

    diagnostic.message
  end

  defp invalid_status_msg(name, status) do
    "invalid status #{status} in error page Hologram.Test.Fixtures.ErrorPage.#{name}, expected " <>
      "an error status code (400..599), an alias of one (e.g. :not_found), a list of those, or :any on its own"
  end

  describe "use Hologram.ErrorPage" do
    test "makes the module a page with no route" do
      module = define_error_page("PageFunctions", "status 404")

      assert module.__is_hologram_page__()
      assert module.__layout_module__() == Hologram.Test.Fixtures.LayoutFixture
      assert module.__layout_props__() == []
      assert module.__middleware__() == []
      assert module.__state__() == []

      refute function_exported?(module, :__route__, 0)
    end

    test "makes the status the only param" do
      module = define_error_page("StatusParam", "status 404")

      assert module.__params__() == [{:status, :integer, []}]
    end

    test "gives the page the default init/3" do
      module = define_error_page("DefaultInit", "status 404")

      assert module.init(%{status: 404}, %Component{}, %Server{}) == {%Component{}, %Server{}}
    end

    test "lets the page have middleware and state" do
      body = """
      status 404

      middleware :my_middleware

      state :count, :integer, default: 0

      def my_middleware(server, _opts), do: server
      """

      module = define_error_page("MiddlewareAndState", body)

      assert [{middleware, []}] = module.__middleware__()
      assert middleware == Function.capture(module, :my_middleware, 2)

      assert module.__state__() == [{:count, :integer, [default: 0]}]
    end

    @tag :tmp_dir
    test "takes the template from a colocated file", %{tmp_dir: tmp_dir} do
      tmp_dir
      |> Path.join("my_error_page.holo")
      |> File.write!("Error {@status}")

      code = """
      defmodule Hologram.Test.Fixtures.ErrorPage.ColocatedTemplate do
        use Hologram.ErrorPage

        status 404

        layout Hologram.Test.Fixtures.LayoutFixture
      end
      """

      {{:module, module, _binary, _result}, _bindings} =
        Code.eval_string(code, [], file: Path.join(tmp_dir, "my_error_page.ex"))

      assert module.template().(%{status: 404}) == [text: "Error ", expression: {404}]
    end

    test "doesn't give the page the param macro" do
      body = """
      status 404

      param :id, :integer
      """

      assert error_page_diagnostic("ParamMacro", body) =~ "undefined function param/2"
    end

    test "doesn't give the page the route macro" do
      body = """
      status 404

      route "/my-error-page"
      """

      assert error_page_diagnostic("RouteMacro", body) =~ "undefined function route/1"
    end

    test "raises when a state entry is named status" do
      body = """
      status 404

      state :status, :integer, default: 0
      """

      expected_msg =
        ~s/state "status" in Hologram.Test.Fixtures.ErrorPage.StateNamedStatus has the same name as a param, / <>
          "which it would shadow - give them different names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        define_error_page("StateNamedStatus", body)
      end
    end

    test "raises when there is no status" do
      expected_msg =
        "error page Hologram.Test.Fixtures.ErrorPage.NoStatus doesn't have a status specified (use the status/1 macro to fix it)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        define_error_page("NoStatus", "")
      end
    end
  end

  describe "status/1" do
    test "code" do
      module = define_error_page("Code", "status 404")

      assert module.__error_statuses__() == [404]
    end

    test "alias" do
      module = define_error_page("Alias", "status :not_found")

      assert module.__error_statuses__() == [404]
    end

    test "list of codes and aliases" do
      module = define_error_page("List", "status [:not_found, 401, :forbidden]")

      assert module.__error_statuses__() == [401, 403, 404]
    end

    test ":any" do
      module = define_error_page("Any", "status :any")

      assert module.__error_statuses__() == :any
    end

    test "module attribute" do
      body = """
      @codes [401, 403]

      status @codes
      """

      module = define_error_page("ModuleAttribute", body)

      assert module.__error_statuses__() == [401, 403]
    end

    test "lowest and highest error code" do
      module = define_error_page("Boundaries", "status [400, 599]")

      assert module.__error_statuses__() == [400, 599]
    end

    test "raises when the code is below 400" do
      assert_error Hologram.CompileError, invalid_status_msg("TooLow", "399"), fn ->
        define_error_page("TooLow", "status 399")
      end
    end

    test "raises when the code is above 599" do
      assert_error Hologram.CompileError, invalid_status_msg("TooHigh", "600"), fn ->
        define_error_page("TooHigh", "status 600")
      end
    end

    test "raises when the alias is not an error status" do
      assert_error Hologram.CompileError, invalid_status_msg("NonErrorAlias", ":found"), fn ->
        define_error_page("NonErrorAlias", "status :found")
      end
    end

    test "raises when the alias is unknown" do
      assert_error Hologram.CompileError, invalid_status_msg("UnknownAlias", ":no_such"), fn ->
        define_error_page("UnknownAlias", "status :no_such")
      end
    end

    test "raises when the status is of invalid type" do
      assert_error Hologram.CompileError, invalid_status_msg("InvalidType", ~s("404")), fn ->
        define_error_page("InvalidType", ~s(status "404"))
      end
    end

    test "raises when a list has an invalid status" do
      assert_error Hologram.CompileError, invalid_status_msg("InvalidInList", "200"), fn ->
        define_error_page("InvalidInList", "status [404, 200]")
      end
    end

    test "raises when :any is in a list" do
      assert_error Hologram.CompileError, invalid_status_msg("AnyInList", ":any"), fn ->
        define_error_page("AnyInList", "status [404, :any]")
      end
    end

    test "raises when the list is empty" do
      expected_msg =
        "the list of statuses in error page Hologram.Test.Fixtures.ErrorPage.EmptyList is empty"

      assert_error Hologram.CompileError, expected_msg, fn ->
        define_error_page("EmptyList", "status []")
      end
    end

    test "raises when a list names a status more than once" do
      expected_msg =
        "error page Hologram.Test.Fixtures.ErrorPage.DuplicateInList names the same status more than once: 404"

      assert_error Hologram.CompileError, expected_msg, fn ->
        define_error_page("DuplicateInList", "status [404, 500, :not_found]")
      end
    end

    test "raises when called more than once" do
      body = """
      status 404

      status 500
      """

      expected_msg =
        "error page Hologram.Test.Fixtures.ErrorPage.CalledTwice calls the status/1 macro more than once, give it a list of statuses instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        define_error_page("CalledTwice", body)
      end
    end
  end
end
