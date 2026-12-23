defmodule Hologram.Conformance.OTP.ShellDocsMarkdownSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "shell_docs_markdown_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "shell_docs_markdown_SUITE"}, tmp_dir, [])
  end
end
