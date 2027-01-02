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
      parse_error: opts[:parse_error],
      path: opts[:path] || @js_file,
      tests: tests
    }
  end

  defp js_mark(line, statement, reason \\ "a private function of the port.") do
    %{line: line, reason: reason, statement: statement}
  end

  defp write_file(tmp_dir, path, content) do
    full_path = Path.join(tmp_dir, path)

    full_path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(full_path, content)
  end

  defp read_elixir(tmp_dir, content) do
    write_file(tmp_dir, @elixir_file, content)
    read_elixir_tests([@elixir_file], tmp_dir)
  end

  defp read_js(tmp_dir, content) do
    write_file(tmp_dir, @js_file, content)
    [file] = read_js_files([@js_file], tmp_dir)

    file
  end

  defp js_test(titles, lines \\ [20]) do
    %{lines: lines, titles: titles}
  end

  describe "check/2" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      write_file(tmp_dir, ".tool-versions", "elixir 1.19.0-otp-28\nerlang 28.0\n")

      write_file(tmp_dir, @elixir_file, """
      defmodule Hologram.Test.ConsistencyTestsTest.Checked do
        use ExUnit.Case, async: true

        test "first", do: :ok
      end
      """)

      write_file(tmp_dir, @js_file, ~s|describe("Erlang_Zlib", () => it("first", () => {}));|)
    end

    test "no problems", %{tmp_dir: tmp_dir} do
      assert check([], tmp_dir) == {:ok, []}
    end

    test "only the files of the given pairs", %{tmp_dir: tmp_dir} do
      other_file = "test/javascript/erlang/file_test.mjs"
      write_file(tmp_dir, other_file, ~s|describe("Erlang_File", () => it("first", () => {}));|)

      assert check(["erlang/zlib"], tmp_dir) == {:ok, []}
      assert {:ok, [%{file: ^other_file}]} = check([], tmp_dir)
    end

    test "misnamed JavaScript file", %{tmp_dir: tmp_dir} do
      misnamed_file = "test/javascript/erlang/file_tests.mjs"
      write_file(tmp_dir, misnamed_file, "")

      assert {:ok, [%{file: ^misnamed_file, line: 1, message: message, name: nil}]} =
               check([], tmp_dir)

      assert message =~ "the file's name doesn't end in _test.mjs"

      assert check(["erlang/zlib"], tmp_dir) == {:ok, []}
    end

    test "pair that doesn't exist", %{tmp_dir: tmp_dir} do
      assert {:error, "no consistency tests found for erlang/missing," <> _rest} =
               check(["erlang/missing"], tmp_dir)
    end

    test "older version than the required one", %{tmp_dir: tmp_dir} do
      write_file(tmp_dir, ".tool-versions", "elixir 1.999.0-otp-28\nerlang 28.0\n")

      assert {:error, "the check needs at least Elixir 1.999 and OTP 28," <> _rest} =
               check([], tmp_dir)
    end

    test "files that can't be read on both sides", %{tmp_dir: tmp_dir} do
      write_file(tmp_dir, @elixir_file, "defmodule")
      write_file(tmp_dir, @js_file, ~s|import "./missing.mjs";|)

      assert {:error, message} = check([], tmp_dir)

      assert message =~ "#{@elixir_file} doesn't compile:"
      assert message =~ "instead of loading the JavaScript tests:"
    end
  end

  describe "check_versions/3" do
    @tool_versions "elixir 1.20.5-otp-29\nerlang 29.2\nnodejs 24.13.0"

    test "same versions" do
      assert check_versions(@tool_versions, "1.20.5", "29") == :ok
    end

    test "older patch version of Elixir" do
      assert check_versions(@tool_versions, "1.20.0", "29") == :ok
    end

    test "newer versions" do
      assert check_versions(@tool_versions, "1.21.0-rc.0", "30") == :ok
      assert check_versions(@tool_versions, "2.0.0", "29") == :ok
    end

    test "older minor version of Elixir" do
      assert check_versions(@tool_versions, "1.9.4", "29") ==
               {:error,
                "the check needs at least Elixir 1.20 and OTP 29, the versions in .tool-versions, but runs on Elixir 1.9.4 and OTP 29"}
    end

    test "older OTP version" do
      assert check_versions(@tool_versions, "1.20.5", "28") ==
               {:error,
                "the check needs at least Elixir 1.20 and OTP 29, the versions in .tool-versions, but runs on Elixir 1.20.5 and OTP 28"}
    end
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

  describe "find_files/2" do
    @describetag :tmp_dir

    @elixir_module_files [
      "test/elixir/hologram/ex_js_consistency/elixir/string/unicode_test.exs",
      "test/javascript/elixir/string/unicode_test.mjs"
    ]

    @elixir_only_file "test/elixir/hologram/ex_js_consistency/interpreter/calls_test.exs"

    @js_only_file "test/javascript/ex_js_consistency/interpreter/inspect_test.mjs"

    @refused_file "test/javascript/ex_js_consistency/erlang/zlib_test.mjs"

    @top_level_files [
      "test/elixir/hologram/ex_js_consistency/type_test.exs",
      "test/javascript/ex_js_consistency/type_test.mjs"
    ]

    setup %{tmp_dir: tmp_dir} do
      paths = [
        @elixir_file,
        @elixir_only_file,
        @js_file,
        @js_only_file,
        @refused_file,
        "test/elixir/hologram/ex_js_consistency/erlang/helper.exs",
        "test/javascript/erlang/helper.mjs",
        "test/javascript/interpreter_test.mjs"
        | @elixir_module_files ++ @top_level_files
      ]

      Enum.each(paths, &write_file(tmp_dir, &1, ""))
    end

    test "no files", %{tmp_dir: tmp_dir} do
      root_dir = Path.join(tmp_dir, "empty")

      assert find_files([], root_dir) ==
               {:error, "no consistency tests found in #{root_dir}"}
    end

    test "no pairs", %{tmp_dir: tmp_dir} do
      assert {:ok, {elixir_paths, js_paths}} = find_files([], tmp_dir)

      [elixir_module_elixir_file, elixir_module_js_file] = @elixir_module_files
      [top_level_elixir_file, top_level_js_file] = @top_level_files

      assert Enum.sort(elixir_paths) == [
               elixir_module_elixir_file,
               @elixir_file,
               @elixir_only_file,
               top_level_elixir_file
             ]

      assert Enum.sort(js_paths) == [
               elixir_module_js_file,
               @js_file,
               @refused_file,
               @js_only_file,
               top_level_js_file
             ]
    end

    test "pair with both files", %{tmp_dir: tmp_dir} do
      assert find_files(["erlang/zlib"], tmp_dir) == {:ok, {[@elixir_file], [@js_file]}}
    end

    test "pairs with one file each", %{tmp_dir: tmp_dir} do
      assert find_files(["interpreter/calls", "interpreter/inspect"], tmp_dir) ==
               {:ok, {[@elixir_only_file], [@js_only_file]}}
    end

    test "pair given twice", %{tmp_dir: tmp_dir} do
      assert find_files(["interpreter/calls", "interpreter/calls"], tmp_dir) ==
               {:ok, {[@elixir_only_file], []}}
    end

    test "pairs that don't exist, next to one that does", %{tmp_dir: tmp_dir} do
      assert find_files(["erlang/a", "erlang/zlib", "erlang/b"], tmp_dir) ==
               {:error,
                "no consistency tests found for erlang/a, erlang/b, a pair is named like erlang/zlib or interpreter/inspect"}
    end
  end

  describe "find_misnamed_js_files/1" do
    @describetag :tmp_dir

    test "no files", %{tmp_dir: tmp_dir} do
      assert find_misnamed_js_files(tmp_dir) == []
    end

    test "files with and without the right end of the name", %{tmp_dir: tmp_dir} do
      misnamed_files = [
        "test/javascript/elixir/string/unicode.mjs",
        "test/javascript/erlang/zlib_tests.mjs",
        "test/javascript/erlang/zlibtest.mjs",
        "test/javascript/ex_js_consistency/interpreter/calls-test.mjs"
      ]

      other_files = [
        @elixir_file,
        @js_file,
        "test/javascript/erlang/data.json",
        "test/javascript/interpreter.mjs",
        "test/javascript/support/helpers.mjs"
      ]

      Enum.each(misnamed_files ++ other_files, &write_file(tmp_dir, &1, ""))

      assert tmp_dir
             |> find_misnamed_js_files()
             |> Enum.sort() == misnamed_files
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

    test "file that doesn't parse" do
      elixir_tests = [elixir_test("close/1", "open stream")]
      parse_error = %{line: 7, message: "Parsing error: Unexpected token"}
      js_files = [js_file([], describes: [], parse_error: parse_error)]

      assert problems(elixir_tests, js_files) == [
               %{
                 file: @js_file,
                 line: 7,
                 message: "the file doesn't parse: Parsing error: Unexpected token",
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

  describe "read_elixir_tests/2" do
    @describetag :tmp_dir

    test "names, describes and lines, in files of any order", %{tmp_dir: tmp_dir} do
      other_file = "test/elixir/hologram/ex_js_consistency/type_test.exs"

      write_file(tmp_dir, other_file, """
      defmodule Hologram.Test.ConsistencyTestsTest.Names1 do
        use ExUnit.Case

        test "first", do: :ok
      end
      """)

      write_file(tmp_dir, @elixir_file, """
      defmodule Hologram.Test.ConsistencyTestsTest.Names2 do
        use Hologram.Test.BasicCase, async: true

        test "no describe" do
          assert true
        end

        describe "close/1" do
          test "open stream", %{stream: stream} do
            assert stream
          end
        end
      end
      """)

      tests = read_elixir_tests([@elixir_file, other_file], tmp_dir)

      assert [
               %{describe: nil, file: @elixir_file, line: 4, name: "no describe"},
               %{describe: "close/1", file: @elixir_file, line: 9, name: "open stream"},
               %{describe: nil, file: ^other_file, line: 4, name: "first"}
             ] = Enum.sort_by(tests, &{&1.file, &1.line})
    end

    test "tests declared in a loop", %{tmp_dir: tmp_dir} do
      tests =
        read_elixir(tmp_dir, ~S"""
        defmodule Hologram.Test.ConsistencyTestsTest.Loop do
          use Hologram.Test.BasicCase, async: true

          for name <- ["first", "second"] do
            test "#{name} stream" do
              assert unquote(name)
            end
          end
        end
        """)

      assert [%{name: "first stream"}, %{name: "second stream"}] = Enum.sort_by(tests, & &1.name)
    end

    test "tags", %{tmp_dir: tmp_dir} do
      tests =
        read_elixir(tmp_dir, """
        defmodule Hologram.Test.ConsistencyTestsTest.Tags do
          use Hologram.Test.BasicCase, async: true

          @moduletag server_only: "module"

          test "module", do: :ok

          @tag server_only: "test"
          test "test", do: :ok

          describe "close/1" do
            @describetag server_only: "describe"

            test "describe", do: :ok
          end
        end
        """)

      assert Map.new(tests, &{&1.name, &1.tags.server_only}) == %{
               "describe" => "describe",
               "module" => "module",
               "test" => "test"
             }
    end

    test "test without a tag", %{tmp_dir: tmp_dir} do
      assert [%{tags: tags}] =
               read_elixir(tmp_dir, """
               defmodule Hologram.Test.ConsistencyTestsTest.NoTag do
                 use Hologram.Test.BasicCase, async: true

                 test "first", do: :ok
               end
               """)

      refute Map.has_key?(tags, :server_only)
    end

    # Older versions refuse such a name.
    if Version.match?(System.version(), ">= 1.20.0") do
      test "name longer than ExUnit's limit", %{tmp_dir: tmp_dir} do
        name = String.duplicate("a", 300)

        assert [%{name: ^name}] =
                 read_elixir(tmp_dir, """
                 defmodule Hologram.Test.ConsistencyTestsTest.LongName do
                   use Hologram.Test.BasicCase, async: true

                   test "#{name}", do: :ok
                 end
                 """)
      end
    end

    test "doesn't compile the bodies of tests and setups", %{tmp_dir: tmp_dir} do
      assert [_first, _second] =
               read_elixir(tmp_dir, """
               defmodule Hologram.Test.ConsistencyTestsTest.Bodies do
                 use Hologram.Test.BasicCase, async: true

                 setup_all do
                   missing_function()
                 end

                 setup %{tmp_dir: tmp_dir} do
                   missing_function(tmp_dir)
                 end

                 setup :missing_function

                 test "first" do
                   missing_function()
                 end

                 test "second", %{tmp_dir: tmp_dir} do
                   missing_function(tmp_dir)
                 after
                   missing_function()
                 end
               end
               """)
    end

    test "leaves no module loaded", %{tmp_dir: tmp_dir} do
      read_elixir(tmp_dir, """
      defmodule Hologram.Test.ConsistencyTestsTest.Purged do
        use Hologram.Test.BasicCase, async: true

        test "first", do: :ok
      end
      """)

      refute :code.is_loaded(Hologram.Test.ConsistencyTestsTest.Purged)
    end

    test "file that doesn't parse", %{tmp_dir: tmp_dir} do
      assert_raise RuntimeError, ~r/zlib_test\.exs doesn't compile:.*zlib_test\.exs:2/s, fn ->
        read_elixir(tmp_dir, """
        defmodule Hologram.Test.ConsistencyTestsTest.Unparsed do
          test "first", do: )
        end
        """)
      end
    end

    test "file that throws", %{tmp_dir: tmp_dir} do
      assert_raise RuntimeError, ~r/zlib_test\.exs doesn't compile:.*:stop/s, fn ->
        read_elixir(tmp_dir, """
        defmodule Hologram.Test.ConsistencyTestsTest.Thrown do
          throw(:stop)
        end
        """)
      end
    end

    test "file that doesn't compile", %{tmp_dir: tmp_dir} do
      assert_raise RuntimeError, ~r/zlib_test\.exs doesn't compile:.*missing_variable/s, fn ->
        read_elixir(tmp_dir, """
        defmodule Hologram.Test.ConsistencyTestsTest.Uncompiled do
          use Hologram.Test.BasicCase, async: true

          test missing_variable, do: :ok
        end
        """)
      end
    end
  end

  describe "read_js_files/2" do
    @describetag :tmp_dir

    test "no files", %{tmp_dir: tmp_dir} do
      assert read_js_files([], tmp_dir) == []
    end

    test "titles and lines", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        function itCloses(name) {
          it(`closes ${name}`, () => {});
        }

        describe("Erlang_Zlib", () => {
          it("first", () => {
            throw new Error("must not run");
          });

          describe("close/1", () => {
            for (const name of ["a", "b"]) {
              it(name, () => {});
            }

            itCloses("stream");
            it.skip("skipped", () => {});
          });

          describe.skip("open/1", () => {
            it("in a skipped describe", () => {});
          });
        });
        """)

      assert file == %{
               describes: [5],
               marks: [],
               parse_error: nil,
               path: @js_file,
               tests: [
                 %{lines: [6, 5], titles: ["Erlang_Zlib", "first"]},
                 %{lines: [12, 10, 5], titles: ["Erlang_Zlib", "close/1", "a"]},
                 %{lines: [12, 10, 5], titles: ["Erlang_Zlib", "close/1", "b"]},
                 %{lines: [2, 15, 10, 5], titles: ["Erlang_Zlib", "close/1", "closes stream"]},
                 %{lines: [16, 10, 5], titles: ["Erlang_Zlib", "close/1", "skipped"]},
                 %{lines: [20, 19, 5], titles: ["Erlang_Zlib", "open/1", "in a skipped describe"]}
               ]
             }
    end

    test "only the lines of the test's own file", %{tmp_dir: tmp_dir} do
      write_file(tmp_dir, "test/javascript/erlang/helper.mjs", """
      export function itCloses() {
        it("closes", () => {});
      }
      """)

      file =
        read_js(tmp_dir, """
        import {itCloses} from "./helper.mjs";

        describe("Erlang_Zlib", () => {
          itCloses();
        });
        """)

      assert file.tests == [%{lines: [4, 3], titles: ["Erlang_Zlib", "closes"]}]
    end

    @tag :skip_on_windows
    test "a folder reached through a symlink", %{tmp_dir: tmp_dir} do
      real_dir = Path.join(tmp_dir, "real")
      link_dir = Path.join(tmp_dir, "link")

      File.mkdir_p!(real_dir)
      File.ln_s!(real_dir, link_dir)

      file = read_js(link_dir, ~s|describe("Erlang_Zlib", () => it("first", () => {}));|)

      assert %{describes: [1], path: @js_file, tests: [%{lines: [1, 1]}]} = file
    end

    test "top-level describes and a test outside them", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        describe("first", () => {});

        describe("second", () => {});

        it("outside", () => {});
        """)

      assert %{describes: [1, 3], tests: [%{lines: [5], titles: ["outside"]}]} = file
    end

    test "marks of each kind of statement", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        // Client-only: a helper.
        function itCloses() {
          it("closes", () => {});
        }

        describe("Erlang_Zlib", () => {
          // Client-only: a test.
          it("first", () => {
          });

          // Client-only: a describe.
          describe("close/1", () => {
            it("second", () => {});
          });

          // Client-only: a loop.
          for (const name of ["a", "b"]) {
            it(name, () => {});
          }

          // Client-only: a call.
          itCloses();
        });
        """)

      assert file.marks == [
               %{line: 1, reason: "a helper.", statement: 2..4},
               %{line: 7, reason: "a test.", statement: 8..9},
               %{line: 11, reason: "a describe.", statement: 12..14},
               %{line: 16, reason: "a loop.", statement: 17..19},
               %{line: 21, reason: "a call.", statement: 22..22}
             ]

      assert problems([], [file]) == []
    end

    test "reason and other lines of the mark's comment", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        describe("Erlang_Zlib", () => {
          // Client-only: a private function
          // of the port.
          it("multi-line reason", () => {});

          // A note.
          // Client-only: a private function.
          // eslint-disable-next-line no-undef
          it("other lines", () => {});

          // Client-only:
          // eslint-disable-next-line no-undef
          it("no reason", () => {});

          // Client-only test
          // of the port.
          it("no colon", () => {});

          // Client-only: first.
          // Client-only: second.
          it("two marks", () => {});
        });
        """)

      assert file.marks == [
               %{line: 2, reason: "a private function of the port.", statement: 4..4},
               %{line: 7, reason: "a private function.", statement: 9..9},
               %{line: 11, reason: "", statement: 13..13},
               %{line: 15, reason: nil, statement: 17..17},
               %{line: 19, reason: "first.", statement: 21..21},
               %{line: 20, reason: "second.", statement: 21..21}
             ]
    end

    test "marks that aren't directly above a statement", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        describe("Erlang_Zlib", () => {
          // Client-only: a blank line.

          it("first", () => {});

          it("second", () => {}); // Client-only: the end of a line.
          it("third", () => {});

          const names = [
            // Client-only: an array element.
            "fourth",
            // Client-only: an array element with a statement.
            () => { it("fifth", () => {}); },
          ];

          it(names[0], () => {});
          names[1]();

          if (names.length === 0) {
            it("sixth", () => {});
            // Client-only: the end of a block before an else.
          } else if (names.length === 2) {
            it("seventh", () => {});
          }

          // Client-only: the end of a block.
        });
        """)

      assert [
               %{line: 2, statement: nil},
               %{line: 6, statement: nil},
               %{line: 10, statement: nil},
               %{line: 12, statement: nil},
               %{line: 21, statement: nil},
               %{line: 26, statement: nil}
             ] = file.marks
    end

    test "file that doesn't parse next to one that does", %{tmp_dir: tmp_dir} do
      other_file = "test/javascript/erlang/file_test.mjs"

      write_file(tmp_dir, @js_file, """
      describe("Erlang_Zlib", () => {
        it("first", () => {);
      });
      """)

      write_file(tmp_dir, other_file, """
      describe("Erlang_File", () => {
        it("first", () => {});
      });
      """)

      assert [
               %{
                 describes: [],
                 marks: [],
                 parse_error: %{line: 2, message: "Parsing error: " <> _message},
                 path: @js_file,
                 tests: []
               },
               %{parse_error: nil, path: ^other_file, tests: [_test]}
             ] = read_js_files([@js_file, other_file], tmp_dir)
    end

    test "file that prints and leaves a timer behind", %{tmp_dir: tmp_dir} do
      file =
        read_js(tmp_dir, """
        console.log("printed");
        setInterval(() => {}, 1_000);

        describe("Erlang_Zlib", () => {
          it("first", () => {});
        });
        """)

      assert file.tests == [%{lines: [5, 4], titles: ["Erlang_Zlib", "first"]}]
    end

    test "file that exits", %{tmp_dir: tmp_dir} do
      assert_raise RuntimeError, ~r/mocha exited with status 0 .*printed/s, fn ->
        read_js(tmp_dir, """
        console.log("printed");
        process.exit(0);
        """)
      end
    end

    test "tests declared while another file is imported", %{tmp_dir: tmp_dir} do
      write_file(tmp_dir, "test/javascript/erlang/imported.mjs", """
      describe("Erlang_Zlib", () => it("first", () => {}));
      """)

      assert_raise RuntimeError, ~r/"Erlang_Zlib" in .*zlib_test\.mjs is declared while/, fn ->
        read_js(tmp_dir, ~s|import "./imported.mjs";|)
      end
    end

    test "file that doesn't load", %{tmp_dir: tmp_dir} do
      assert_raise RuntimeError, ~r/mocha exited with status 1 .*missing\.mjs/s, fn ->
        read_js(tmp_dir, ~s|import "./missing.mjs";|)
      end
    end
  end
end
