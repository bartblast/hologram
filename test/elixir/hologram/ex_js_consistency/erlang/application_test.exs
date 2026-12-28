defmodule Hologram.ExJsConsistency.Erlang.ApplicationTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/application_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "get_application/1" do
    test "module belonging to an application" do
      assert :application.get_application(Hologram) == {:ok, :hologram}
    end

    # Case not possible on the server - every loaded module belongs to an
    # application, whereas the client places a module only when the compiler
    # emitted its metadata.
    # test "module carrying no metadata"

    test "module that isn't in the bundle" do
      assert :application.get_application(NoSuchModule) == :undefined
    end

    test "raises FunctionClauseError if the argument is not an atom" do
      module = wrap_term(123)

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":application.get_application/1", [123]),
                   fn -> :application.get_application(module) end
    end
  end

  # The app name is unique to these tests, since the app env is shared by the whole VM.
  describe "get_env/2" do
    test "key is set" do
      Application.put_env(:my_erlang_get_env_app, :my_key, 42)

      assert :application.get_env(:my_erlang_get_env_app, :my_key) == {:ok, 42}
    after
      Application.delete_env(:my_erlang_get_env_app, :my_key)
    end

    test "key is set to nil" do
      Application.put_env(:my_erlang_get_env_app, :my_nil_key, nil)

      assert :application.get_env(:my_erlang_get_env_app, :my_nil_key) == {:ok, nil}
    after
      Application.delete_env(:my_erlang_get_env_app, :my_nil_key)
    end

    test "key is not set" do
      Application.put_env(:my_erlang_get_env_app, :my_other_key, 1)

      assert :application.get_env(:my_erlang_get_env_app, :my_key_not_set) == :undefined
    after
      Application.delete_env(:my_erlang_get_env_app, :my_other_key)
    end

    test "app is not set" do
      assert :application.get_env(:my_erlang_get_env_app_not_set, :my_key) == :undefined
    end

    test "app is not an atom" do
      app = wrap_term("elixir")

      assert :application.get_env(app, :time_zone_database) == :undefined
    end

    test "key is not an atom" do
      key = wrap_term("time_zone_database")

      assert :application.get_env(:elixir, key) == :undefined
    end

    test "default :ansi_syntax_colors of :elixir" do
      assert :application.get_env(:elixir, :ansi_syntax_colors) ==
               {:ok,
                [
                  atom: :cyan,
                  binary: :default_color,
                  boolean: :magenta,
                  charlist: :yellow,
                  list: :default_color,
                  map: :default_color,
                  nil: :magenta,
                  number: :yellow,
                  string: :green,
                  tuple: :default_color,
                  variable: :light_cyan,
                  call: :default_color,
                  operator: :default_color
                ]}
    end

    test "default :time_zone_database of :elixir" do
      assert :application.get_env(:elixir, :time_zone_database) ==
               {:ok, Calendar.UTCOnlyTimeZoneDatabase}
    end
  end

  describe "get_key/2" do
    test "vsn of a known application" do
      assert {:ok, vsn} = :application.get_key(:hologram, :vsn)
      assert is_list(vsn)
    end

    test "vsn of an unknown application" do
      assert :application.get_key(:no_such_app, :vsn) == :undefined
    end

    test "vsn of an unknown application named like an Object.prototype member" do
      assert :application.get_key(:constructor, :vsn) == :undefined
    end

    # The client carries each application's version and nothing else of its
    # specification, so it answers :undefined here, whereas the server answers
    # with the value the application defines.
    test "key other than vsn" do
      assert {:ok, description} = :application.get_key(:hologram, :description)
      assert is_list(description)
    end

    test "application that is not an atom" do
      app = wrap_term("hologram")

      assert :application.get_key(app, :vsn) == :undefined
    end

    test "key that is not an atom" do
      assert :application.get_key(:hologram, wrap_term("vsn")) == :undefined
    end
  end
end
