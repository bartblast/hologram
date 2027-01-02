defmodule Hologram.ExJsConsistency.Erlang.ApplicationTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/application_test.mjs
  Always update both together.
  """

  # Not async: loads applications, which the whole VM sees.
  use Hologram.Test.BasicCase, async: false

  @moduletag :consistency

  defp load_app(app, opts) do
    :ok = :application.load({:application, app, opts})
    on_exit(fn -> :application.unload(app) end)
  end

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

  # The env is the one of the running node, so these tests set a key of their own
  # and delete it afterwards, instead of clearing the env the way the JS tests do.
  describe "get_env/2" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :ex_js_consistency_get_env_2) end)
    end

    test "key set" do
      Application.put_env(:hologram, :ex_js_consistency_get_env_2, 123)

      assert :application.get_env(:hologram, :ex_js_consistency_get_env_2) == {:ok, 123}
    end

    test "key not set" do
      assert :application.get_env(:hologram, :no_such_key) == :undefined
    end

    test "app not set" do
      assert :application.get_env(:no_such_app, :my_key) == :undefined
    end

    test "value is nil" do
      Application.put_env(:hologram, :ex_js_consistency_get_env_2, nil)

      assert :application.get_env(:hologram, :ex_js_consistency_get_env_2) == {:ok, nil}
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

    # The JS side is the getAll() test "returns the default env of :elixir" in
    # test/javascript/erts/application_env_test.mjs. The env is read from elixir.app, since the one
    # of the running node also holds what was set at boot, like :ansi_enabled.
    test "default env of :elixir" do
      app_file = Application.app_dir(:elixir, "ebin/elixir.app")
      {:ok, [{:application, :elixir, spec}]} = :file.consult(app_file)

      assert Enum.sort(spec[:env]) == [
               ansi_syntax_colors: [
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
               ],
               check_endianness: true,
               dbg_callback: {Macro, :dbg, []},
               time_zone_database: Calendar.UTCOnlyTimeZoneDatabase
             ]
    end

    # The JS side is the getAll() test "returns the default env of :logger" in
    # test/javascript/erts/application_env_test.mjs, which has only the keys the code of Logger reads on
    # the client.
    test "default env of :logger" do
      app_file = Application.app_dir(:logger, "ebin/logger.app")
      {:ok, [{:application, :logger, spec}]} = :file.consult(app_file)
      client_keys = [:translator_inspect_opts, :translators, :truncate, :utc_log]

      client_env =
        spec[:env]
        |> Keyword.take(client_keys)
        |> Enum.sort()

      assert client_env == [
               translator_inspect_opts: [],
               translators: [{Logger.Translator, :translate}],
               truncate: 8096,
               utc_log: false
             ]
    end
  end

  describe "get_env/3" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :ex_js_consistency_get_env_3) end)
    end

    test "key set" do
      Application.put_env(:hologram, :ex_js_consistency_get_env_3, 123)

      assert :application.get_env(:hologram, :ex_js_consistency_get_env_3, :my_default) == 123
    end

    test "key not set" do
      assert :application.get_env(:hologram, :no_such_key, :my_default) == :my_default
    end

    test "app not set" do
      assert :application.get_env(:no_such_app, :my_key, :my_default) == :my_default
    end

    test "value is nil" do
      Application.put_env(:hologram, :ex_js_consistency_get_env_3, nil)

      assert :application.get_env(:hologram, :ex_js_consistency_get_env_3, :my_default) == nil
    end

    test "arguments that are not atoms" do
      app = wrap_term("my_app")
      key = wrap_term(1)

      assert :application.get_env(app, key, :my_default) == :my_default
    end

    test "default :time_zone_database of :elixir" do
      assert :application.get_env(:elixir, :time_zone_database, :my_default) ==
               Calendar.UTCOnlyTimeZoneDatabase
    end
  end

  describe "get_key/2" do
    test "vsn of a known application" do
      assert {:ok, vsn} = :application.get_key(:hologram, :vsn)
      assert is_list(vsn)
    end

    test "vsn of an application whose spec has no version" do
      load_app(:ex_js_consistency_get_key_2_no_version, [])

      assert :application.get_key(:ex_js_consistency_get_key_2_no_version, :vsn) == {:ok, []}
    end

    test "vsn that is a binary" do
      load_app(:ex_js_consistency_get_key_2_binary_version, vsn: "1.2.3")

      assert :application.get_key(:ex_js_consistency_get_key_2_binary_version, :vsn) ==
               {:ok, "1.2.3"}
    end

    test "vsn that is nil" do
      load_app(:ex_js_consistency_get_key_2_nil_version, vsn: nil)

      assert :application.get_key(:ex_js_consistency_get_key_2_nil_version, :vsn) == {:ok, nil}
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
