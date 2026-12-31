defmodule Hologram.Router.HelpersTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Router.Helpers
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Test.Fixtures.Router.Helpers.Module1
  alias Hologram.Test.Fixtures.Router.Helpers.Module2
  alias Hologram.Test.Fixtures.Router.Helpers.Module3
  alias Hologram.Test.Fixtures.Router.Helpers.Module4
  alias Hologram.Test.Fixtures.Router.Helpers.Module5
  alias Hologram.Test.Fixtures.Router.Helpers.Module6
  alias Hologram.Test.Fixtures.Router.Helpers.Module7

  use_module_stub :asset_path_registry

  # An error page is defined inline rather than in a file fixture, because a file fixture would be an
  # error page of the app the compile.hologram Mix task tests compile.
  defmodule ErrorPage1 do
    use Hologram.ErrorPage

    status 404

    layout Hologram.Test.Fixtures.LayoutFixture

    @impl Page
    def template, do: ~HOLO""
  end

  setup :set_mox_global

  describe "asset_path/1" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
    end

    test "asset exists" do
      assert asset_path("test_dir_1/test_dir_2/test_file_1.css") ==
               "/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css"
    end

    test "asset doesn't exist" do
      assert_raise Hologram.AssetNotFoundError,
                   "there is no such asset: \"invalid_file.css\"",
                   fn ->
                     asset_path("invalid_file.css")
                   end
    end
  end

  test "chunk_bundle_path/1" do
    assert chunk_bundle_path("ABCDEFGH") == "/hologram/chunk-ABCDEFGH.js"
  end

  test "page_bundle_path/2" do
    assert page_bundle_path(Aaa.Bbb, "abc") == "/hologram/page-Aaa.Bbb-abc.js"
  end

  describe "route_param_names/1" do
    test "route without params" do
      assert route_param_names("/posts/new") == []
    end

    test "route with params" do
      assert route_param_names("/posts/:id/comments/:comment_id") == [:id, :comment_id]
    end

    test "root route" do
      assert route_param_names("/") == []
    end
  end

  describe "page_path/1" do
    test "module arg" do
      assert page_path(Module1) == "/hologram-test-fixtures-router-helpers-module1"
    end

    test "error page" do
      assert_error ArgumentError,
                   ~s/error page "Hologram.Router.HelpersTest.ErrorPage1" has no route/,
                   fn ->
                     page_path(ErrorPage1)
                   end
    end

    test "tuple arg" do
      assert page_path({Module2, param_1: :abc, param_2: 123}) ==
               "/hologram-test-fixtures-router-helpers-module2/abc/123"
    end
  end

  describe "page_path/2" do
    test "page with a route that calls an undefined function of the page" do
      # A page whose route is built at runtime.
      defmodule InlinePageFixture1 do
        @spec __params__() :: list
        def __params__, do: []

        @spec __route__() :: String.t()
        def __route__, do: Module.safe_concat([__MODULE__]).my_fun()
      end

      assert_error UndefinedFunctionError,
                   "function Hologram.Router.HelpersTest.InlinePageFixture1.my_fun/0 is undefined or private",
                   fn ->
                     page_path(InlinePageFixture1, [])
                   end
    end

    test "page with a route that calls an undefined __route__/0 of another module" do
      # A page whose route is built at runtime.
      defmodule InlinePageFixture2 do
        @spec __params__() :: list
        def __params__, do: []

        @spec __route__() :: String.t()
        def __route__, do: Module.safe_concat(Aaa, Bbb).__route__()
      end

      assert_error UndefinedFunctionError,
                   "function Aaa.Bbb.__route__/0 is undefined (module Aaa.Bbb is not available)",
                   fn ->
                     page_path(InlinePageFixture2, [])
                   end
    end

    test "page that is not loaded" do
      :code.purge(Module1)
      :code.delete(Module1)
      refute :code.is_loaded(Module1)

      assert page_path(Module1, []) == "/hologram-test-fixtures-router-helpers-module1"
    end

    test "page removed after its params are read" do
      # An inline module has no beam, so it can't be loaded again.
      defmodule InlinePageFixture3 do
        @spec __params__() :: list
        def __params__ do
          :code.purge(__MODULE__)
          :code.delete(__MODULE__)

          []
        end
      end

      assert_error UndefinedFunctionError,
                   "function Hologram.Router.HelpersTest.InlinePageFixture3.__route__/0 is undefined (module Hologram.Router.HelpersTest.InlinePageFixture3 is not available)",
                   fn ->
                     page_path(InlinePageFixture3, [])
                   end
    end

    test "page unloaded after its params are read" do
      assert page_path(Module4, []) == "/hologram-test-fixtures-router-helpers-module4"
    end

    test "error page" do
      assert_error ArgumentError,
                   ~s/error page "Hologram.Router.HelpersTest.ErrorPage1" has no route/,
                   fn ->
                     page_path(ErrorPage1, status: 404)
                   end
    end

    test "valid keyword params" do
      assert page_path(Module2, param_1: :abc, param_2: 123) ==
               "/hologram-test-fixtures-router-helpers-module2/abc/123"
    end

    test "valid map params" do
      assert page_path(Module2, %{param_1: :abc, param_2: 123}) ==
               "/hologram-test-fixtures-router-helpers-module2/abc/123"
    end

    test "URL encodes params" do
      assert page_path(Module3, x: "hello world", y: :"foo/bar") ==
               "/hologram-test-fixtures-router-helpers-module3/hello%20world/foo%2Fbar"
    end

    test "escapes a route param that browsers would drop from the path" do
      assert page_path(Module2, param_1: "..", param_2: 123) ==
               "/hologram-test-fixtures-router-helpers-module2/~../123"
    end

    test "route param whose name starts with another route param's name" do
      assert page_path(Module6, id: 1, id_slug: "journey") ==
               "/hologram-test-fixtures-router-helpers-module6/1/journey"
    end

    test "missing single param" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
                   fn ->
                     page_path(Module2, param_2: 123)
                   end
    end

    test "missing multiple params" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
                   fn ->
                     page_path(Module2, [])
                   end
    end

    test "extraneous single param" do
      assert_raise ArgumentError,
                   ~s/page "Hologram.Test.Fixtures.Router.Helpers.Module2" doesn't expect "param_3" param/,
                   fn ->
                     page_path(Module2, param_1: :abc, param_2: 123, param_3: "xyz")
                   end
    end

    test "extraneous multiple params" do
      assert_raise ArgumentError,
                   ~s/page "Hologram.Test.Fixtures.Router.Helpers.Module2" doesn't expect "param_3" param/,
                   fn ->
                     page_path(Module2, param_1: :abc, param_2: 123, param_3: "xyz", param_4: 987)
                   end
    end

    test "route param given nil" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_1" param',
                   fn ->
                     page_path(Module2, param_1: nil, param_2: 123)
                   end
    end

    test "route param given empty string" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module2" expects "param_2" param',
                   fn ->
                     page_path(Module2, param_1: :abc, param_2: "")
                   end
    end

    test "query params sorted by name" do
      params = [q: "elixir", page: 2, id: 7, "sort by&x": "date", category: "news"]

      assert page_path(Module5, params) ==
               "/hologram-test-fixtures-router-helpers-module5/7?category=news&page=2&q=elixir&sort%20by%26x=date"
    end

    test "query params given as a map" do
      assert page_path(Module5, %{id: 7, q: "elixir", page: 2}) ==
               "/hologram-test-fixtures-router-helpers-module5/7?page=2&q=elixir"
    end

    test "query params with defaults not given" do
      assert page_path(Module5, id: 7, q: "elixir") ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=elixir"
    end

    test "query param equal to its default" do
      assert page_path(Module5, id: 7, q: "elixir", page: 1, "sort by&x": "name") ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=elixir"
    end

    test "query param equal to its default in string form" do
      assert page_path(Module5, id: 7, q: "elixir", page: "1", "sort by&x": :name) ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=elixir"
    end

    test "query param with a default given nil or empty string" do
      assert page_path(Module5, id: 7, q: "elixir", page: nil, category: "") ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=elixir"
    end

    test "query param with a nil default given a value" do
      assert page_path(Module5, id: 7, q: "elixir", category: :news) ==
               "/hologram-test-fixtures-router-helpers-module5/7?category=news&q=elixir"
    end

    # -0.0 == 0.0, but the page casts -0.0 back with its sign.
    test "query param -0.0 with a 0.0 default" do
      assert page_path(Module7, float_zero: -0.0) ==
               "/hologram-test-fixtures-router-helpers-module7?float_zero=-0.0"
    end

    test "query param 0.0 with a 0.0 default" do
      assert page_path(Module7, float_zero: 0.0) ==
               "/hologram-test-fixtures-router-helpers-module7"
    end

    test "query param -0.0 with a -0.0 default" do
      assert page_path(Module7, negative_zero: -0.0) ==
               "/hologram-test-fixtures-router-helpers-module7"
    end

    test "query param 0.0 with a -0.0 default" do
      assert page_path(Module7, negative_zero: 0.0) ==
               "/hologram-test-fixtures-router-helpers-module7?negative_zero=0.0"
    end

    test "query param 0 with a -0.0 default" do
      assert page_path(Module7, negative_zero: 0) ==
               "/hologram-test-fixtures-router-helpers-module7?negative_zero=0"
    end

    test "URL encodes query params" do
      assert page_path(Module5, id: 7, q: "a b&c=d") ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=a%20b%26c%3Dd"
    end

    test "doesn't escape a query param of two dots" do
      assert page_path(Module5, id: 7, q: "..") ==
               "/hologram-test-fixtures-router-helpers-module5/7?q=.."
    end

    test "missing required query param" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param',
                   fn ->
                     page_path(Module5, id: 7)
                   end
    end

    test "required query param given nil" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param, got nil',
                   fn ->
                     page_path(Module5, id: 7, q: nil)
                   end
    end

    # Only nil and "" count as not given, the same values the client's page fetch leaves out or
    # sends empty, so [] gets the value type error rather than the missing param error.
    test "required query param given an empty list" do
      assert_raise ArgumentError,
                   "invalid param value type (only atom, float, integer and string types are allowed), got: []",
                   fn ->
                     page_path(Module5, id: 7, q: [])
                   end
    end

    test "route param given a list" do
      assert_raise ArgumentError,
                   "invalid param value type (only atom, float, integer and string types are allowed), got: [1, 2]",
                   fn ->
                     page_path(Module2, param_1: :abc, param_2: [1, 2])
                   end
    end

    test "required query param given a tuple" do
      assert_raise ArgumentError,
                   "invalid param value type (only atom, float, integer and string types are allowed), got: {1, 2}",
                   fn ->
                     page_path(Module5, id: 7, q: {1, 2})
                   end
    end

    test "query param with a default given a map" do
      assert_raise ArgumentError,
                   "invalid param value type (only atom, float, integer and string types are allowed), got: %{a: 1}",
                   fn ->
                     page_path(Module5, id: 7, q: "elixir", category: %{a: 1})
                   end
    end

    # The charlist's text equals the default, so it would be left out without the type check.
    test "query param with a default given a charlist" do
      assert_raise ArgumentError,
                   ~s'invalid param value type (only atom, float, integer and string types are allowed), got: ~c"name"',
                   fn ->
                     page_path(Module5, id: 7, q: "elixir", "sort by&x": ~c"name")
                   end
    end

    test "required query param given empty string" do
      assert_raise ArgumentError,
                   ~s'page "Hologram.Test.Fixtures.Router.Helpers.Module5" expects "q" param, got ""',
                   fn ->
                     page_path(Module5, id: 7, q: "")
                   end
    end

    test "extraneous param on a page with query params" do
      assert_raise ArgumentError,
                   ~s/page "Hologram.Test.Fixtures.Router.Helpers.Module5" doesn't expect "utm_source" param/,
                   fn ->
                     page_path(Module5, id: 7, q: "elixir", utm_source: "x")
                   end
    end
  end
end
