defmodule Hologram.ExJsConsistency.Elixir.String.UnicodeTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/string/unicode_test.mjs
  Always update both together. The tests here call String.downcase/2 and String.upcase/2, since
  String.Unicode is a private module. Only the tests of a given list and of a wrong first arg call it
  directly.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Compares the message without the attempted clauses, which the JavaScript twin doesn't have.
  defp assert_no_clause(fun_name, fun) do
    error =
      try do
        :abc
        |> wrap_term()
        |> fun.()
      rescue
        error in FunctionClauseError ->
          {blamed_error, _stacktrace} = Exception.blame(:error, error, __STACKTRACE__)
          blamed_error
      end

    assert Exception.message(%{error | clauses: nil}) ==
             build_function_clause_error_msg(fun_name, [:abc, [], :default])
  end

  describe "downcase/3" do
    test "puts the reversed list in front of the result" do
      result = String.Unicode.downcase("AΣ", ["X", ?Y], :default)

      assert result == "YXaσ"
    end

    test "raises FunctionClauseError if the first arg is not a binary" do
      assert_no_clause("String.Unicode.downcase/3", &String.Unicode.downcase(&1, [], :default))
    end
  end

  describe "downcase/3, default mode" do
    test "ASCII string" do
      assert String.downcase("HoLoGrAm", :default) == "hologram"
    end

    test "Unicode string" do
      assert String.downcase("ŹRÓDŁO", :default) == "źródło"
    end

    test "dotted capital I" do
      assert String.downcase("İ", :default) == "i\u{307}"
    end

    test "capital sigma at the end of a word" do
      assert String.downcase("ΑΣ", :default) == "ασ"
    end

    test "capital sigmas in words" do
      assert String.downcase("ΌΣΟΣ ΣΑΣ Σ", :default) == "όσοσ σασ σ"
    end

    test "capital sigma before a dot and a letter" do
      assert String.downcase("ΑΣ.Β", :default) == "ασ.β"
    end

    test "letters added in Unicode 16 and 17" do
      assert String.downcase("\u{1C89}\u{A7CB}\u{A7CE}\u{A7DC}\u{10D50}\u{16EB8}", :default) ==
               "\u{1C8A}\u{264}\u{A7CF}\u{19B}\u{10D70}\u{16ED3}"
    end

    test "invalid bytes only" do
      assert String.downcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "invalid byte between text" do
      assert String.downcase(<<32, 65, 98, 0xC3, 0x89, 255, 67, 100, 32>>, :default) ==
               <<32, 97, 98, 0xC3, 0xA9, 255, 99, 100, 32>>
    end

    test "invalid 1-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xC3, 65, 66>>, :default) == <<0xC3, 65, 98>>
    end

    test "invalid 1-byte casing prefix swallows a lead byte" do
      assert String.downcase(<<0xC3, 0xC3, 0x89>>, :default) == <<0xC3, 0xC3, 0x89>>
    end

    test "invalid 2-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xE1, 0xB8, 65>>, :default) == <<0xE1, 0xB8, 65>>
    end

    test "invalid 3-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xF0, 0x90, 0x90, 65>>, :default) == <<0xF0, 0x90, 0x90, 65>>
    end

    test "invalid lead byte that isn't a casing prefix" do
      assert String.downcase(<<0xDC, 65>>, :default) == <<0xDC, 97>>
    end

    test "invalid casing prefix at the end" do
      assert String.downcase(<<65, 0xC3>>, :default) == <<97, 0xC3>>
    end

    test "invalid upcase-only casing prefix" do
      assert String.downcase(<<0xCA, 65, 66>>, :default) == <<0xCA, 97, 98>>
    end
  end

  describe "downcase/3, greek mode" do
    test "ASCII string" do
      assert String.downcase("HoLoGrAm", :greek) == "hologram"
    end

    test "capital sigma at the end of a word" do
      assert String.downcase("ΑΣ", :greek) == "ας"
    end

    test "capital sigmas in words" do
      assert String.downcase("ΌΣΟΣ ΣΑΣ Σ", :greek) == "όσος σας σ"
    end

    test "capital sigma before a dot and a letter" do
      assert String.downcase("ΑΣ.Β", :greek) == "ασ.β"
    end

    test "capital sigma before a dot" do
      assert String.downcase("ΑΣ.", :greek) == "ας."
    end

    test "capital sigma after a letter written in 4 bytes" do
      assert String.downcase("\u{10400}Σ", :greek) == "\u{10428}ς"
    end

    test "capital sigma next to an invalid byte" do
      assert String.downcase(<<0xCE, 0x91, 0xCE, 0xA3, 255, 0xCE, 0xA3>>, :greek) ==
               <<0xCE, 0xB1, 0xCF, 0x82, 255, 0xCF, 0x83>>
    end
  end

  describe "downcase/3, turkic mode" do
    test "ASCII string" do
      assert String.downcase("HoLoGrAm", :turkic) == "hologram"
    end

    test "capital I" do
      assert String.downcase("I", :turkic) == "ı"
    end

    test "dotted capital I" do
      assert String.downcase("İ", :turkic) == "i"
    end

    test "capital I with a combining dot" do
      assert String.downcase("I\u{307}", :turkic) == "i"
    end

    test "capital sigma at the end of a word" do
      assert String.downcase("ΑΣ", :turkic) == "ασ"
    end

    test "invalid byte between text" do
      assert String.downcase(<<73, 255, 73>>, :turkic) == <<0xC4, 0xB1, 255, 0xC4, 0xB1>>
    end
  end

  describe "upcase/3" do
    test "puts the reversed list in front of the result" do
      result = String.Unicode.upcase("ab", ["X", ?Y], :default)

      assert result == "YXAB"
    end

    test "raises FunctionClauseError if the first arg is not a binary" do
      assert_no_clause("String.Unicode.upcase/3", &String.Unicode.upcase(&1, [], :default))
    end
  end

  describe "upcase/3, default mode" do
    test "ASCII string" do
      assert String.upcase("HoLoGrAm", :default) == "HOLOGRAM"
    end

    test "Unicode string" do
      assert String.upcase("źródło", :default) == "ŹRÓDŁO"
    end

    test "letter with a longer uppercase" do
      assert String.upcase("ß", :default) == "SS"
    end

    test "sigmas" do
      assert String.upcase("σς", :default) == "ΣΣ"
    end

    test "letters added in Unicode 16 and 17" do
      assert String.upcase("\u{1C8A}\u{264}\u{A7CF}\u{19B}\u{10D70}\u{16ED3}", :default) ==
               "\u{1C89}\u{A7CB}\u{A7CE}\u{A7DC}\u{10D50}\u{16EB8}"
    end

    test "invalid bytes only" do
      assert String.upcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "invalid byte between text" do
      assert String.upcase(<<32, 65, 98, 0xC3, 0x89, 255, 67, 100, 32>>, :default) ==
               <<32, 65, 66, 0xC3, 0x89, 255, 67, 68, 32>>
    end

    test "invalid casing prefix swallows the next byte" do
      assert String.upcase(<<0xC3, 97, 98>>, :default) == <<0xC3, 97, 66>>
    end

    test "invalid upcase-only casing prefix swallows the next byte" do
      assert String.upcase(<<0xCA, 97, 98>>, :default) == <<0xCA, 97, 66>>
    end
  end

  describe "upcase/3, greek mode" do
    test "ASCII string" do
      assert String.upcase("HoLoGrAm", :greek) == "HOLOGRAM"
    end

    test "sigmas" do
      assert String.upcase("σς", :greek) == "ΣΣ"
    end
  end

  describe "upcase/3, turkic mode" do
    test "ASCII string" do
      assert String.upcase("HoLoGrAm", :turkic) == "HOLOGRAM"
    end

    test "small i" do
      assert String.upcase("i", :turkic) == "İ"
    end

    test "dotless small i" do
      assert String.upcase("ı", :turkic) == "I"
    end

    test "invalid byte between text" do
      assert String.upcase(<<105, 255, 105>>, :turkic) == <<0xC4, 0xB0, 255, 0xC4, 0xB0>>
    end
  end
end
