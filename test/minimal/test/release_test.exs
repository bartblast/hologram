defmodule HologramMinimalTests.ReleaseTest do
  # A real prod release, built once and booted with the release script, which is what sets the env
  # a deployed app runs in. A cold build compiles the deps for prod and downloads esbuild.
  use ExUnit.Case, async: false

  @moduletag timeout: 1_200_000

  @release_path Path.expand("../tmp/release", __DIR__)
  @release_script Path.join(@release_path, "bin/hologram_minimal_tests")

  # Logs share stdout with what the eval prints, so the env goes on a line of its own.
  @marker "HOLOGRAM_RELEASE_TEST_ENV="

  @eval_code """
  {:ok, _apps} = Application.ensure_all_started(:hologram_minimal_tests)
  IO.puts("\\n#{@marker}" <> Atom.to_string(Hologram.env()))
  """

  setup_all do
    # HOLOGRAM_START comes from the test helper's Hologram.Test.setup/0, and neither var belongs
    # in a prod build.
    {output, status} =
      System.cmd("mix", ["release", "--overwrite", "--path", @release_path],
        cd: Path.expand("..", __DIR__),
        env: [{"MIX_ENV", "prod"}, {"HOLOGRAM_ENV", nil}, {"HOLOGRAM_START", nil}],
        stderr_to_stdout: true
      )

    assert status == 0, output

    :ok
  end

  defp boot_and_read_env(env) do
    base_env = [
      {"HOLOGRAM_ENV", nil},
      {"HOLOGRAM_START", nil},
      {"SECRET_KEY_BASE", String.duplicate("a", 64)}
    ]

    {output, status} =
      System.cmd(@release_script, ["eval", @eval_code],
        env: base_env ++ env,
        stderr_to_stdout: true
      )

    assert status == 0, output

    [env_name] =
      for line <- String.split(output, "\n"),
          String.starts_with?(line, @marker),
          do: String.replace_prefix(line, @marker, "")

    env_name
  end

  test "reports the env it was built in when neither MIX_ENV nor HOLOGRAM_ENV is set" do
    assert boot_and_read_env([{"MIX_ENV", nil}]) == "prod"
  end

  test "ignores MIX_ENV" do
    assert boot_and_read_env([{"MIX_ENV", "dev"}]) == "prod"
  end
end
