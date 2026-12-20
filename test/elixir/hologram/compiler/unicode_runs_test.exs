defmodule Hologram.Compiler.UnicodeRunsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.UnicodeRuns

  describe "literal/1" do
    test "no runs" do
      assert literal([]) == ~s'{k:[],r:"",v:""}'
    end

    test "a run of one character" do
      assert literal([{0x41, 0x41, "Lu"}]) == ~s'{k:["Lu"],r:"1t",v:"0"}'
    end

    test "a run of many characters" do
      assert literal([{0x41, 0x5A, "Lu"}]) == ~s'{k:["Lu"],r:"1t.q",v:"0"}'
    end

    test "a run that starts at 0" do
      assert literal([{0, 0x1F, "Cc"}]) == ~s'{k:["Cc"],r:"0.w",v:"0"}'
    end

    test "counts each gap from the last character of the previous run" do
      runs = [{10, 19, "a"}, {20, 20, "b"}, {60, 61, "c"}]

      assert literal(runs) == ~s'{k:["a","b","c"],r:"a.a 1 14.2",v:"0 1 2"}'
    end

    test "keeps equal texts once, in the order they first appear" do
      runs = [{1, 1, "b"}, {3, 3, "a"}, {5, 5, "b"}]

      assert literal(runs) == ~s'{k:["b","a"],r:"1 2 2",v:"0 1 0"}'
    end

    test "writes the text indexes in base 36" do
      runs = Enum.map(0..36, &{&1, &1, "t#{&1}"})

      assert literal(runs) =~ ~r/ 9 a .* y z 10"}$/
    end

    test "merges runs next to each other with equal texts" do
      runs = [{1, 2, "a"}, {3, 3, "a"}, {4, 6, "a"}, {7, 7, "b"}]

      assert literal(runs) == ~s'{k:["a","b"],r:"1.6 1",v:"0 1"}'
    end

    test "doesn't merge runs with equal texts and a gap between them" do
      assert literal([{1, 2, "a"}, {4, 5, "a"}]) == ~s'{k:["a"],r:"1.2 2.2",v:"0 0"}'
    end

    test "merges characters mapped by the same distance" do
      runs = Enum.map(0x41..0x5A, &{&1, &1, relative([&1 + 32], &1)})

      assert literal(runs) == ~s'{k:["@32"],r:"1t.q",v:"0"}'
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
