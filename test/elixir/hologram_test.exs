defmodule HologramTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram

  alias Hologram.Component.Action
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.PhoenixEndpoint

  @build_env_key {Hologram, :build_env}

  # The action the given function schedules. The server does nothing with it, so it's read from a trace
  # of the call.
  defp scheduled_action(fun) do
    mfa = {Hologram, :schedule_action, 1}
    test_pid = self()

    # A process can't trace its own calls, so another one gets the trace message.
    tracer =
      spawn_link(fn ->
        receive do
          {:trace_ts, ^test_pid, :call, {Hologram, :schedule_action, [action]}, _timestamp} ->
            send(test_pid, {:scheduled_action, action})
        end
      end)

    :erlang.trace_pattern(mfa, true, [{:meta, tracer}])

    try do
      fun.()
    after
      :erlang.trace_pattern(mfa, false, [:meta])
    end

    assert_receive {:scheduled_action, action}

    action
  end

  describe "client_error_overlay?/0" do
    setup do
      on_exit(fn ->
        Application.delete_env(:hologram, :client_error_overlay)
        Application.delete_env(:hologram, :client_stacktraces)
      end)

      :ok
    end

    test "follows enabled stacktraces when the config key is not set" do
      Application.delete_env(:hologram, :client_error_overlay)
      Application.put_env(:hologram, :client_stacktraces, true)

      assert client_error_overlay?()
    end

    test "follows disabled stacktraces when the config key is not set" do
      Application.delete_env(:hologram, :client_error_overlay)
      Application.put_env(:hologram, :client_stacktraces, false)

      refute client_error_overlay?()
    end

    test "is true when the config key is set to true" do
      Application.put_env(:hologram, :client_error_overlay, true)

      assert client_error_overlay?()
    end

    test "is false when the config key is set to false" do
      Application.put_env(:hologram, :client_error_overlay, false)

      refute client_error_overlay?()
    end

    test "is false with stacktraces enabled when the config key is set to false" do
      Application.put_env(:hologram, :client_error_overlay, false)
      Application.put_env(:hologram, :client_stacktraces, true)

      refute client_error_overlay?()
    end
  end

  describe "client_stacktraces?/0" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)

      :ok
    end

    test "defaults to true in dev/test when the config key is not set" do
      Application.delete_env(:hologram, :client_stacktraces)

      assert client_stacktraces?()
    end

    test "is true when the config key is set to true" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert client_stacktraces?()
    end

    test "is false when the config key is set to false" do
      Application.put_env(:hologram, :client_stacktraces, false)

      refute client_stacktraces?()
    end
  end

  describe "dispatch_action/3" do
    test "returns :ok" do
      assert dispatch_action("my_cid", :my_action) == :ok
    end

    test "schedules an action with no params by default" do
      assert scheduled_action(fn -> dispatch_action("my_cid", :my_action) end) ==
               %Action{delay: 0, name: :my_action, params: %{}, target: "my_cid"}
    end

    test "takes the params as a keyword list" do
      assert scheduled_action(fn -> dispatch_action("my_cid", :my_action, a: 1, b: 2) end) ==
               %Action{name: :my_action, params: %{a: 1, b: 2}, target: "my_cid"}
    end

    test "takes the params as a map" do
      assert scheduled_action(fn -> dispatch_action("my_cid", :my_action, %{a: 1, b: 2}) end) ==
               %Action{name: :my_action, params: %{a: 1, b: 2}, target: "my_cid"}
    end

    test "raises when the cid is not a string" do
      assert_raise FunctionClauseError, fn ->
        dispatch_action(wrap_term(:my_cid), :my_action)
      end
    end

    test "raises when the name is not an atom" do
      assert_raise FunctionClauseError, fn ->
        dispatch_action("my_cid", wrap_term("my_action"))
      end
    end
  end

  describe "enabled?/0" do
    setup do
      original = System.get_env("HOLOGRAM_START")

      on_exit(fn ->
        if original do
          System.put_env("HOLOGRAM_START", original)
        else
          System.delete_env("HOLOGRAM_START")
        end
      end)

      :ok
    end

    test "is false in dev/test when HOLOGRAM_START is not set" do
      System.delete_env("HOLOGRAM_START")

      refute enabled?()
    end

    test "is true in dev/test when HOLOGRAM_START is set to \"1\"" do
      System.put_env("HOLOGRAM_START", "1")

      assert enabled?()
    end
  end

  describe "env/0" do
    setup do
      env_var_names = ["HOLOGRAM_ENV", "MIX_ENV", "RELEASE_NAME", "RELEASE_ROOT"]
      original_env_vars = Map.new(env_var_names, &{&1, System.get_env(&1)})

      # A var the runner happens to carry would answer for the environment the tests are
      # asserting about, so they start from none.
      Enum.each(env_var_names, &System.delete_env/1)

      build_dir = Reflection.build_dir()
      build_dir_existed? = File.dir?(build_dir)
      build_env_path = Path.join(build_dir, Reflection.build_env_file_name())
      original_build_env = File.read(build_env_path)

      # The library doesn't run Hologram's compiler on itself, so its build dir may not exist.
      File.mkdir_p!(build_dir)

      :persistent_term.erase(@build_env_key)

      on_exit(fn ->
        Enum.each(original_env_vars, fn
          {name, nil} -> System.delete_env(name)
          {name, value} -> System.put_env(name, value)
        end)

        case original_build_env do
          {:ok, content} -> File.write!(build_env_path, content)
          {:error, _reason} -> File.rm(build_env_path)
        end

        if not build_dir_existed? do
          File.rm_rf!(build_dir)
        end

        :persistent_term.erase(@build_env_key)
      end)

      [build_env_path: build_env_path]
    end

    test "returns the current environment" do
      assert env() == :test
    end

    test "returns an environment whose atom does not exist yet" do
      # Built at runtime and compared as a string: writing the name as an atom literal
      # anywhere in this file would create it at compile time, and the test would pass
      # against an implementation that only ever resolves existing atoms.
      env_name = "holo_env_#{System.unique_integer([:positive])}"

      System.put_env("HOLOGRAM_ENV", env_name)

      assert Atom.to_string(env()) == env_name
    end

    test "returns Mix's env in a Mix project with no env var set and ExUnit not running" do
      ex_unit_server = Process.whereis(ExUnit.Server)
      Process.unregister(ExUnit.Server)

      try do
        assert env() == Mix.env()
      after
        Process.register(ex_unit_server, ExUnit.Server)
      end
    end

    test "returns MIX_ENV in a Mix project with HOLOGRAM_ENV unset" do
      System.put_env("MIX_ENV", "prod")

      assert env() == :prod
    end

    test "returns HOLOGRAM_ENV over MIX_ENV in a Mix project" do
      System.put_env("HOLOGRAM_ENV", "prod")
      System.put_env("MIX_ENV", "dev")

      assert env() == :prod
    end

    test "returns the build env in a release with no env var set", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "prod")

      assert env() == :prod
    end

    test "ignores MIX_ENV in a release", %{build_env_path: build_env_path} do
      put_release_env_vars()
      File.write!(build_env_path, "prod")
      System.put_env("MIX_ENV", "dev")

      assert env() == :prod
    end

    test "returns HOLOGRAM_ENV in a release built as prod", %{build_env_path: build_env_path} do
      put_release_env_vars()
      File.write!(build_env_path, "prod")

      env_name = "holo_env_#{System.unique_integer([:positive])}"
      System.put_env("HOLOGRAM_ENV", env_name)

      assert Atom.to_string(env()) == env_name
    end

    test "raises on HOLOGRAM_ENV naming dev in a release built as prod", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "prod")
      System.put_env("HOLOGRAM_ENV", "dev")

      error = assert_raise RuntimeError, fn -> env() end

      assert error.message =~ "built in the prod env, which can't run as dev"
      assert error.message =~ "build it with MIX_ENV=dev and run it with HOLOGRAM_ENV=dev"
    end

    test "raises on HOLOGRAM_ENV naming test in a release built as prod", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "prod")
      System.put_env("HOLOGRAM_ENV", "test")

      error = assert_raise RuntimeError, fn -> env() end

      assert error.message =~ "built in the prod env, which can't run as test"
      assert error.message =~ "build it with MIX_ENV=test and run it with HOLOGRAM_ENV=test"
    end

    test "raises in a release built as dev with no env var set", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "dev")

      assert_raise RuntimeError, ~r/built in the dev env, which runs only with/, fn -> env() end
    end

    test "raises in a release built as dev with HOLOGRAM_ENV naming another env", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "dev")
      System.put_env("HOLOGRAM_ENV", "prod")

      assert_raise RuntimeError, ~r/built in the dev env, which runs only with/, fn -> env() end
    end

    test "returns dev in a release built as dev with HOLOGRAM_ENV naming dev", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.write!(build_env_path, "dev")
      System.put_env("HOLOGRAM_ENV", "dev")

      assert env() == :dev
    end

    test "raises in a release whose build env was never recorded", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.rm(build_env_path)

      assert_raise RuntimeError, ~r/could not read the env the app was built in/, fn -> env() end
    end

    test "raises in a release whose build env was never recorded, even with HOLOGRAM_ENV set", %{
      build_env_path: build_env_path
    } do
      put_release_env_vars()
      File.rm(build_env_path)
      System.put_env("HOLOGRAM_ENV", "staging")

      error = assert_raise RuntimeError, fn -> env() end

      assert error.message =~ "could not read the env the app was built in"
      assert error.message =~ "Build the release with Hologram's compiler"
      refute error.message =~ "Set the HOLOGRAM_ENV"
    end

    test "RELEASE_NAME without RELEASE_ROOT is not a release", %{build_env_path: build_env_path} do
      System.put_env("RELEASE_NAME", "my_app")
      File.write!(build_env_path, "prod")

      assert env() == :test
    end

    @tag timeout: 120_000
    test "returns the build env on a node started without Mix or the release script, ignoring MIX_ENV",
         %{build_env_path: build_env_path} do
      File.write!(build_env_path, "prod")

      assert call_on_peer_without_mix([{~c"MIX_ENV", ~c"dev"}]) == {:ok, :prod}
    end

    @tag timeout: 120_000
    test "raises on a node started without Mix or the release script when the app was built as test",
         %{build_env_path: build_env_path} do
      File.write!(build_env_path, "test")

      assert {:raised, message} = call_on_peer_without_mix([])
      assert message =~ "built in the test env, which runs only with"
    end

    @tag timeout: 120_000
    test "raises on a node started without Mix or the release script when the build env was never recorded",
         %{build_env_path: build_env_path} do
      File.rm(build_env_path)

      assert {:raised, message} = call_on_peer_without_mix([])
      assert message =~ "could not read the env the app was built in"
      assert message =~ "Set the HOLOGRAM_ENV environment variable"
    end

    @tag timeout: 120_000
    test "returns HOLOGRAM_ENV on a node started without Mix or the release script", %{
      build_env_path: build_env_path
    } do
      File.write!(build_env_path, "test")

      assert call_on_peer_without_mix([{~c"HOLOGRAM_ENV", ~c"prod"}]) == {:ok, :prod}
    end

    @tag timeout: 120_000
    test "raises on a node started without Mix or the release script when Hologram's priv dir can't be found" do
      hologram_ebin_dir = module_ebin_dir(Hologram)

      # The code server places an app's priv dir by its ebin's parent dir name, which a link to
      # the same ebin from a dir of another name doesn't give.
      link_parent_dir =
        Path.join(System.tmp_dir!(), "hologram_env_test_#{System.unique_integer([:positive])}")

      File.mkdir_p!(link_parent_dir)
      link_ebin_dir = Path.join(link_parent_dir, "ebin")
      File.ln_s!(hologram_ebin_dir, link_ebin_dir)

      try do
        replace_ebin_dir = fn code_path ->
          Enum.map(code_path, fn dir ->
            if to_string(dir) == hologram_ebin_dir,
              do: String.to_charlist(link_ebin_dir),
              else: dir
          end)
        end

        assert {:raised, message} = call_on_peer_without_mix([], replace_ebin_dir)
        assert message =~ "could not find its priv dir (:bad_name)"
        assert message =~ "Set the HOLOGRAM_ENV environment variable"
      after
        File.rm_rf!(link_parent_dir)
      end
    end
  end

  describe "max_write_batch_size/0" do
    # IMPORTANT!
    # The same default is pinned by "maxBatchSize" in test/javascript/config_test.mjs.
    # Always update both together.
    test "defaults to 8,000,000 when the config key is not set" do
      assert max_write_batch_size() == 8_000_000
    end

    test "is the configured value" do
      put_app_env(:sync, max_write_batch_size: 1_000_000)

      assert max_write_batch_size() == 1_000_000
    end

    test "takes any positive integer" do
      put_app_env(:sync, max_write_batch_size: 1)
      assert max_write_batch_size() == 1

      put_app_env(:sync, max_write_batch_size: 50_000_000)
      assert max_write_batch_size() == 50_000_000
    end

    test "raises for zero" do
      put_app_env(:sync, max_write_batch_size: 0)

      assert_raise ArgumentError,
                   "config :hologram, :sync, max_write_batch_size: expects a positive integer, got: 0",
                   fn -> max_write_batch_size() end
    end

    test "raises for a value that isn't an integer" do
      put_app_env(:sync, max_write_batch_size: "1000000")

      assert_raise ArgumentError, ~r/got: "1000000"$/, fn -> max_write_batch_size() end
    end

    test "ignores the key outside the :sync config" do
      Application.put_env(:hologram, :max_write_batch_size, 1_000_000)
      on_exit(fn -> Application.delete_env(:hologram, :max_write_batch_size) end)

      assert max_write_batch_size() == 8_000_000
    end
  end

  describe "mix_project?/0" do
    test "is true in a Mix project" do
      assert mix_project?()
    end

    test "is false when Mix runs with no project" do
      project = Mix.Project.pop()

      try do
        refute mix_project?()
      after
        Mix.ProjectStack.push(project.name, project.config, project.file)
      end
    end

    @tag timeout: 120_000
    test "is false on a node started without Mix" do
      assert call_on_peer_without_mix([], &Function.identity/1, :mix_project?) == {:ok, false}
    end
  end

  describe "pausable_execution?/0" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)

      :ok
    end

    test "defaults to true when the config key is not set" do
      Application.delete_env(:hologram, :pausable_execution)

      assert pausable_execution?()
    end

    test "is true when the config key is set to true" do
      Application.put_env(:hologram, :pausable_execution, true)

      assert pausable_execution?()
    end

    test "is false when the config key is set to false" do
      Application.put_env(:hologram, :pausable_execution, false)

      refute pausable_execution?()
    end
  end

  test "schedule_action/1" do
    assert schedule_action(%Action{name: :my_action, target: "my_cid"}) == :ok
  end

  describe "secret_key_base/0" do
    setup do
      original = System.get_env("SECRET_KEY_BASE")

      on_exit(fn ->
        if original do
          System.put_env("SECRET_KEY_BASE", original)
        else
          System.delete_env("SECRET_KEY_BASE")
        end

        Application.delete_env(:hologram, PhoenixEndpoint)
      end)

      :ok
    end

    test "uses the SECRET_KEY_BASE env var when set" do
      System.put_env("SECRET_KEY_BASE", "env-var-secret")

      assert secret_key_base() == "env-var-secret"
    end

    test "falls back to the endpoint's secret_key_base in dev/test when the env var is absent" do
      System.delete_env("SECRET_KEY_BASE")
      Application.put_env(:hologram, PhoenixEndpoint, secret_key_base: "endpoint-secret")

      assert secret_key_base() == "endpoint-secret"
    end

    test "raises in dev/test when neither the env var nor an endpoint secret is configured" do
      System.delete_env("SECRET_KEY_BASE")

      assert_raise RuntimeError, ~r/could not resolve a secret key base/, fn ->
        secret_key_base()
      end
    end
  end

  describe "share_page_code?/0" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :share_page_code) end)

      :ok
    end

    test "defaults to false when the config key is not set" do
      Application.delete_env(:hologram, :share_page_code)

      refute share_page_code?()
    end

    test "is true when the config key is set to true" do
      Application.put_env(:hologram, :share_page_code, true)

      assert share_page_code?()
    end

    test "is false when the config key is set to false" do
      Application.put_env(:hologram, :share_page_code, false)

      refute share_page_code?()
    end
  end

  describe "worker_pool?/0" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :worker_pool) end)

      :ok
    end

    test "defaults to false when the config key is not set" do
      Application.delete_env(:hologram, :worker_pool)

      refute worker_pool?()
    end

    test "is true when the config key is set to true" do
      Application.put_env(:hologram, :worker_pool, true)

      assert worker_pool?()
    end

    test "is false when the config key is set to false" do
      Application.put_env(:hologram, :worker_pool, false)

      refute worker_pool?()
    end
  end

  # Calls the given Hologram function (env/0 by default) on a fresh node with this node's code
  # path minus Mix's, the way a :peer node or a bare `erl` boot runs, with the given OS env vars
  # set and the code path passed through map_code_path.
  #
  # The boot and the two calls can take up to 105 seconds, more than the default 60 a test has, so
  # each test that uses this needs a longer timeout.
  defp call_on_peer_without_mix(env_vars, map_code_path \\ &Function.identity/1, fun \\ :env) do
    mix_ebin_dir = module_ebin_dir(Mix)

    code_path =
      :code.get_path()
      |> Enum.reject(&(to_string(&1) == mix_ebin_dir))
      |> map_code_path.()

    peer_opts = [args: Enum.flat_map(code_path, &[~c"-pa", &1]), env: env_vars]

    with_peer(peer_opts, fn call ->
      try do
        false = call.(Code, :ensure_loaded?, [Mix])

        {:ok, call.(Hologram, fun, [])}
      rescue
        error in RuntimeError -> {:raised, error.message}
      end
    end)
  end

  defp module_ebin_dir(module) do
    module
    |> :code.which()
    |> to_string()
    |> Path.dirname()
  end

  defp put_release_env_vars do
    System.put_env("RELEASE_NAME", "my_app")
    System.put_env("RELEASE_ROOT", "/opt/my_app")
  end
end
