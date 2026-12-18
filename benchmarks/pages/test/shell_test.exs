defmodule HologramPagesBenchmark.ShellTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Shell

  describe "env/1" do
    test "unsets HOLOGRAM_ENV, which Hologram takes over MIX_ENV" do
      assert {"HOLOGRAM_ENV", nil} in Shell.env([{"MIX_ENV", "prod"}])
    end

    test "ends with the given additions" do
      env = Shell.env([{"MIX_ENV", "prod"}])

      assert List.last(env) == {"MIX_ENV", "prod"}
    end
  end
end
