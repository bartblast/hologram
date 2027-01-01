# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.MixProject do
  use Mix.Project

  @version "0.13.6"

  # Copied from Hologram.Commons.SystemUtils
  @windows_exec_suffixes [".bat", ".cmd", ".exe"]

  def aliases do
    [
      eslint:
        "cmd assets/node_modules/.bin/eslint --color --config assets/eslint.config.mjs assets/eslint/** assets/js/** benchmarks/javascript/** scripts/** test/javascript/** --no-error-on-unmatched-pattern",
      f: [
        "format",
        "format.js",
        "cmd cd test/ecosystem && mix format",
        "cmd cd test/features && mix format && mix format.js",
        "cmd cd test/umbrella && mix format"
      ],
      "format.js":
        "cmd assets/node_modules/.bin/prettier '*.yml' '.github/**' 'assets/*.json' 'assets/*.mjs' 'assets/eslint/**' 'assets/js/**' 'benchmarks/javascript/**' 'scripts/**' 'test/javascript/**' --config 'assets/.prettierrc.json' -u --write",
      "format.js.check":
        "cmd assets/node_modules/.bin/prettier '*.yml' '.github/**' 'assets/*.json' 'assets/*.mjs' 'assets/eslint/**' 'assets/js/**' 'benchmarks/javascript/**' 'scripts/**' 'test/javascript/**' --check --config 'assets/.prettierrc.json' --no-error-on-unmatched-pattern -u",
      # The npm packages come from the lockfiles, as in CI: a plain install would rewrite a
      # lockfile that another npm generated, dirtying the tree on a first setup.
      setup: [
        "deps.get",
        "cmd --cd assets npm clean-install",
        "cmd --cd test/ecosystem mix deps.get",
        "cmd --cd test/features mix deps.get",
        "cmd --cd test/features/assets npm clean-install",
        "cmd --cd test/umbrella mix deps.get",
        "cmd --cd test/umbrella/assets npm clean-install"
      ],
      t: ["test", "test.js"],
      "test.js": [&test_js/1]
    ]
  end

  def application do
    if dep?() do
      [
        mod: {Hologram.Application, []},
        extra_applications: [:logger]
      ]
    else
      [
        extra_applications: [:logger]
      ]
    end
  end

  def cli do
    [
      preferred_envs: [
        "holo.check.consistency_tests": :test,
        t: :test,
        "test.js": :test
      ]
    ]
  end

  def deps do
    [
      {:bandit, "~> 1.5", only: :test},
      {:beam_file, "0.6.4"},
      {:benchee, "~> 1.0", only: :dev, runtime: false},
      {:benchee_markdown, "~> 0.3", only: :dev, runtime: false},
      {:credo, "~> 1.0", only: [:dev, :test], runtime: false},
      {:decimal, "~> 3.0"},
      {:dialyxir, "~> 1.0", only: [:dev, :test], runtime: false},
      {:doctor, "~> 0.21", only: [:dev, :test], runtime: false},
      {:ecto, "~> 3.0", only: :test, runtime: false},
      {:ecto_sql, "~> 3.0", only: :test, runtime: false},
      {:ex_check, "~> 0.15", only: [:dev, :test], runtime: false},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false},
      {:file_system, "~> 1.0"},
      {:gproc, "~> 1.0"},
      {:html_entities, "~> 0.5"},
      {:interceptor, "~> 0.5"},
      {:jason, "~> 1.3"},
      {:lazy_html, "~> 0.1.14"},
      {:mix_audit, "~> 2.0", only: [:dev, :test], runtime: false},
      {:mox, "~> 1.0", only: :test},
      {:phoenix, "~> 1.7"},
      {:phoenix_pubsub, "~> 2.0"},
      {:plug_crypto, "~> 2.0"},
      {:postgrex, "~> 0.23 and >= 0.23.1"},
      {:proper, "~> 1.5", only: :test, runtime: false},
      {:recode, "~> 0.7", only: :dev, runtime: false},
      {:sobelow, "~> 0.12", only: [:dev, :test], runtime: false},
      {:telemetry, "~> 1.0"},
      {:uuid, "~> 1.0"},
      {:wallaby, "~> 0.30", only: [:dev, :test], runtime: false},
      {:websock_adapter, "~> 0.5"}
    ]
  end

  def elixirc_paths(:dev), do: ["benchmarks/elixir/support", "lib"]
  def elixirc_paths(:test), do: ["lib", "test/elixir/fixtures", "test/elixir/support"]
  def elixirc_paths(_env), do: ["lib"]

  def package do
    [
      # Never "priv": Mix links a dep's build priv dir to the dep's own priv dir when it has one,
      # and the compiler keeps each build env's bundles and compile state in its build priv dir
      # (see Hologram.Reflection.bundles_dir/0), so every env would share them again.
      files: [
        "assets/js",
        "config",
        "lib",
        ".formatter.exs",
        "LICENSE",
        "llms.txt",
        "llms-full.txt",
        "mix.exs",
        "README.md",
        "usage-rules.md"
      ],
      licenses: ["Apache-2.0"],
      links: %{
        "Website" => "https://hologram.page",
        "Forum" => "https://elixirforum.com/hologram",
        "Discord" => "https://discord.gg/huJWNuqt8J",
        "Slack" => "https://elixir-lang.slack.com/channels/hologram",
        "Newsletter" => "https://hologram.page/newsletter",
        "Courses" => "https://hologram.page/courses",
        "UI" => "https://hologram.page/ui",
        "GitHub" => "https://github.com/bartblast/hologram",
        "Sponsor" => "https://github.com/sponsors/bartblast"
      },
      maintainers: ["Bart Blast"]
    ]
  end

  # Ecto is a test-only dep, and the test env compiles a real repo (Hologram.Test.EctoRepo).
  def plt_add_apps(:test), do: [:ecto, :ecto_sql | plt_add_apps(:dev)]
  def plt_add_apps(_env), do: [:ex_unit, :iex, :inets, :mix, :public_key, :ssl, :wallaby]

  def project do
    [
      aliases: aliases(),
      app: :hologram,
      deps: deps(),
      description:
        "Full stack isomorphic Elixir web framework that can be used on top of Phoenix.",
      dialyzer: [
        plt_add_apps: plt_add_apps(Mix.env()),
        # Never in "priv": Mix links the build priv dir to the project's priv dir when it has one,
        # and only the CI job that holds the PLTs would have it, so the build caches of the CI jobs
        # would differ.
        plt_core_path: Path.join(["plts", "core.plt"]),
        plt_local_path: Path.join(["plts", "project.plt"])
      ],
      docs: [
        authors: ["Bart Blast"],
        groups_for_modules: [
          Main: [
            Hologram,
            Hologram.Component,
            Hologram.Component.Action,
            Hologram.Component.Command,
            Hologram.Page,
            Hologram.Server,
            Hologram.Template,
            Hologram.Template.TrustedHTML
          ],
          Plug: [Hologram.Router, Hologram.Router.Helpers],
          UI: [Hologram.UI.Link, Hologram.UI.Runtime],
          Errors: [
            Hologram.AssetNotFoundError,
            Hologram.CompileError,
            Hologram.JSError,
            Hologram.ParamError,
            Hologram.TemplateSyntaxError
          ]
        ],
        source_ref: "v#{@version}"
      ],
      elixir: "~> 1.19",
      elixirc_options: [
        # These modules are used only in tests to test whether Hex.Solver's implementations
        # for Inspect and String.Chars protocols are excluded when building runtime and pages JavaScript files.
        no_warn_undefined: [
          Inspect.Hex.Solver.PackageRange,
          String.Chars.Hex.Solver.PackageRange
        ],
        warnings_as_errors: true
      ],
      elixirc_paths: elixirc_paths(Mix.env()),
      homepage_url: "https://hologram.page/",
      package: package(),
      start_permanent: Mix.env() == :prod,
      source_url: "https://github.com/bartblast/hologram",
      test_paths: ["test/elixir"],
      version: @version
    ]
  end

  # Copied from Hologram.Commons.SystemUtils
  # Executes the given command cross-platform.
  # Accepts either a bare command name (resolved via PATH) or an executable file path.
  # On Windows, .cmd/.bat wrappers must be executed via "cmd /c".
  # sobelow_skip ["CI.System"]
  # credo:disable-for-lines:11 Credo.Check.Design.DuplicatedCode
  defp cmd_cross_platform(command_name_or_path, args, opts) do
    windows? = match?({:win32, _name}, :os.type())

    resolved_command_path = resolve_command_path!(command_name_or_path, windows?)

    if windows? and String.match?(resolved_command_path, ~r/\.(cmd|bat)$/i) do
      System.cmd("cmd", ["/c", resolved_command_path | args], opts)
    else
      System.cmd(resolved_command_path, args, opts)
    end
  end

  # Whether another project compiles Hologram as its dependency, so that Hologram's own repo doesn't
  # boot Hologram. Mix gives a dependency the lockfile of the project that depends on it, wherever
  # the dependency sits: in deps/, at a path dependency's path or in a custom deps path.
  defp dep? do
    lockfile_path = Path.expand(Mix.Project.config()[:lockfile], __DIR__)
    lockfile_path != Path.join(__DIR__, "mix.lock")
  end

  # Copied from Hologram.Commons.SystemUtils
  defp find_windows_wrapper(explicit_command_path) do
    @windows_exec_suffixes
    |> Enum.map(&(explicit_command_path <> &1))
    |> Enum.find(&File.exists?/1)
  end

  # Copied from Hologram.Commons.SystemUtils
  defp has_windows_exec_ext?(path) do
    ext =
      path
      |> Path.extname()
      |> String.downcase()

    ext in @windows_exec_suffixes
  end

  # Copied from Hologram.Commons.SystemUtils
  defp resolve_command_path!(command_name_or_path, windows?) do
    has_separator? = String.contains?(command_name_or_path, ["/", "\\"])

    if has_separator? do
      resolve_explicit_command_path!(command_name_or_path, windows?)
    else
      case System.find_executable(command_name_or_path) do
        nil ->
          raise RuntimeError,
            message: "executable not found in PATH: #{command_name_or_path}"

        resolved_command_path ->
          resolved_command_path
      end
    end
  end

  # Copied from Hologram.Commons.SystemUtils
  defp resolve_explicit_command_path!(explicit_command_path, true) do
    if has_windows_exec_ext?(explicit_command_path) and File.exists?(explicit_command_path) do
      explicit_command_path
    else
      resolve_windows_executable_path!(explicit_command_path)
    end
  end

  # Copied from Hologram.Commons.SystemUtils
  defp resolve_explicit_command_path!(explicit_command_path, false) do
    if File.exists?(explicit_command_path) do
      explicit_command_path
    else
      raise RuntimeError, message: "executable not found at #{explicit_command_path}"
    end
  end

  # Copied from Hologram.Commons.SystemUtils
  defp resolve_windows_executable_path!(explicit_command_path) do
    if resolved_path = find_windows_wrapper(explicit_command_path) do
      resolved_path
    else
      if File.exists?(explicit_command_path) do
        explicit_command_path
      else
        raise RuntimeError, message: "executable not found at #{explicit_command_path}"
      end
    end
  end

  defp test_js(args) do
    cmd =
      if Enum.empty?(args) do
        ["test"]
      else
        ["run", "test-file", "../#{hd(args)}"]
      end

    opts = [cd: "assets", into: IO.stream(:stdio, :line)]

    # Installs what the lockfile names without writing the lockfile back: an npm other than the
    # one that generated it writes it differently, and a test run must not dirty the tree.
    cmd_cross_platform("npm", ["install", "--no-save"], opts)

    {_exit_msg, exit_status} = cmd_cross_platform("npm", cmd, opts)

    if exit_status > 0 do
      Mix.raise("JavaScript tests failed!")
    end
  end
end
