defmodule Hologram.Test.ConsistencyTestsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.ConsistencyTests

  @elixir_file "test/elixir/hologram/ex_js_consistency/erlang/zlib_test.exs"

  @js_file "test/javascript/erlang/zlib_test.mjs"

  defp elixir_test(describe, name, opts \\ []) do
    %{
      describe: describe,
      file: @elixir_file,
      line: opts[:line] || 10,
      name: name,
      tags: opts[:tags] || %{}
    }
  end

  defp js_file(tests, opts \\ []) do
    %{
      describes: opts[:describes] || [5],
      marks: opts[:marks] || [],
      path: opts[:path] || @js_file,
      tests: tests
    }
  end

  defp js_mark(line, statement, reason \\ "a private function of the port.") do
    %{line: line, reason: reason, statement: statement}
  end

  defp js_test(titles, lines \\ [20]) do
    %{lines: lines, titles: titles}
  end

  describe "elixir_path/1" do
    test "Erlang module" do
      assert elixir_path("erlang/zlib") == @elixir_file
    end

    test "client internals" do
      assert elixir_path("interpreter/inspect") ==
               "test/elixir/hologram/ex_js_consistency/interpreter/inspect_test.exs"
    end
  end

  describe "js_path/1" do
    test "Erlang module" do
      assert js_path("erlang/zlib") == @js_file
    end

    test "Elixir module" do
      assert js_path("elixir/string/unicode") ==
               "test/javascript/elixir/string/unicode_test.mjs"
    end

    test "client internals" do
      assert js_path("interpreter/inspect") ==
               "test/javascript/ex_js_consistency/interpreter/inspect_test.mjs"
    end
  end

  describe "pair/1" do
    test "both files of an Erlang module" do
      assert pair(@elixir_file) == "erlang/zlib"
      assert pair(@js_file) == "erlang/zlib"
    end

    test "both files of an Elixir module" do
      assert pair("test/elixir/hologram/ex_js_consistency/elixir/string/unicode_test.exs") ==
               "elixir/string/unicode"

      assert pair("test/javascript/elixir/string/unicode_test.mjs") == "elixir/string/unicode"
    end

    test "both files of client internals" do
      assert pair("test/elixir/hologram/ex_js_consistency/type_test.exs") == "type"
      assert pair("test/javascript/ex_js_consistency/type_test.mjs") == "type"
    end

    test "JavaScript file in a refused folder" do
      assert pair("test/javascript/ex_js_consistency/erlang/zlib_test.mjs") == nil
      assert pair("test/javascript/ex_js_consistency/elixir/io_test.mjs") == nil
    end

    test "JavaScript file outside the folders of consistency tests" do
      assert_raise MatchError, fn -> pair("test/javascript/type_test.mjs") end
    end
  end

  describe "problems/2, twins" do
    test "pair" do
      elixir_tests = [elixir_test("close/1", "open stream")]
      js_files = [js_file([js_test(["Erlang_Zlib", "close/1", "open stream"])])]

      assert problems(elixir_tests, js_files) == []
    end

    test "nested describes against a flat name" do
      elixir_tests = [elixir_test("close/1", "open stream, after inflate")]
      js_files = [js_file([js_test(["Erlang_Zlib", "close/1", "open stream", "after inflate"])])]

      assert problems(elixir_tests, js_files) == []
    end

    test "names without a describe" do
      elixir_tests = [elixir_test(nil, "open stream")]
      js_files = [js_file([js_test(["Erlang_Zlib", "open stream"])])]

      assert problems(elixir_tests, js_files) == []
    end

    test "missing JavaScript twin" do
      elixir_tests = [
        elixir_test("close/1", "open stream"),
        elixir_test("close/1", "closed stream", line: 14)
      ]

      js_files = [js_file([js_test(["Erlang_Zlib", "close/1", "open stream"])])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @elixir_file,
                 line: 14,
                 message: "the test has no twin in #{@js_file} and no mark",
                 name: "close/1, closed stream"
               }
             ]
    end

    test "missing Elixir twin" do
      elixir_tests = [elixir_test("close/1", "open stream")]

      js_files = [
        js_file([
          js_test(["Erlang_Zlib", "close/1", "open stream"]),
          js_test(["Erlang_Zlib", "close/1", "closed stream"], [30, 28])
        ])
      ]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 30,
                 message: "the test has no twin in #{@elixir_file} and no mark",
                 name: "close/1, closed stream"
               }
             ]
    end

    test "missing JavaScript file" do
      elixir_tests = [
        elixir_test("close/1", "open stream"),
        elixir_test("close/1", "closed stream", line: 14)
      ]

      assert [
               %{file: @elixir_file, line: 10, name: "close/1, open stream"},
               %{file: @elixir_file, line: 14, name: "close/1, closed stream"}
             ] = problems(elixir_tests, [])
    end

    test "missing Elixir file" do
      js_files = [
        js_file([
          js_test(["Erlang_Zlib", "close/1", "closed stream"], [30]),
          js_test(["Erlang_Zlib", "close/1", "open stream"])
        ])
      ]

      assert [
               %{file: @js_file, line: 20, name: "close/1, open stream"},
               %{file: @js_file, line: 30, name: "close/1, closed stream"}
             ] = problems([], js_files)
    end

    test "same name in the file of another pair" do
      elixir_tests = [elixir_test("close/1", "open stream", line: 90)]
      other_path = "test/javascript/erlang/file_test.mjs"

      js_files = [
        js_file([js_test(["Erlang_File", "close/1", "open stream"])], path: other_path)
      ]

      assert [%{file: @elixir_file}, %{file: ^other_path}] = problems(elixir_tests, js_files)
    end
  end

  describe "problems/2, JavaScript marks" do
    test "marked tests without a twin" do
      js_files = [
        js_file(
          [
            js_test(["Erlang_Zlib", "_inflate/2", "first"], [20, 18, 5]),
            js_test(["Erlang_Zlib", "_inflate/2", "second"], [24, 18, 5])
          ],
          marks: [js_mark(17, 18..28)]
        )
      ]

      assert problems([], js_files) == []
    end

    test "test declared by a helper called from the marked statement" do
      js_files = [
        js_file([js_test(["Erlang_Zlib", "first"], [3, 20, 5])], marks: [js_mark(19, 20..20)])
      ]

      assert problems([], js_files) == []
    end

    test "test outside the marked statement" do
      js_files = [
        js_file(
          [
            js_test(["Erlang_Zlib", "first"], [20, 5]),
            js_test(["Erlang_Zlib", "second"], [24, 5])
          ],
          marks: [js_mark(19, 20..22)]
        )
      ]

      assert [%{file: @js_file, line: 24, name: "second"}] = problems([], js_files)
    end

    test "marked test with a twin" do
      elixir_tests = [elixir_test("close/1", "open stream")]

      js_files = [
        js_file([js_test(["Erlang_Zlib", "close/1", "open stream"])],
          marks: [js_mark(19, 20..22)]
        )
      ]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 20,
                 message: "the test is marked, but has a twin in #{@elixir_file}",
                 name: "close/1, open stream"
               }
             ]
    end

    test "mark without a reason" do
      for reason <- [nil, "", " "] do
        js_files = [
          js_file([js_test(["Erlang_Zlib", "first"])], marks: [js_mark(19, 20..22, reason)])
        ]

        assert problems([], js_files) == [
                 %{
                   file: @js_file,
                   line: 19,
                   message: "the Client-only mark has no reason",
                   name: nil
                 }
               ]
      end
    end

    test "mark that covers no test" do
      elixir_tests = [elixir_test(nil, "first")]
      js_files = [js_file([js_test(["Erlang_Zlib", "first"])], marks: [js_mark(29, 30..32)])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 29,
                 message: "the Client-only mark covers no test",
                 name: nil
               }
             ]
    end

    test "mark that isn't directly above a statement" do
      elixir_tests = [elixir_test(nil, "first")]
      js_files = [js_file([js_test(["Erlang_Zlib", "first"])], marks: [js_mark(18, nil)])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 18,
                 message: "the Client-only mark isn't directly above a statement",
                 name: nil
               }
             ]
    end
  end

  describe "problems/2, Elixir marks" do
    test "marked test without a twin" do
      elixir_tests = [
        elixir_test("close/1", "open stream", tags: %{server_only: "the client has no ports"})
      ]

      assert problems(elixir_tests, []) == []
    end

    test "marked test with a twin" do
      elixir_tests = [
        elixir_test("close/1", "open stream", tags: %{server_only: "the client has no ports"})
      ]

      js_files = [js_file([js_test(["Erlang_Zlib", "close/1", "open stream"])])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @elixir_file,
                 line: 10,
                 message: "the test is marked, but has a twin in #{@js_file}",
                 name: "close/1, open stream"
               }
             ]
    end

    test "mark without a reason" do
      for reason <- [true, false, nil, "", " "] do
        elixir_tests = [elixir_test("close/1", "open stream", tags: %{server_only: reason})]

        assert problems(elixir_tests, []) == [
                 %{
                   file: @elixir_file,
                   line: 10,
                   message: "the server_only tag has no reason",
                   name: "close/1, open stream"
                 }
               ]
      end
    end
  end

  describe "problems/2, Elixir files" do
    test "name used twice in one file" do
      elixir_tests = [
        elixir_test("close/1", "open stream, twice"),
        elixir_test("close/1, open stream", "twice", line: 14)
      ]

      js_files = [js_file([js_test(["Erlang_Zlib", "close/1", "open stream, twice"])])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @elixir_file,
                 line: 14,
                 message: "the name is already used on line 10",
                 name: "close/1, open stream, twice"
               }
             ]
    end
  end

  describe "problems/2, JavaScript files" do
    test "no top-level describe, with a test" do
      elixir_tests = [elixir_test(nil, "first")]
      js_files = [js_file([js_test(["first"])], describes: [])]

      assert [
               %{line: 1, message: "the file has no top-level describe"},
               %{line: 20, message: "the test is outside the top-level describe", name: "first"}
             ] = problems(elixir_tests, js_files)
    end

    test "name used twice in one file" do
      elixir_tests = [elixir_test("close/1", "open stream")]

      js_files = [
        js_file([
          js_test(["Erlang_Zlib", "close/1, open stream"], [30]),
          js_test(["Erlang_Zlib", "close/1", "open stream"], [20])
        ])
      ]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 30,
                 message: "the name is already used on line 20",
                 name: "close/1, open stream"
               }
             ]
    end

    test "file in a refused folder" do
      path = "test/javascript/ex_js_consistency/erlang/zlib_test.mjs"
      elixir_tests = [elixir_test("close/1", "open stream")]
      tests = [js_test(["Erlang_Zlib", "close/1", "open stream"])]

      assert problems(elixir_tests, [js_file(tests), js_file(tests, path: path)]) == [
               %{
                 file: path,
                 line: 1,
                 message:
                   "the tests of Erlang and Elixir modules go to test/javascript/erlang and test/javascript/elixir",
                 name: nil
               }
             ]
    end

    test "two top-level describes" do
      elixir_tests = [elixir_test(nil, "first"), elixir_test(nil, "second")]

      js_files = [
        js_file(
          [js_test(["Erlang_Zlib", "first"]), js_test(["Erlang_Zlib 2", "second"], [30])],
          describes: [5, 28]
        )
      ]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 28,
                 message: "the file has more than one top-level describe",
                 name: nil
               }
             ]
    end

    test "no top-level describe" do
      assert problems([], [js_file([], describes: [])]) == [
               %{
                 file: @js_file,
                 line: 1,
                 message: "the file has no top-level describe",
                 name: nil
               }
             ]
    end

    test "test outside the top-level describe" do
      elixir_tests = [elixir_test(nil, "first"), elixir_test(nil, "second")]
      js_files = [js_file([js_test(["Erlang_Zlib", "first"]), js_test(["second"], [30])])]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 30,
                 message: "the test is outside the top-level describe",
                 name: "second"
               }
             ]
    end
  end
end
