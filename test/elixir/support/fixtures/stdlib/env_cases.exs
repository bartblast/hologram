# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.EnvCases do
  use ExUnit.Case, async: true

  setup_all do
    env = env()
    Application.put_env(:elixir, :ansi_enabled, false)

    [env_in_setup_all: env]
  end

  test "gets the env in setup_all", context do
    assert context.env_in_setup_all == {true, 300, 100}
  end

  test "gets the env setup_all left, and changes it" do
    assert env() == {false, 300, 100}

    Application.put_env(:ex_unit, :assert_receive_timeout, 1)
    Application.delete_env(:ex_unit, :refute_receive_timeout)
    Application.put_env(:ex_unit, :my_key, :my_value)
  end

  test "gets the env back after a test that changed it" do
    assert env() == {false, 300, 100}
    assert Application.fetch_env(:ex_unit, :my_key) == :error
  end

  defp env do
    {
      Application.get_env(:elixir, :ansi_enabled),
      Application.get_env(:ex_unit, :assert_receive_timeout),
      Application.get_env(:ex_unit, :refute_receive_timeout)
    }
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.SecondEnvCases do
  use ExUnit.Case, async: true

  test "doesn't get the env of the module before it" do
    assert Application.get_env(:elixir, :ansi_enabled)
  end
end
