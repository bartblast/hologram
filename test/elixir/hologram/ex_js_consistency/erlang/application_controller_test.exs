defmodule Hologram.ExJsConsistency.Erlang.ApplicationControllerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/application_controller_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # The env is global and the file is async, so the tests use apps of their own.
  @app :ex_js_consistency_application_controller
  @other_app :ex_js_consistency_application_controller_other
  @string_app "ex_js_consistency_application_controller"

  setup do
    on_exit(fn ->
      for app <- [@app, @other_app, @string_app],
          {key, _value} <- :application_controller.get_all_env(app) do
        :application_controller.unset_env(app, key)
      end
    end)
  end

  # A local function, so the requests are sent through the exported functions that make them.
  describe "call/1" do
    test "sets a key" do
      assert :application_controller.set_env(@app, :my_key, 1) == :ok
      assert :application.get_env(@app, :my_key) == {:ok, 1}
    end

    test "deletes a key" do
      :application_controller.set_env(@app, :my_key, 1)

      assert :application_controller.unset_env(@app, :my_key) == :ok
      assert :application.get_env(@app, :my_key) == :undefined
    end

    # Case not possible on the server, which always runs the application_controller process.
    # test "exits with noproc for any other request"
  end

  # A local function, so the requests are sent through the exported functions that make them.
  describe "call/2" do
    test "sets a key" do
      assert :application_controller.set_env(@app, :my_key, 1, []) == :ok
      assert :application.get_env(@app, :my_key) == {:ok, 1}
    end

    test "sets a key that has a value" do
      :application_controller.set_env(@app, :my_key, 1, [])

      assert :application_controller.set_env(@app, :my_key, 2, []) == :ok
      assert :application.get_env(@app, :my_key) == {:ok, 2}
    end

    test "sets a key with an app and a key that are not atoms" do
      assert :application_controller.set_env(@string_app, "my_key", 1, []) == :ok
      assert :application_controller.get_env(@string_app, "my_key") == {:ok, 1}
      assert :application.get_env(@app, :my_key) == :undefined
    end

    test "sets and deletes a key with the :persistent and :timeout options" do
      opts = [persistent: true, timeout: :infinity]

      assert :application_controller.set_env(@app, :my_key, 1, opts) == :ok
      assert :application.get_env(@app, :my_key) == {:ok, 1}

      assert :application_controller.unset_env(@app, :my_key, opts) == :ok
      assert :application.get_env(@app, :my_key) == :undefined
    end

    test "sets the keys of a config and keeps the other ones" do
      :application_controller.set_env(@app, :my_key, 1)
      :application_controller.set_env(@app, :my_kept_key, 2)

      config = [{@app, [my_key: 3, my_new_key: 4]}, {@other_app, [my_key: 5]}]

      assert :application_controller.set_env(config, []) == :ok
      assert :application.get_env(@app, :my_key) == {:ok, 3}
      assert :application.get_env(@app, :my_new_key) == {:ok, 4}
      assert :application.get_env(@app, :my_kept_key) == {:ok, 2}
      assert :application.get_env(@other_app, :my_key) == {:ok, 5}
    end

    test "sets nothing for an empty config" do
      assert :application_controller.set_env([], []) == :ok
    end

    test "deletes a key" do
      :application_controller.set_env(@app, :my_key, 1, [])

      assert :application_controller.unset_env(@app, :my_key, []) == :ok
      assert :application.get_env(@app, :my_key) == :undefined
    end

    test "deletes a key that isn't set" do
      assert :application_controller.unset_env(@app, :my_key, []) == :ok
    end

    # Case not possible on the server, which always runs the application_controller process.
    # test "exits with noproc for any other request"
  end

  # A local function, so the configs are given to set_env/2, which returns its errors. The texts with a
  # string in the wrong term differ on the client, which prints it as numbers.
  describe "check_conf_data/1" do
    test "valid config" do
      assert set_config([]) == :ok
      assert set_config([{@app, [a: 1, b: 2]}, {@other_app, []}]) == :ok
    end

    test "config that is not a list" do
      assert set_config(:abc) ==
               {:error, "configuration must be a list ended by <dot><whitespace>"}
    end

    test "improper config" do
      assert_error ArgumentError, build_argument_error_msg(3, "not a list"), fn ->
        set_config([{:my_app, []} | :abc])
      end
    end

    test "app config that is not a pair" do
      assert set_config([:abc]) == {:error, "invalid application config: abc"}
    end

    test "app name that is not an atom" do
      assert set_config([{1, []}]) ==
               {:error, "application: 1; application name must be an atom"}
    end

    test "env that is not a list" do
      assert set_config([{:my_app, 1}]) ==
               {:error, "application: my_app; parameters must be a list"}
    end

    test "duplicate app, reported before a bad parameter of the first one" do
      assert set_config([{:my_app, [:abc]}, {:my_app, []}]) ==
               {:error, "duplicate application config: my_app"}
    end

    test "parameter that is not a pair" do
      assert set_config([{:my_app, [:abc]}]) ==
               {:error, "application: my_app; invalid parameter: abc"}
    end

    test "parameter name that is not an atom" do
      assert set_config([{:my_app, [{1, 2}]}]) ==
               {:error, "application: my_app; invalid parameter name: 1"}
    end

    test "duplicate parameter" do
      assert set_config([{:my_app, [a: 1, b: 2, a: 3]}]) ==
               {:error, "application: my_app; duplicate parameter: a"}
    end

    test "improper env" do
      assert_error ArgumentError, build_argument_error_msg(3, "not a list"), fn ->
        set_config([{:my_app, [{:a, 1} | :abc]}])
      end
    end

    # The bad parameter after it keeps the config from being set on the BEAM's real kernel app.
    test "valid distributed parameter of kernel" do
      distributed = [{:a, []}, {:b, 1, [:c]}, {:d, :infinity, []}]

      assert set_config(kernel: [{:distributed, distributed}, :abc]) ==
               {:error, "application: kernel; invalid parameter: abc"}
    end

    test "invalid distributed parameter of kernel" do
      for distributed <- [:abc, [:abc], [{:a, 1.5, []}], [{:a, []} | :abc]] do
        assert set_config(kernel: [distributed: distributed]) ==
                 {:error, "application: kernel; erroneous parameter: distributed"}
      end
    end

    defp set_config(config) do
      case :application_controller.set_env(config, []) do
        {:error, text} -> {:error, List.to_string(text)}
        result -> result
      end
    end
  end

  describe "get_all_env/1" do
    # Sorted, since the BEAM gives the keys in an unspecified order.
    test "app with an env" do
      :application_controller.set_env(@app, :my_key, 1)
      :application_controller.set_env(@app, :my_other_key, nil)

      result = :application_controller.get_all_env(@app)

      assert Enum.sort(result) == [my_key: 1, my_other_key: nil]
    end

    test "app with no env" do
      assert :application_controller.get_all_env(:no_such_app) == []
    end

    test "app that is not an atom" do
      :application_controller.set_env(@app, :my_key, 1)

      assert :application_controller.get_all_env(@string_app) == []
    end
  end

  # The group leader of a test process belongs to no application, like the one of every process on the
  # client.
  test "get_application/1" do
    assert :application_controller.get_application(Process.group_leader()) == :undefined
  end

  test "get_pid_all_env/1" do
    assert :application_controller.get_pid_all_env(Process.group_leader()) == []
  end

  test "get_pid_all_key/1" do
    assert :application_controller.get_pid_all_key(Process.group_leader()) == []
  end

  test "get_pid_env/2" do
    assert :application_controller.get_pid_env(Process.group_leader(), :my_key) == :undefined
  end

  test "get_pid_key/2" do
    assert :application_controller.get_pid_key(Process.group_leader(), :vsn) == :undefined
  end
end
