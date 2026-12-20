defmodule HologramPagesBenchmark.ShellTest do
  # Not async, since some tests change the environment.
  use ExUnit.Case, async: false

  alias HologramPagesBenchmark.Shell

  @asdf_vars ["ASDF_DATA_DIR", "ASDF_INSTALL_PATH"]

  # Sets the variables for the test, a nil one unset.
  defp put_env(vars) do
    previous = Map.new(vars, fn {name, _value} -> {name, System.get_env(name)} end)
    on_exit(fn -> System.put_env(previous) end)

    System.put_env(vars)
  end

  defp erlang_bin, do: Path.join(:code.root_dir(), "bin")

  describe "env/1" do
    test "keeps the driver's own Erlang on PATH without asdf" do
      path = "#{erlang_bin()}:/usr/bin"
      put_env([{"PATH", path} | Enum.map(@asdf_vars, &{&1, nil})])

      assert {"PATH", path} in Shell.env()
    end

    test "takes installs in asdf's default folder off PATH when its data folder isn't set" do
      data_dir = Path.expand("~/.asdf")

      put_env([
        {"ASDF_DATA_DIR", nil},
        {"ASDF_INSTALL_PATH", "#{data_dir}/installs/elixir/1.20"},
        {"PATH", "#{data_dir}/installs/elixir/1.20/bin:#{data_dir}/shims:/usr/bin"}
      ])

      assert {"PATH", "#{data_dir}/shims:/usr/bin"} in Shell.env()
    end

    test "takes the driver's own installs off PATH under asdf" do
      put_env([
        {"ASDF_DATA_DIR", "/asdf"},
        {"PATH", "#{erlang_bin()}:/asdf/installs/elixir/1.20/bin:/asdf/shims:/usr/bin"}
      ])

      assert {"PATH", "/asdf/shims:/usr/bin"} in Shell.env()
    end

    test "keeps folders on PATH whose names only start like those of the installs" do
      path = "/asdf/installs-tools/bin:/asdf/plugins2:/usr/bin"
      put_env([{"ASDF_DATA_DIR", "/asdf"}, {"PATH", path}])

      assert {"PATH", path} in Shell.env()
    end

    test "unsets the tool versions set for the driver's shell under asdf" do
      put_env([{"ASDF_DATA_DIR", "/asdf"}])
      env = Shell.env()

      for tool <- ["ELIXIR", "ERLANG", "NODEJS"] do
        assert {"ASDF_#{tool}_VERSION", nil} in env
      end
    end

    test "unsets HOLOGRAM_ENV, which Hologram takes over MIX_ENV" do
      assert {"HOLOGRAM_ENV", nil} in Shell.env([{"MIX_ENV", "prod"}])
    end

    test "unsets Mix's own paths, which would have both sides build into one folder" do
      env = Shell.env()

      for name <- ["MIX_BUILD_PATH", "MIX_BUILD_ROOT", "MIX_DEPS_PATH", "MIX_EXS"] do
        assert {name, nil} in env
      end
    end

    test "ends with the given additions" do
      env = Shell.env([{"MIX_ENV", "prod"}])

      assert List.last(env) == {"MIX_ENV", "prod"}
    end
  end

  describe "run!/5" do
    @tag :tmp_dir
    test "names the keeper perl, whatever folder Perl is in", %{tmp_dir: tmp_dir} do
      tools_dir = Path.join(tmp_dir, "my tools")
      File.mkdir_p!(tools_dir)

      "perl"
      |> System.find_executable()
      |> File.ln_s!(Path.join(tools_dir, "perl"))

      put_env([{"PATH", "#{tools_dir}:#{System.get_env("PATH")}"}])
      log = Path.join(tmp_dir, "run.log")

      # The command's parent is the keeper.
      assert Shell.run!("sh", ["-c", "ps -o command= -p $PPID"], tmp_dir, log) == :ok
      assert File.read!(log) =~ ~r/^perl -e # hologram_pages_keeper/m
    end
  end
end
