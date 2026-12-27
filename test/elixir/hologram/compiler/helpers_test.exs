defmodule Hologram.Compiler.HelpersTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Helpers

  describe "alias_segments/1" do
    test "alias" do
      assert alias_segments(Aaa.Bbb) == [:Aaa, :Bbb]
    end

    test "string" do
      assert alias_segments("Aaa.Bbb") == [:Aaa, :Bbb]
    end
  end

  test "module/1" do
    assert module([:Hologram, :Compiler, :HelpersTest]) == Hologram.Compiler.HelpersTest
  end

  describe "split_nested_function_name/1" do
    test "anonymous function" do
      assert split_nested_function_name(:"-my_fun/3-fun-0-") == {"my_fun", 3}
    end

    test "comprehension" do
      assert split_nested_function_name(:"-my_fun/1-lc$^0/1-0-") == {"my_fun", 1}
    end

    test "function that isn't nested" do
      assert split_nested_function_name(:my_fun) == nil
      assert split_nested_function_name(:-) == nil
      assert split_nested_function_name(:"-my-fun") == nil
    end
  end
end
