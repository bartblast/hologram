defmodule HologramFeatureTests.FileErrorsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.FileErrorsPage
  alias HologramFeatureTests.FixedOptions.FixedFormatPage

  defp message(reason) do
    File.Error.message(%File.Error{action: "read file", path: "my_file.txt", reason: reason})
  end

  # The stacktrace locations in the formatter's own code. The module's name alone says nothing, since
  # the code that calls it names it too.
  defp has_formatter?(page_module) do
    page_module
    |> read_page_bundle()
    |> String.contains?(~s/"io_lib.erl"/)
  end

  describe "File.Error.message/1" do
    feature "POSIX reason", %{session: session} do
      session
      |> visit(FileErrorsPage)
      |> click(button("Missing file"))
      |> assert_text(css("#result"), message(:enoent))
      |> click(button("No permission"))
      |> assert_text(css("#result"), message(:eacces))
    end

    feature "unknown reason", %{session: session} do
      session
      |> visit(FileErrorsPage)
      |> click(button("Unknown reason"))
      |> assert_text(css("#result"), message(:my_reason))
    end
  end

  # The client's working directory is the one of the app's files.
  feature "expanding a relative path", %{session: session} do
    session
    |> visit(FileErrorsPage)
    |> click(button("Expand path"))
    |> assert_text(css("#result"), "/$hologram/files/my_dir/my_file.txt")
  end

  test "a page that can raise a file error has no formatter" do
    refute has_formatter?(FileErrorsPage)

    # A page that formats has the location, so the check above can't pass by looking for the wrong text.
    assert has_formatter?(FixedFormatPage)
  end
end
