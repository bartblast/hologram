defmodule HologramPagesBenchmark.VerdictTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Verdict

  test "load_mean/1 averages one load's samples" do
    assert Verdict.load_mean([1.0, 2.0, 6.0]) == 3.0
  end

  describe "median/1" do
    test "takes the middle value of an odd count" do
      assert Verdict.median([5, 1, 3]) == 3.0
    end

    test "averages the two middle values of an even count" do
      assert Verdict.median([4, 1, 3, 2]) == 2.5
    end
  end

  test "percentile/2 interpolates between the two nearest ranks" do
    values = [10, 20, 30, 40, 50]

    assert Verdict.percentile(values, 25) == 20.0
    assert Verdict.percentile(values, 75) == 40.0
    assert Verdict.percentile([10, 20], 25) == 12.5
  end

  test "side_stats/2 gives the median and percentiles over both passes, and the passes' gap" do
    assert Verdict.side_stats([9.0, 10.0, 11.0], [11.0, 12.0, 13.0]) == %{
             gap: 2.0 / 11.0,
             median: 11.0,
             p25: 10.25,
             p75: 11.75
           }
  end

  describe "judge/2" do
    test "b isn't slower within the floor when both sides' gaps are smaller" do
      verdict = Verdict.judge({[10.0], [10.0]}, {[10.25], [10.25]})

      assert verdict.threshold == 0.03
      assert verdict.ratio == 1.025
      refute verdict.slower?
    end

    test "b is slower past the floor when both sides' gaps are smaller" do
      verdict = Verdict.judge({[10.0], [10.0]}, {[10.4], [10.4]})

      assert verdict.threshold == 0.03
      assert verdict.slower?
    end

    test "a's noise gap raises the threshold over the floor" do
      # a's passes' medians are 9.5 and 10.5, 1.0 apart, over its median of 10.0.
      verdict = Verdict.judge({[9.5], [10.5]}, {[10.8], [10.8]})

      assert verdict.threshold == 0.1
      refute verdict.slower?
    end

    test "b's noise gap raises the threshold over the floor" do
      # b's passes' medians are 10.0 and 12.0, 2.0 apart, over its median of 11.0.
      verdict = Verdict.judge({[10.0], [10.0]}, {[10.0], [12.0]})

      assert verdict.threshold == 2.0 / 11.0
      refute verdict.slower?
    end

    test "the larger gap decides" do
      verdict = Verdict.judge({[9.5], [10.5]}, {[11.0, 11.4], [11.6, 12.0]})

      assert verdict.a.gap == 0.1
      assert_in_delta verdict.b.gap, 0.6 / 11.5, 1.0e-12
      assert verdict.threshold == 0.1
      assert verdict.slower?
    end

    test "compares the medians of the per-load means, so an outlier load doesn't decide" do
      verdict =
        Verdict.judge(
          {[10.0, 10.0, 10.0], [10.0, 10.0, 10.0]},
          {[10.0, 10.0, 90.0], [10.0, 10.0, 10.0]}
        )

      assert verdict.b.median == 10.0
      refute verdict.slower?
    end

    test "a side at 0 has no ratio, and b above it is slower" do
      verdict = Verdict.judge({[0.0], [0.0]}, {[0.1], [0.1]})

      assert verdict.ratio == nil
      assert verdict.slower?
    end

    test "both sides at 0 pass" do
      verdict = Verdict.judge({[0.0], [0.0]}, {[0.0], [0.0]})

      assert verdict.a.gap == 0.0
      refute verdict.slower?
    end
  end
end
