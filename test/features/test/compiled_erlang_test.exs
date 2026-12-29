defmodule HologramFeatureTests.CompiledErlangTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Commons.KernelUtils
  alias HologramFeatureTests.CompiledErlangPage

  feature "an Erlang module of the app runs in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run app module"))
    |> assert_text(css("#result"), "{18, [3, 6, 9]}")
  end

  feature "an OTP module without a hand-written port runs in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run OTP module"))
    |> assert_text(css("#result"), "[1, 2, 3]")
  end

  feature "Unicode functions compiled from bytecode give the server's results", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledErlangPage.unicode_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run Unicode"))
    |> assert_text(css("#result"), expected)
  end

  feature "Unicode functions give the server's results for characters browsers differ about", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledErlangPage.unicode_differences_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run browser differences"))
    |> assert_text(css("#result"), expected)
  end

  feature "String functions split a text into the server's graphemes", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.graphemes_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run graphemes"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled elixir_aliases functions run in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run elixir_aliases"))
    |> assert_text(css("#result"), "{Foo.Bar, String.Tokenizer}")
  end

  feature "compiled elixir_config functions run in the browser", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run elixir_config"))
    |> assert_text(css("#result"), ":identifier")
  end

  feature "String.Tokenizer.tokenize/1 gives the server's results for Unicode names", %{
    session: session
  } do
    expected = KernelUtils.inspect(CompiledErlangPage.tokenizer_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run tokenizer"))
    |> assert_text(css("#result"), expected)
  end

  feature "inspect/1 prints atoms as on the server", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.inspect_atoms_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run inspect atoms"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled filename:join/2 joins a charlist and a binary", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.filename_join_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run filename join"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled filename:split/1 splits a binary path", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.filename_split_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run filename split"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled filelib:safe_relative_path/2 resolves parent segments", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.filelib_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run filelib"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled uri_string:parse/1 parses a URI with all parts", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.uri_string_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run uri_string parts"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled uri_string:parse/1 parses a URI with an IPv6 host", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.uri_string_ipv6_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run uri_string IPv6"))
    |> assert_text(css("#result"), expected)
  end

  feature "compiled os:type/0 gives the browser's type", %{session: session} do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run os type"))
    |> assert_text(css("#result"), "{:unix, :web}")
  end

  feature "lists functions give the server's results, also for long lists", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.lists_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run lists"))
    |> assert_text(css("#result"), expected)
  end

  feature "sets functions give the server's results for both set formats", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.sets_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run sets"))
    |> assert_text(css("#result"), expected)
  end

  feature "maps functions give the server's results", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.maps_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run maps"))
    |> assert_text(css("#result"), expected)
  end

  feature "maps functions give the server's results for large maps", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.large_maps_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run large maps"))
    |> assert_text(css("#result"), expected)
  end

  feature "binary replace functions give the server's results", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.binary_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run binary"))
    |> assert_text(css("#result"), expected)
  end

  feature "erlang functions give the server's results", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.erlang_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run erlang"))
    |> assert_text(css("#result"), expected)
  end

  # The page sets the config when it loads, so the test changes it after the visit. The browser
  # prints structs as maps, so the server's result is printed the same way.
  feature "errors raised without args keep their reason with client stacktraces off", %{
    session: session
  } do
    expected =
      inspect(CompiledErlangPage.errors_without_args_result(),
        custom_options: [sort_maps: true],
        structs: false
      )

    session
    |> visit(CompiledErlangPage)
    |> execute_script("globalThis.Hologram.config.stacktraces = false;")
    |> click(button("Run errors without args"))
    |> assert_text(css("#result"), expected)
  end

  # The config is changed after the visit, as in the test above.
  feature "error messages keep their details with client stacktraces off", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.error_details_result())

    session
    |> visit(CompiledErlangPage)
    |> execute_script("globalThis.Hologram.config.stacktraces = false;")
    |> click(button("Run error details"))
    |> assert_text(css("#result"), expected)
  end

  feature "exceptions made from Erlang errors have the server's messages", %{session: session} do
    expected = KernelUtils.inspect(CompiledErlangPage.derived_errors_result())

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run derived errors"))
    |> assert_text(css("#result"), expected)
  end

  # Run from a terminal, the server puts color codes in the messages, and the browser has none.
  feature "Elixir's parser raises the server's exceptions with the server's messages", %{
    session: session
  } do
    expected =
      CompiledErlangPage.parser_errors_result()
      |> KernelUtils.inspect()
      |> String.replace(~r/\\e\[\d+m/, "")

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run parser errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "atoms can have 255 characters, and making a longer one raises", %{session: session} do
    error = ~s'{SystemLimitError, "a system limit has been reached"}'
    expected = "{{255, 255, 255}, {#{error}, #{error}, #{error}}}"

    assert KernelUtils.inspect(CompiledErlangPage.atom_limit_result()) == expected

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run atom limit"))
    |> assert_text(css("#result"), expected)
  end

  feature "a shift past the BEAM's integer size limit raises, and fails a guard", %{
    session: session
  } do
    expected = ~s'{{SystemLimitError, "a system limit has been reached"}, :fallback}'

    assert KernelUtils.inspect(CompiledErlangPage.integer_limit_result()) == expected

    session
    |> visit(CompiledErlangPage)
    |> click(button("Run integer limit"))
    |> assert_text(css("#result"), expected)
  end

  feature "a function named in a :timer.tc/3 call in Elixir code runs in the browser", %{
    session: session
  } do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run timer tc from Elixir"))
    |> assert_text(css("#result"), "{:timed_from_elixir, 3}")
  end

  feature "a function named in a timer:tc/3 call in Erlang code runs in the browser", %{
    session: session
  } do
    session
    |> visit(CompiledErlangPage)
    |> click(button("Run timer tc from Erlang"))
    |> assert_text(css("#result"), "{:timed_from_erlang, 7}")
  end
end
