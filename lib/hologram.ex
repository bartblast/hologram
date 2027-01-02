defmodule Hologram do
  alias Hologram.Component.Action
  alias Hologram.Reflection

  @build_env_key {__MODULE__, :build_env}

  # In bytes of the JSON of a batch's writes.
  # IMPORTANT: Config.maxBatchSize in assets/js/config.mjs is the hand-ported twin, pinned on both
  # tiers - always update both together ("max_write_batch_size/0" in test/elixir/hologram_test.exs,
  # "maxBatchSize" in test/javascript/config_test.mjs).
  @default_max_write_batch_size 8_000_000

  @dev_test_env_names ["dev", "test"]

  @doc """
  Returns `true` when the client-side runtime error overlay is enabled, `false`
  otherwise.

  Controlled by the `:client_error_overlay` application environment key, which
  defaults to whatever `client_stacktraces?/0` returns, so turning client
  diagnostics on turns both on:

      config :hologram, client_error_overlay: false

  When enabled, an uncaught client error renders in the page as well as in the
  browser console. Uncaught errors reach the console in every environment - this
  setting only decides whether they are also shown in the page.

  In the `:dev` and `:test` environments it also decides whether an exception
  raised on the server shows over the error page for the status 500, with its
  message and stacktrace. Production never shows one, whatever this setting or
  `:client_stacktraces` says.

  Setting it to `false` alongside enabled stacktraces leaves the report in the
  console without putting an error screen in front of the app's users. The two
  reach different people: console output is read by whoever opens the devtools,
  whereas the overlay is shown to everyone who hits the error.

  The bundles get the value at compile time, so changing it requires recompiling
  them. The server reads it whenever it shows an error page for an exception.
  """
  @spec client_error_overlay?() :: boolean
  def client_error_overlay? do
    Application.get_env(:hologram, :client_error_overlay, client_stacktraces?())
  end

  @doc """
  Returns `true` when client-side stacktraces are enabled, `false` otherwise.

  Controlled by the `:client_stacktraces` application environment key, which
  defaults to `true` in the `:dev` and `:test` environments and `false`
  elsewhere:

      config :hologram, client_stacktraces: true

  When enabled, the compiler emits source metadata into the client bundle and
  the interpreter tracks a call stack, so errors raised on the client carry the
  same stacktraces as errors raised on the server. Error messages and rescue
  semantics are unaffected by this setting - they are identical in every
  environment.

  Enabling it outside of `:dev`/`:test` has trade-offs: argument values appear
  in stacktrace frames and can leave the device via screenshots, support tickets
  or pasted console output, source paths reveal the project's file layout, and
  the compiled Elixir in a bundle is roughly a quarter larger over the wire.

  The value is read at compile time, so changing it requires recompiling the
  bundles.
  """
  @spec client_stacktraces?() :: boolean
  def client_stacktraces? do
    Application.get_env(:hologram, :client_stacktraces, env() in [:dev, :test])
  end

  @doc """
  Runs an action of the component with the given cid, from a process in the browser.

  The cid can also be `"page"` or `"layout"`. The params are a keyword list or a map. Returns `:ok`
  at once, without waiting for the action to run. Actions run in the order of the calls, and the
  browser can paint between two of them:

      def action(:import, _params, component) do
        spawn_link(fn ->
          for percent <- 1..100 do
            Process.sleep(50)
            Hologram.dispatch_action("page", :show_progress, percent: percent)
          end
        end)

        component
      end

  The browser paints only once every process waits or has ended, so a process that reports its
  progress has to wait between the steps, like with `Process.sleep/1`.

  It works in an action, in a process and in a callback JavaScript calls. An action of a component
  that still awaits a task in another action runs once that one ends. To run another action after
  the current one, use `Hologram.Component.put_action/3`.

  The action belongs to the page the process was started on. When that page has been left, the
  action waits for the user to go back to it, and is dropped with a warning if the page can't be
  restored. In an app that uses the data layer, it's also dropped when the logged-in user has
  changed since the process started.

  Start the process in an action with `spawn_link` or `start_link`, so that it pauses while the page
  is left and goes on once the page is restored. One that isn't linked to a component of the page in a
  way that pauses it keeps running. The browser console then shows a warning when it runs an action on
  the left page, once for each process, unless the action is dropped.

  A cid no component of the page has had gives an uncaught error when the action would run. The
  process goes on.

  Raises `Hologram.MisuseError` in the browser when it's called in a template, a client-side
  `init/2` or a derived field, or in a process of a server the whole app shares, like the one that
  runs the function given to `:timer.apply_after/4`.

  On the server it does nothing, as there is no page there. To run an action in the browser from
  server code, use `Hologram.Realtime.broadcast_action/3`.
  """
  @spec dispatch_action(String.t(), atom, keyword | map) :: :ok
  def dispatch_action(cid, name, params \\ %{}) when is_binary(cid) and is_atom(name) do
    schedule_action(%Action{name: name, params: Map.new(params), target: cid})
  end

  @doc """
  Returns `true` when Hologram's runtime is enabled, `false` otherwise.

  Hologram is always enabled outside of the `:dev` and `:test` environments. In
  `:dev` and `:test` it is disabled unless the `HOLOGRAM_START` environment
  variable is set to `"1"` (as `mix holo` does). When disabled, Hologram's
  supervision children are not started and `Hologram.Router` passes requests
  straight through to the next plug instead of trying to serve them.
  """
  @spec enabled?() :: boolean
  def enabled? do
    env() not in [:dev, :test] or System.get_env("HOLOGRAM_START") == "1"
  end

  @doc """
  Returns the current environment.

  Any name the deployment uses, not only `:dev`, `:test` and `:prod`. Resolved by where the code
  runs:

    * in a release - the env the release was built in, which Hologram's compiler records in the
      build dir. `HOLOGRAM_ENV` names another env to run a release built as anything but `:dev` or
      `:test` as, like `"staging"`, but never `"dev"` or `"test"`: a release built as `:dev` or
      `:test` runs only with `HOLOGRAM_ENV` naming that env, and raises otherwise. `MIX_ENV` is
      never read.

    * in a Mix project - `HOLOGRAM_ENV`, else `MIX_ENV`, else `:test` while ExUnit runs, else
      Mix's env.

    * anywhere else, like a node started without Mix or the release script - `HOLOGRAM_ENV`,
      else the env the app was built in, which raises when that is `:dev` or `:test`.

  Raises where the build env is needed and Hologram's compiler never recorded it.
  """
  @spec env() :: atom
  def env do
    cond do
      release?() -> release_env()
      mix_project?() -> mix_project_env()
      true -> standalone_env()
    end
  end

  @doc """
  Returns how many bytes the JSON of the writes one action makes may take.

  Controlled by the `:max_write_batch_size` key of the `:sync` config, which
  defaults to 8,000,000:

      config :hologram, :sync, max_write_batch_size: 1_000_000

  The limit holds in the browser and on the server. An action whose writes
  would take more than this raises `Hologram.WriteBatchTooLargeError`, and the
  server refuses a write request whose body is bigger than this plus up to
  64,000 bytes for the rest of the request. Setting it lower fits the batches
  the browser sends to a proxy in front of the app that refuses bigger
  requests, and the proxy has to let through requests that much bigger than
  the limit. Lowering it also refuses the batches browsers queued before
  the change whose request is over the new limit plus 64,000 bytes.

  Decoding a write request may take up to 128 MB of the server's memory, or 16
  bytes for each byte of this limit when that's more, so setting it higher lets
  one request take more memory. The server refuses a batch that needs more than
  that, even one under this limit. A batch of up to about 2 MB fits
  whatever it holds.

  The value must be a positive integer, otherwise this raises
  `ArgumentError`. The runtime bundle gets the value at compile time, so it
  has to be set in `config/config.exs` rather than `config/runtime.exs`:
  the app refuses to boot when the value differs from the one the runtime
  bundle was compiled with.
  """
  @spec max_write_batch_size() :: pos_integer
  def max_write_batch_size do
    configured =
      :hologram
      |> Application.get_env(:sync, [])
      |> Keyword.get(:max_write_batch_size)

    case configured do
      nil ->
        @default_max_write_batch_size

      size when is_integer(size) and size > 0 ->
        size

      other ->
        raise ArgumentError,
              "config :hologram, :sync, max_write_batch_size: expects a positive integer, " <>
                "got: #{inspect(other)}"
    end
  end

  # A release that ships and starts :mix runs Mix with no project pushed, and its Mix env says
  # nothing about the build. A registered project stack means Mix is loaded, and checking it first
  # spares a node without Mix the code server round trip on every call.
  @doc false
  @spec mix_project?() :: boolean
  def mix_project? do
    Process.whereis(Mix.ProjectStack) != nil and Mix.Project.get() != nil
  end

  # Whether the client runs compiled code on the scheduler (see assets/js/erts/scheduler.mjs), which
  # the runtime bundle ships only then. On by default, and only tests turn it off. Read when called,
  # not at compile time, so that they can change it.
  # TODO: in #2305, remove this setting with the way compiled code runs without the scheduler.
  @doc false
  @spec pausable_execution?() :: boolean
  def pausable_execution? do
    Application.get_env(:hologram, :pausable_execution, true)
  end

  # Does nothing on the server, where there is no page to run the action on. Implemented in JavaScript
  # for the client.
  @doc false
  @spec schedule_action(Action.t()) :: :ok
  def schedule_action(%Action{}), do: :ok

  @doc """
  Returns the secret key base.

  Uses the `SECRET_KEY_BASE` env var when set. In embedded mode, `:dev` and
  `:test` fall back to the Phoenix endpoint's configured `:secret_key_base` -
  standalone mode has no endpoint to read it from. Everywhere else the env var
  is required.
  """
  @spec secret_key_base() :: String.t()
  def secret_key_base do
    System.get_env("SECRET_KEY_BASE") || dev_test_secret_key_base()
  end

  # Whether code that several pages reach is built into files those pages share, instead of into each
  # page's own bundle (see Hologram.Compiler.SharedPageCode). Off by default. Read when called, not at
  # compile time, so that tests can change it.
  # TODO: in #3252, turn it on.
  @doc false
  @spec share_page_code?() :: boolean
  def share_page_code? do
    Application.get_env(:hologram, :share_page_code, false)
  end

  # Whether the runtime bundle ships the pool of web workers (see assets/js/erts/worker_pool.mjs), which
  # it does only with pausable execution on, as the workers run their calls on the scheduler. Off by
  # default, and only tests turn it on. Read when called, not at compile time, so that they can change it.
  # TODO: in #2314, turn it on.
  @doc false
  @spec worker_pool?() :: boolean
  def worker_pool? do
    Application.get_env(:hologram, :worker_pool, false)
  end

  # Cached, since env/0 runs on every request and the file can't change under a running app.
  defp build_env(missing_advice) do
    case :persistent_term.get(@build_env_key, nil) do
      nil ->
        path =
          missing_advice
          |> build_env_dir!()
          |> Path.join(Reflection.build_env_file_name())

        case File.read(path) do
          {:ok, content} ->
            build_env = String.trim(content)
            :persistent_term.put(@build_env_key, build_env)
            build_env

          {:error, reason} ->
            raise "Hologram could not read the env the app was built in from #{path} " <>
                    "(#{inspect(reason)}). #{missing_advice}"
        end

      build_env ->
        build_env
    end
  end

  # Reflection.build_dir/0 can't name the dir when the code server can't place Hologram's app,
  # like in an escript or with Hologram's ebin outside a hologram/ebin path.
  defp build_env_dir!(missing_advice) do
    case :code.priv_dir(:hologram) do
      {:error, reason} ->
        raise "Hologram could not read the env the app was built in, since it could not find " <>
                "its priv dir (#{inspect(reason)}). #{missing_advice}"

      _priv_dir ->
        Reflection.build_dir()
    end
  end

  defp dev_test_build_error(build_env) do
    "This app was built in the #{build_env} env, which runs only with the HOLOGRAM_ENV " <>
      "environment variable set to #{build_env}. Build a release to deploy with " <>
      "MIX_ENV=prod, or set HOLOGRAM_ENV=#{build_env} to run this one as #{build_env}."
  end

  defp dev_test_secret_key_base do
    if env() in [:dev, :test] do
      endpoint = Reflection.phoenix_endpoint()
      otp_app = Reflection.otp_app()

      (endpoint && Application.get_env(otp_app, endpoint)[:secret_key_base]) ||
        raise """
        Hologram could not resolve a secret key base. Set the SECRET_KEY_BASE \
        environment variable, or configure :secret_key_base on your Phoenix \
        endpoint (config :my_app, MyAppWeb.Endpoint, secret_key_base: ...).
        """
    else
      raise "Hologram requires the SECRET_KEY_BASE environment variable to be set in this environment."
    end
  end

  defp mix_project_env do
    env_name = System.get_env("HOLOGRAM_ENV") || System.get_env("MIX_ENV")

    cond do
      env_name ->
        to_env_atom(env_name)

      Process.whereis(ExUnit.Server) ->
        :test

      true ->
        # credo:disable-for-next-line Credo.Check.Warning.MixEnv
        Mix.env()
    end
  end

  # The release script exports both for every command. RELEASE_NAME alone is a common enough name
  # for a shell or Dockerfile to export for reasons of its own.
  defp release? do
    System.get_env("RELEASE_NAME") != nil and System.get_env("RELEASE_ROOT") != nil
  end

  defp release_env do
    hologram_env = System.get_env("HOLOGRAM_ENV")

    # HOLOGRAM_ENV can't stand in for the build env here: it may not name dev or test unless the
    # build env does.
    build_env =
      build_env(
        "Build the release with Hologram's compiler in the project's compilers " <>
          "(compilers: Mix.compilers() ++ [:hologram])."
      )

    cond do
      build_env in @dev_test_env_names ->
        if hologram_env == build_env do
          to_env_atom(build_env)
        else
          raise dev_test_build_error(build_env)
        end

      hologram_env in @dev_test_env_names ->
        raise "HOLOGRAM_ENV is #{hologram_env}, but this release was built in the " <>
                "#{build_env} env, which can't run as #{hologram_env}. To run a release as " <>
                "#{hologram_env}, build it with MIX_ENV=#{hologram_env} and run it with " <>
                "HOLOGRAM_ENV=#{hologram_env}."

      hologram_env ->
        to_env_atom(hologram_env)

      true ->
        to_env_atom(build_env)
    end
  end

  defp standalone_env do
    if hologram_env = System.get_env("HOLOGRAM_ENV") do
      to_env_atom(hologram_env)
    else
      build_env =
        build_env(
          "Set the HOLOGRAM_ENV environment variable, or build the app with Hologram's " <>
            "compiler in the project's compilers (compilers: Mix.compilers() ++ [:hologram])."
        )

      if build_env in @dev_test_env_names do
        raise dev_test_build_error(build_env)
      end

      to_env_atom(build_env)
    end
  end

  # The name comes from the deployment's own configuration - an env var whoever runs the
  # release sets, or the env the app was built in - so the atoms this can create are bounded by
  # the environments they run, never by anything a request carries. Requiring an existing atom
  # instead would tie the framework to Mix: a release carries no Mix, so an environment name that
  # no loaded module happens to mention has no atom yet, and the boot dies on it (found 2026-08-13
  # booting a bare node as "prod").
  # sobelow_skip ["DOS.StringToAtom"]
  defp to_env_atom(env_name) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    String.to_atom(env_name)
  end
end
