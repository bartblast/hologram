# The check isn't compiled with the project, Credo loads it from the scripts dir.
Code.require_file("scripts/credo/pinned_binary_format.ex", File.cwd!())

defmodule Hologram.Credo.PinnedBinaryFormatTest do
  use Hologram.Test.BasicCase, async: true
  import Credo.Test.Case

  alias Hologram.Credo.PinnedBinaryFormat

  # Credo is a runtime: false dep, so nothing else starts it.
  setup_all do
    {:ok, _apps} = Application.ensure_all_started(:credo)
    :ok
  end

  defp check(expression) do
    """
    defmodule MyModule do
      def my_fun(term, opts) do
        #{expression}
      end
    end
    """
    |> to_source_file()
    |> run_check(PinnedBinaryFormat)
  end

  describe "reports" do
    test "a call without options" do
      issues = check(":erlang.term_to_binary(term)")

      assert_issue(issues, %{
        line_no: 3,
        message:
          "Pass `minor_version: 2` to :erlang.term_to_binary, so every Erlang version writes the same bytes.",
        trigger: ":erlang.term_to_binary"
      })
    end

    test "options without minor_version" do
      issues = check(":erlang.term_to_binary(term, [:deterministic, compressed: 6])")

      assert_issue(issues)
    end

    test "another minor_version" do
      issues = check(":erlang.term_to_binary(term, minor_version: 1)")

      assert_issue(issues)
    end

    test "options in a variable" do
      issues = check(":erlang.term_to_binary(term, opts)")

      assert_issue(issues)
    end

    test "a piped call without options" do
      issues = check("term |> :erlang.term_to_binary() |> byte_size()")

      assert_issue(issues)
    end

    test "minor_version: 2 in the term" do
      issues = check(":erlang.term_to_binary([minor_version: 2])")

      assert_issue(issues)
    end

    test "minor_version: 2 in a piped term" do
      issues = check("[minor_version: 2] |> :erlang.term_to_binary() |> byte_size()")

      assert_issue(issues)
    end

    test "a capture of the function" do
      issues = check("Enum.map(term, &:erlang.term_to_binary/1)")

      assert_issue(issues)
    end

    test "term_to_iovec" do
      issues = check(":erlang.term_to_iovec(term)")

      assert_issue(issues, %{trigger: ":erlang.term_to_iovec"})
    end

    test "term_to_iovec with minor_version: 2 in the term" do
      issues = check(":erlang.term_to_iovec([minor_version: 2])")

      assert_issue(issues, %{trigger: ":erlang.term_to_iovec"})
    end

    test "Phoenix.Token.sign" do
      issues = check("Phoenix.Token.sign(opts, \"salt\", term)")

      assert_issue(issues, %{
        line_no: 3,
        message:
          "Use `CryptographicUtils.sign_token/3` instead of Phoenix.Token.sign, which can't pin the binary format.",
        trigger: "Phoenix.Token.sign"
      })
    end

    test "Phoenix.Token.encrypt" do
      issues = check("Phoenix.Token.encrypt(opts, \"salt\", term)")

      assert_issue(issues, %{trigger: "Phoenix.Token.encrypt"})
    end

    test "Plug.Crypto.sign" do
      issues = check("Plug.Crypto.sign(opts, \"salt\", term)")

      assert_issue(issues, %{trigger: "Plug.Crypto.sign"})
    end

    test "Plug.Crypto.encrypt" do
      issues = check("Plug.Crypto.encrypt(opts, \"salt\", term)")

      assert_issue(issues, %{trigger: "Plug.Crypto.encrypt"})
    end
  end

  describe "doesn't report" do
    test "minor_version: 2 alone" do
      issues = check(":erlang.term_to_binary(term, minor_version: 2)")

      refute_issues(issues)
    end

    test "minor_version: 2 with other options" do
      issues = check(":erlang.term_to_binary(term, [:deterministic, minor_version: 2])")

      refute_issues(issues)
    end

    test "a piped call with minor_version: 2" do
      issues = check("term |> :erlang.term_to_binary(minor_version: 2) |> byte_size()")

      refute_issues(issues)
    end

    test "a capture of a call with minor_version: 2" do
      issues = check("Enum.map(term, &:erlang.term_to_binary(&1, minor_version: 2))")

      refute_issues(issues)
    end

    test "term_to_iovec with minor_version: 2" do
      issues = check(":erlang.term_to_iovec(term, minor_version: 2)")

      refute_issues(issues)
    end

    test "Phoenix.Token.verify" do
      issues = check("Phoenix.Token.verify(opts, \"salt\", term)")

      refute_issues(issues)
    end
  end
end
