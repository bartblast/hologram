defmodule Hologram.Compiler.UnicodeRunsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeRuns

  # test/javascript/erts/unicode/runs_test.mjs reads most of these literals. When one changes, change
  # it there too.
  describe "literal/1" do
    test "no runs" do
      assert literal([]) == ~s'{k:[],r:""}'
    end

    test "a run of one character" do
      assert literal([{0x41, 0x41, "Lu"}]) == ~s'{k:["Lu"],r:"b3aa"}'
    end

    test "a run of many characters" do
      assert literal([{0x41, 0x5A, "Lu"}]) == ~s'{k:["Lu"],r:"b3za"}'
    end

    test "a run that starts at 0" do
      assert literal([{0, 0x1F, "Cc"}]) == ~s'{k:["Cc"],r:"aFa"}'
    end

    test "counts each gap from the last character of the previous run" do
      runs = [{10, 19, "a"}, {20, 20, "b"}, {60, 61, "c"}]

      assert literal(runs) == ~s'{k:["a","b","c"],r:"kbOjababc"}'
    end

    test "gaps and lengths above 51" do
      runs = [{100, 199, "a"}, {300, 871, "b"}]

      assert literal(runs) == ~s'{k:["a","b"],r:"e8e9e7Z9ab"}'
    end

    test "keeps equal texts once, in the order they first appear" do
      runs = [{10, 19, "b"}, {20, 20, "a"}, {60, 61, "b"}, {0x10FFFE, 0x10FFFF, "c"}]

      assert literal(runs) == ~s'{k:["b","a","c"],r:"kbOf36277jabbabac"}'
    end

    test "text indexes above 51" do
      runs = Enum.map(0..52, &{&1, &1, "t#{&1}"})

      assert literal(runs) =~ ~r/abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZa0"}$/
    end

    test "merges runs next to each other with equal texts" do
      runs = [{1, 2, "a"}, {3, 3, "a"}, {4, 6, "a"}, {7, 7, "b"}]

      assert literal(runs) == ~s'{k:["a","b"],r:"bbfaab"}'
    end

    test "doesn't merge runs with equal texts and a gap between them" do
      assert literal([{1, 2, "a"}, {4, 5, "a"}]) == ~s'{k:["a"],r:"bcbbaa"}'
    end

    test "merges characters mapped by the same distance" do
      runs = Enum.map(0x41..0x5A, &{&1, &1, relative([&1 + 32], &1)})

      assert literal(runs) == ~s'{k:["@32"],r:"b3za"}'
    end
  end

  describe "numbers/1" do
    test "no integers" do
      assert numbers([]) == ""
    end

    test "integers below 52" do
      assert numbers([0, 25, 26, 51]) == "azAZ"
    end

    test "integers from 52 up" do
      assert numbers([52, 61, 62, 571, 572, 0x10FFFF]) == "a0a9b0Z9a00f36339"
    end
  end

  describe "relative/2" do
    test "no code points" do
      assert relative([], 0x41) == ""
    end

    test "code points after, before and equal to the given one" do
      assert relative([0x61, 0x40, 0x41], 0x41) == "@32,@-1,@0"
    end
  end
end
