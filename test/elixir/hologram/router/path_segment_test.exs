defmodule Hologram.Router.PathSegmentTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Router.PathSegment

  describe "decode/1" do
    test "URL-encoded text" do
      assert decode("hello%20world") == "hello world"
      assert decode("..%2Fx") == "../x"
    end

    test "escaped dot segment" do
      assert decode("~.") == "."
      assert decode("~..") == ".."
    end

    test "dot segment escaped more than once" do
      assert decode("~~.") == "~."
      assert decode("~~~..") == "~~.."
    end

    test "escaped dot segment with a percent-encoded tilde" do
      assert decode("%7E..") == ".."
    end

    test "dot segment that isn't escaped" do
      assert decode(".") == "."
      assert decode("..") == ".."
    end

    test "text that only resembles an escaped dot segment" do
      assert decode("...") == "..."
      assert decode("~") == "~"
      assert decode("~a") == "~a"
      assert decode("~...") == "~..."
    end
  end

  describe "encode/1" do
    test "URL-encodes the text" do
      assert encode("hello world") == "hello%20world"
      assert encode("../x") == "..%2Fx"
    end

    test "dot segment" do
      assert encode(".") == "~."
      assert encode("..") == "~.."
    end

    test "dot segment given as an atom" do
      assert encode(:..) == "~.."
    end

    test "text of an escaped dot segment" do
      assert encode("~.") == "~~."
      assert encode("~~..") == "~~~.."
    end

    test "text that only resembles a dot segment" do
      assert encode("...") == "..."
      assert encode("~") == "~"
      assert encode("~a") == "~a"
      assert encode("~...") == "~..."
    end

    test "number" do
      assert encode(123) == "123"
      assert encode(1.5) == "1.5"
    end
  end

  test "decode/1 gives back the text encode/1 was given" do
    texts = [
      ".",
      "..",
      "~.",
      "~..",
      "~~.",
      "~~..",
      "...",
      "~",
      "~a",
      "~...",
      "../x",
      "%7E..",
      "hello world"
    ]

    for text <- texts do
      result =
        text
        |> encode()
        |> decode()

      assert result == text
    end
  end
end
