defmodule Hologram.Test.LiteralMonitorTest do
  use Hologram.Test.BasicCase, async: true
  import ExUnit.CaptureIO
  import Hologram.Test.LiteralMonitor

  alias Hologram.Test.LiteralMonitor

  @cap 1_000

  @mb 1_048_576

  defp test_module(module), do: %ExUnit.TestModule{name: module}

  defp test_struct(module, name), do: %ExUnit.Test{module: module, name: name}

  describe "crossed_thresholds/3" do
    test "below the first threshold" do
      assert crossed_thresholds(499, @cap, []) == []
    end

    test "passes one threshold" do
      assert crossed_thresholds(500, @cap, []) == [50]
    end

    test "passes several thresholds at once" do
      assert crossed_thresholds(950, @cap, []) == [50, 75, 90]
    end

    test "leaves out the thresholds crossed before" do
      assert crossed_thresholds(800, @cap, [50]) == [75]
    end

    test "passes none again once all are crossed" do
      assert crossed_thresholds(1_000, @cap, [50, 75, 90]) == []
    end
  end

  describe "track/2 and running_list/1" do
    test "nothing runs at the start" do
      assert running_list(new_running()) == []
    end

    test "a started module runs its setup_all" do
      running = track(new_running(), {:module_started, test_module(MyModule)})

      assert running_list(running) == [MyModule]
    end

    test "a running test stands for its module" do
      running =
        new_running()
        |> track({:module_started, test_module(MyModule)})
        |> track({:test_started, test_struct(MyModule, :"test a")})

      assert running_list(running) == [{MyModule, :"test a"}]
    end

    test "a finished test leaves its module running" do
      running =
        new_running()
        |> track({:module_started, test_module(MyModule)})
        |> track({:test_started, test_struct(MyModule, :"test a")})
        |> track({:test_finished, test_struct(MyModule, :"test a")})

      assert running_list(running) == [MyModule]
    end

    test "a finished module stops running" do
      running =
        new_running()
        |> track({:module_started, test_module(MyModule)})
        |> track({:module_finished, test_module(MyModule)})

      assert running_list(running) == []
    end

    test "lists the running tests, then the modules with none running" do
      running =
        new_running()
        |> track({:module_started, test_module(ModuleB)})
        |> track({:module_started, test_module(ModuleA)})
        |> track({:module_started, test_module(ModuleC)})
        |> track({:test_started, test_struct(ModuleC, :"test c")})
        |> track({:test_started, test_struct(ModuleA, :"test a")})

      assert running_list(running) == [{ModuleA, :"test a"}, {ModuleC, :"test c"}, ModuleB]
    end

    test "ignores other events" do
      assert track(new_running(), {:suite_started, []}) == new_running()
    end
  end

  describe "format_warning/2" do
    @sample %{
      area: %{
        blocks_size: 500 * @mb,
        carriers_max_ever: 800 * @mb,
        carriers_size: 780 * @mb
      },
      cap: {:read, 1_024 * @mb},
      free_segments: 3,
      largest_terms: [{{MyModule, :graph}, 22 * @mb}, {:my_key, @mb}],
      loaded_modules: 8_700,
      persistent_term_count: 120,
      persistent_term_memory: 30 * @mb,
      running: [{MyModule, :"test a"}, OtherModule],
      super_carrier_used: 820 * @mb
    }

    test "with the super carrier's use" do
      # Joined with "\n", not a heredoc, whose line endings follow the checkout's, CRLF on Windows.
      expected =
        Enum.join(
          [
            "",
            "Literal area passed 75% of its cap: carriers peak 800.0 MB (now 780.0 MB), " <>
              "blocks 500.0 MB, cap 1024.0 MB",
            "  super carrier: used 820.0 MB, free segments 3",
            "  persistent terms: 120, 30.0 MB",
            "  outside live persistent terms: 470.0 MB " <>
              "(module literals and erased persistent terms not yet freed)",
            "  loaded modules: 8700",
            ~s(  running: MyModule :"test a", OtherModule),
            "  largest persistent terms:",
            "    22.0 MB {MyModule, :graph}",
            "    1.0 MB :my_key",
            ""
          ],
          "\n"
        )

      assert format_warning(75, @sample) == expected
    end

    test "without the super carrier's use or anything running" do
      sample = %{@sample | free_segments: nil, running: [], super_carrier_used: nil}

      assert format_warning(50, sample) =~ "\n  super carrier: unknown\n"
      assert format_warning(50, sample) =~ "\n  running: none\n"
    end

    test "with the cap assumed" do
      sample = %{@sample | cap: {:assumed, 1_024 * @mb}}

      assert format_warning(50, sample) =~
               "blocks 500.0 MB, cap 1024.0 MB (assumed, the VM reports no cap)\n"
    end

    test "with live persistent terms larger than the blocks" do
      sample = %{@sample | persistent_term_memory: 600 * @mb}

      assert format_warning(50, sample) =~ "\n  outside live persistent terms: 0.0 MB "
    end
  end

  describe "format_peak/2" do
    test "with the area read" do
      area = %{
        blocks_size: 300 * @mb,
        carriers_max_ever: 320 * @mb,
        carriers_size: 310 * @mb
      }

      assert format_peak({:ok, area}, {:read, 1_024 * @mb}) ==
               "\nLiteral area peak: 320.0 MB of 1024.0 MB, blocks now 300.0 MB\n"
    end

    test "with the cap assumed" do
      area = %{
        blocks_size: 300 * @mb,
        carriers_max_ever: 320 * @mb,
        carriers_size: 310 * @mb
      }

      assert format_peak({:ok, area}, {:assumed, 1_024 * @mb}) ==
               "\nLiteral area peak: 320.0 MB of 1024.0 MB (assumed, the VM reports no cap), " <>
                 "blocks now 300.0 MB\n"
    end

    test "without the area read" do
      assert format_peak(:error, {:read, 1_024 * @mb}) ==
               "\nLiteral area peak: unknown, of 1024.0 MB\n"
    end
  end

  describe "handle_cast/2" do
    test "warns with a finishing test still running" do
      test = test_struct(MyModule, :"test a")
      running = track(new_running(), {:test_started, test})
      state = %{cap: {:read, 1}, crossed: [], running: running}

      output =
        capture_io(:user, fn ->
          assert {:noreply, new_state} =
                   LiteralMonitor.handle_cast({:test_finished, test}, state)

          assert new_state.crossed == [50, 75, 90]
          assert new_state.running == new_running()
        end)

      assert output =~ "running: MyModule :\"test a\""
    end

    test "warns with a finishing module still running" do
      module = test_module(MyModule)
      running = track(new_running(), {:module_started, module})
      state = %{cap: {:read, 1}, crossed: [], running: running}

      output =
        capture_io(:user, fn ->
          assert {:noreply, new_state} =
                   LiteralMonitor.handle_cast({:module_finished, module}, state)

          assert new_state.crossed == [50, 75, 90]
          assert new_state.running == new_running()
        end)

      assert output =~ "running: MyModule\n"
    end
  end

  test "reads a carriers size no larger than the cap" do
    assert {:ok, %{carriers_size: carriers_size}} = LiteralMonitor.read_area()

    assert is_integer(carriers_size)
    assert carriers_size > 0
    assert {_source, cap} = LiteralMonitor.cap()
    assert carriers_size <= cap
  end
end
