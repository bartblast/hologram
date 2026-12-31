defmodule Hologram.JSErrorTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.JSError

  describe "message/1" do
    test "puts the name in front of the message" do
      error = %JSError{message: "offline", name: "TypeError"}

      assert Exception.message(error) == "TypeError: offline"
    end

    test "is the message alone when there's no name" do
      assert Exception.message(%JSError{message: "offline"}) == "offline"
    end

    test "is the message alone when the name is empty" do
      assert Exception.message(%JSError{message: "offline", name: ""}) == "offline"
    end

    test "is the name alone when the message is empty" do
      assert Exception.message(%JSError{message: "", name: "TypeError"}) == "TypeError"
    end

    test "is empty when there's no name and the message is empty" do
      assert Exception.message(%JSError{message: ""}) == ""
    end
  end
end
