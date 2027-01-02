# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.ParameterizedCases do
  use ExUnit.Case,
    async: true,
    parameterize: [
      %{async: :parameter, level: :parameter, set: :first},
      %{async: :parameter, level: :parameter, set: :second}
    ]

  @moduletag level: :module

  setup_all context do
    # The persistent terms are the only state here that outlives a scope or a test.
    count = :persistent_term.get({__MODULE__, context.set}, 0) + 1
    :persistent_term.put({__MODULE__, context.set}, count)

    [in_setup_all: Map.take(context, [:async, :level, :set])]
  end

  setup context do
    [set_in_setup: context.set]
  end

  test "gets the parameters in each callback", context do
    assert context.set in [:first, :second]
    assert context.in_setup_all.set == context.set
    assert context.set_in_setup == context.set
  end

  test "has the parameters win over the module's tags in setup_all only", context do
    assert context.in_setup_all.level == :parameter

    # The tags of each test include the module's, and win over the parameters.
    assert context.level == :module
  end

  test "has what the runner adds win over the parameters", context do
    assert context.in_setup_all.async == true
    assert context.async == true
  end

  @tag level: :test
  test "has its own tags win over the parameters", context do
    assert context.level == :test
  end

  test "runs setup_all once per set", context do
    assert :persistent_term.get({__MODULE__, context.set}) == 1
  end

  test "fails with the second set", context do
    assert context.set == :first
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.RaisingParameterizedCases do
  use ExUnit.Case, async: true, parameterize: [%{set: :first}, %{set: :second}]

  setup_all context do
    if context.set == :first, do: raise(ArgumentError, "my message")

    :ok
  end

  test "runs with the second set", context do
    assert context.set == :second
  end
end
