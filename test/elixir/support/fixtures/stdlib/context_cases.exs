# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.ContextCases do
  use ExUnit.Case, async: true, group: :my_group

  @moduletag level: :module
  @moduletag :from_module

  # The order lists the callbacks that ran, the last one first.
  setup_all do
    Process.put(:my_key, :setup_all)

    [from_setup_all: 1, order: [:setup_all]]
  end

  setup context do
    key_before = Process.get(:my_key)
    Process.put(:my_key, context.test)

    assert context.test_pid == self()

    %{key_before: key_before, order: [:setup | context.order]}
  end

  setup :named_setup

  setup do
    :ok
  end

  setup do
    [setup_draw: :rand.uniform(1_000_000)]
  end

  setup context do
    case context[:setup_result] do
      :raise -> raise ArgumentError, "my message"
      :throw_skip -> throw({:skip, :my_reason})
      nil -> :ok
    end
  end

  @tag level: :test
  @tag :from_test
  test "gets the tags of its module and its own", context do
    assert %{level: :test, from_module: true, from_test: true} = context
  end

  test "gets what the runner and the callbacks add", context do
    assert context.test == :"test gets what the runner and the callbacks add"
    assert context.module == __MODULE__
    assert context.async
    assert context.test_group == :my_group
    assert context.describe == nil
    assert context.test_pid == self()

    assert context.level == :module
    assert context.from_setup_all == 1
    assert context.order == [:named_setup, :setup, :setup_all]
    refute Map.has_key?(context, :from_test)
  end

  test "has a process of its own", context do
    assert context.key_before == nil
    assert Process.get(:my_key) == context.test
  end

  @tag :tmp_dir
  test "gets a folder for its files: here", context do
    assert context.tmp_dir ==
             "/$hologram/files/tmp/Hologram.Test.Fixtures.Stdlib.ContextCases/" <>
               "test-gets-a-folder-for-its-files--here"
  end

  # The numbers are drawn when the file is compiled, so on the server, with the seed ExUnit gives this
  # test for --seed 0.
  @seed {:erlang.phash2(__MODULE__), :erlang.phash2(:"test draws the server's numbers"), 0}
  @seed_state :rand.seed_s(:exsss, @seed)
  @first_draw :rand.uniform_s(1_000_000, @seed_state)
  @second_draw :rand.uniform_s(1_000_000, elem(@first_draw, 1))
  @expected_draws [elem(@first_draw, 0), elem(@second_draw, 0)]
  test "draws the server's numbers", context do
    # The first one is drawn in a setup.
    assert [context.setup_draw, :rand.uniform(1_000_000)] == @expected_draws
  end

  describe "block" do
    @describetag level: :describe
    @describetag :from_describe

    setup context do
      {:ok, order: [:describe_setup | context.order]}
    end

    test "gets the tags of its describe block", context do
      assert %{level: :describe, from_module: true, from_describe: true} = context
      assert context.describe == "block"
    end

    test "runs the callbacks of its module first", context do
      assert context.from_setup_all == 1
      assert context.order == [:describe_setup, :named_setup, :setup, :setup_all]
    end

    test "has a process of its own", context do
      assert context.key_before == nil
      assert Process.get(:my_key) == context.test
    end
  end

  test "after the block", context do
    assert context.level == :module
    assert context.order == [:named_setup, :setup, :setup_all]
    refute Map.has_key?(context, :from_describe)
  end

  @tag setup_result: :raise
  test "has a setup that raises" do
    flunk("the test ran")
  end

  @tag setup_result: :throw_skip
  test "has a setup that throws a skip" do
    flunk("the test ran")
  end

  defp named_setup(context), do: [order: [:named_setup | context.order]]
end

defmodule Hologram.Test.Fixtures.Stdlib.SecondContextCases do
  use ExUnit.Case, async: false, group: :my_group

  setup_all context do
    {:ok, from_second: context.module}
  end

  test "gets the context of its own module", context do
    assert context.from_second == __MODULE__
    refute context.async
    assert context.test_group == nil
    refute Map.has_key?(context, :from_setup_all)
    refute Map.has_key?(context, :from_module)
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.RaisingContextCases do
  use ExUnit.Case, async: true

  setup_all do
    raise ArgumentError, "my message"
  end

  test "doesn't run" do
    flunk("the test ran")
  end
end
