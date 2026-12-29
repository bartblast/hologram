defmodule HologramFeatureTests.CompiledErlangPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.NamedCallsFixture

  route "/compiled-erlang"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run_app_module"> Run app module </button>
      <button $click="run_otp_module"> Run OTP module </button>
      <button $click="run_unicode"> Run Unicode </button>
      <button $click="run_unicode_differences"> Run browser differences </button>
      <button $click="run_graphemes"> Run graphemes </button>
      <button $click="run_elixir_aliases"> Run elixir_aliases </button>
      <button $click="run_elixir_config"> Run elixir_config </button>
      <button $click="run_tokenizer"> Run tokenizer </button>
      <button $click="run_inspect_atoms"> Run inspect atoms </button>
      <button $click="run_filename_join"> Run filename join </button>
      <button $click="run_filename_split"> Run filename split </button>
      <button $click="run_filelib"> Run filelib </button>
      <button $click="run_uri_string"> Run uri_string parts </button>
      <button $click="run_uri_string_ipv6"> Run uri_string IPv6 </button>
      <button $click="run_os_type"> Run os type </button>
      <button $click="run_lists"> Run lists </button>
      <button $click="run_sets"> Run sets </button>
      <button $click="run_maps"> Run maps </button>
      <button $click="run_large_maps"> Run large maps </button>
      <button $click="run_binary"> Run binary </button>
      <button $click="run_erlang"> Run erlang </button>
      <button $click="run_errors_without_args"> Run errors without args </button>
      <button $click="run_error_details"> Run error details </button>
      <button $click="run_derived_errors"> Run derived errors </button>
      <button $click="run_parser_errors"> Run parser errors </button>
      <button $click="run_atom_limit"> Run atom limit </button>
      <button $click="run_integer_limit"> Run integer limit </button>
      <button $click="run_timer_tc_from_elixir"> Run timer tc from Elixir </button>
      <button $click="run_timer_tc_from_erlang"> Run timer tc from Erlang </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:run_app_module, _params, component) do
    put_state(component, :result, :compiled_fixture.run([1, 2, 3]))
  end

  # :queue has no hand-written JavaScript port, so its functions are compiled.
  def action(:run_otp_module, _params, component) do
    queue = :queue.in(3, :queue.in(2, :queue.in(1, :queue.new())))

    put_state(component, :result, :queue.to_list(queue))
  end

  def action(:run_unicode, _params, component) do
    put_state(component, :result, unicode_result())
  end

  def action(:run_unicode_differences, _params, component) do
    put_state(component, :result, unicode_differences_result())
  end

  def action(:run_graphemes, _params, component) do
    put_state(component, :result, graphemes_result())
  end

  # Module.concat/1 and Module.safe_concat/1 call :elixir_aliases, which has no hand-written port.
  def action(:run_elixir_aliases, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    result = {Module.concat([Foo, "Bar"]), Module.safe_concat([String, "Tokenizer"])}

    put_state(component, :result, result)
  end

  # Macro.classify_atom/1 calls :elixir_config.identifier_tokenizer/0, which has no hand-written port.
  def action(:run_elixir_config, _params, component) do
    put_state(component, :result, Macro.classify_atom(:foo))
  end

  def action(:run_tokenizer, _params, component) do
    put_state(component, :result, tokenizer_result())
  end

  def action(:run_inspect_atoms, _params, component) do
    put_state(component, :result, inspect_atoms_result())
  end

  def action(:run_filename_join, _params, component) do
    put_state(component, :result, filename_join_result())
  end

  def action(:run_filename_split, _params, component) do
    put_state(component, :result, filename_split_result())
  end

  def action(:run_filelib, _params, component) do
    put_state(component, :result, filelib_result())
  end

  def action(:run_uri_string, _params, component) do
    put_state(component, :result, uri_string_result())
  end

  def action(:run_uri_string_ipv6, _params, component) do
    put_state(component, :result, uri_string_ipv6_result())
  end

  def action(:run_os_type, _params, component) do
    put_state(component, :result, :os.type())
  end

  def action(:run_lists, _params, component) do
    put_state(component, :result, lists_result())
  end

  def action(:run_sets, _params, component) do
    put_state(component, :result, sets_result())
  end

  def action(:run_maps, _params, component) do
    put_state(component, :result, maps_result())
  end

  def action(:run_large_maps, _params, component) do
    put_state(component, :result, large_maps_result())
  end

  def action(:run_binary, _params, component) do
    put_state(component, :result, binary_result())
  end

  def action(:run_erlang, _params, component) do
    put_state(component, :result, erlang_result())
  end

  def action(:run_errors_without_args, _params, component) do
    put_state(component, :result, errors_without_args_result())
  end

  def action(:run_error_details, _params, component) do
    put_state(component, :result, error_details_result())
  end

  def action(:run_derived_errors, _params, component) do
    put_state(component, :result, derived_errors_result())
  end

  def action(:run_parser_errors, _params, component) do
    put_state(component, :result, parser_errors_result())
  end

  def action(:run_atom_limit, _params, component) do
    put_state(component, :result, atom_limit_result())
  end

  def action(:run_integer_limit, _params, component) do
    put_state(component, :result, integer_limit_result())
  end

  def action(:run_timer_tc_from_elixir, _params, component) do
    {_time, result} = :timer.tc(NamedCallsFixture, :timed_from_elixir, [1, 2])

    put_state(component, :result, result)
  end

  def action(:run_timer_tc_from_erlang, _params, component) do
    put_state(component, :result, :compiled_fixture.run_timed(3, 4))
  end

  # replace/3 is compiled from bytecode and calls the hand-written replace/4. The last subject
  # has enough matches to overflow the JavaScript stack in a compiled replace/4.
  def binary_result do
    long_subject = :binary.copy("ab", 20_000)
    long_result = :binary.replace(long_subject, "b", "cd", [:global])

    {
      :binary.replace("abcb", "b", "x"),
      :binary.replace("abcb", "b", &(&1 <> "x")),
      :binary.replace("abcb", "b", &[&1, [?x, "y"]], [:global]),
      argument_error_message(fn ->
        :binary.replace("abc", "x", "[]", insert_replaced: 5)
      end),
      long_result == :binary.copy("acd", 20_000)
    }
  end

  # Each error is raised as a plain Erlang reason, and the rescue makes the exception from it. The
  # values are looked up, so that the type checker and Dialyzer accept the calls. The errors are in a
  # tuple for the same reason as in parser_errors_result/0.
  def derived_errors_result do
    atom = Enum.at([:a], 0)
    map = Enum.at([%{a: 1}], 0)
    missing_module = Enum.at([HologramFeatureTests.MissingModule], 0)

    {
      visible_error(fn -> Map.put(atom, :b, 2) end),
      visible_error(fn -> {:ok, _value} = atom end),
      visible_error(fn -> map.b end),
      visible_error(fn -> :maps.get(:b, map) end),
      visible_error(fn -> atom.(1) end),
      visible_error(fn -> missing_module.run(1) end),
      visible_error(fn -> String.to_integer("abc") end)
    }
  end

  # The bad date's month is parsed, so that Dialyzer doesn't see a call that always raises.
  def erlang_result do
    fun_info = :erlang.fun_info(&String.upcase/1)
    bad_month = :erlang.binary_to_integer("13")

    {
      :erlang.binary_to_integer("-123"),
      :erlang.binary_to_integer("ff", 16),
      :erlang.list_to_integer(~c"-123"),
      :erlang.list_to_integer(~c"ff", 16),
      :erlang.atom_to_binary(:zażółć),
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      :erlang.binary_to_atom("zażółć"),
      :erlang.binary_to_existing_atom("ok"),
      :erlang.convert_time_unit(1_500, :millisecond, :second),
      :erlang.convert_time_unit(-1_500, :millisecond, :second),
      :erlang.convert_time_unit(2, :second, :microsecond),
      :lists.map(&:lists.keyfind(&1, 1, fun_info), [:module, :name, :arity, :type]),
      argument_error_message(fn ->
        :erlang.localtime_to_universaltime({{2024, bad_month, 1}, {0, 0, 0}})
      end)
    }
  end

  # The messages depend on the function that raised the error. The bad argument is looked up, so that
  # the type checker and Dialyzer accept the calls.
  def error_details_result do
    bad_arg = Enum.at([:a], 0)

    {
      argument_error_message(fn -> :maps.intersect_with(bad_arg, %{}, %{}) end),
      argument_error_message(fn -> :maps.filter(bad_arg, %{}) end),
      argument_error_message(fn -> :binary.replace(bad_arg, "x", "y") end),
      argument_error_message(fn -> :re.replace(bad_arg, "x", "y") end),
      argument_error_message(fn -> :re.split(bad_arg, "x") end),
      normalized_error_message(fn -> :base64.decode("abc") end),
      normalized_error_message(&raise_function_clause/0)
    }
  end

  # :base64.decode/1 raises with an error_info option and no args. The args of the last error are an
  # improper list, whose tail is looked up, so that the type checker and Dialyzer accept the call.
  def errors_without_args_result do
    tail = Enum.at([2], 0)

    {
      caught_error(fn -> :base64.decode("abc") end),
      rescued_erlang_error(fn -> :base64.decode("abc") end),
      caught_error(fn -> :erlang.error(:foo, [1 | tail], error_info: %{}) end)
    }
  end

  # The paths don't exist, so :file.read_link/1 gives the same error on the server as in the browser.
  def filelib_result do
    {
      :filelib.safe_relative_path("missing/../guides/intro.md", "/missing_dir"),
      :filelib.safe_relative_path("guides/../../intro.md", "/missing_dir")
    }
  end

  # A charlist joined with a binary is converted by :unicode.characters_to_binary/3.
  def filename_join_result do
    :filename.join(~c"/zażółć", "guides/intro.md")
  end

  def filename_split_result do
    :filename.split("/guides/zażółć//intro.md")
  end

  # The results are in hex, since the text has an invalid byte and the page could show its characters
  # differently.
  def graphemes_result do
    # ZWJ family emoji, flag, Hangul syllable in parts, Devanagari conjunct, CRLF and an invalid
    # byte after a letter
    text =
      "a\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}" <>
        "\u{1F1F5}\u{1F1F1}" <>
        "\u{1112}\u{1161}\u{11AB}" <>
        "\u{0915}\u{094D}\u{0937}" <>
        "\r\n" <> "e" <> <<0xFF>> <> "z"

    graphemes = String.graphemes(text)
    reversed = String.reverse(text)
    slice = String.slice(text, 1, 3)
    parts = String.split(text, "")

    {
      Enum.map(graphemes, &Base.encode16/1),
      String.length(text),
      Base.encode16(reversed),
      Base.encode16(slice),
      Enum.map(parts, &Base.encode16/1)
    }
  end

  # Maps that would overflow the JavaScript stack in code that takes a stack frame per entry.
  # TODO: in #2304, build the lists with for again. Until then a for over this many elements
  # overflows the stack itself.
  def large_maps_result do
    large_pairs = :lists.map(fn key -> {key, key} end, :lists.seq(1, 20_000))
    other_pairs = :lists.map(fn key -> {key, 1} end, :lists.seq(10_001, 30_000))

    large_map = :maps.from_list(large_pairs)
    other_map = :maps.from_list(other_pairs)

    merged_map =
      :maps.merge_with(fn _key, value_1, value_2 -> value_1 + value_2 end, large_map, other_map)

    mapped_map = :maps.map(fn _key, value -> value * 2 end, large_map)
    listed_pairs = :maps.to_list(large_map)

    {
      sum_values(large_map),
      :maps.size(merged_map),
      sum_values(merged_map),
      :maps.size(mapped_map),
      sum_values(mapped_map),
      :lists.sort(listed_pairs) == large_pairs
    }
  end

  # Whether an atom is quoted depends on the classes and scripts of its characters. The escaped
  # ones are Cyrillic be with a middle dot, and Arabic beh with a letter new in Unicode 17.
  # The last ones are an operator, an alias and a name that needs quotes.
  def inspect_atoms_result do
    atoms = [
      :"\u0431\u00B7",
      :"\u0628\u088F",
      :aμ,
      :"fox狐",
      :fox_狐,
      :+,
      Foo.Bar,
      :"foo bar"
    ]

    Enum.map(atoms, &inspect/1)
  end

  # Atoms of 255 characters, the most an atom can have, then of 256.
  def atom_limit_result do
    {atom_lengths(255), atom_lengths(256)}
  end

  # A shift by 2^64 bits gives an integer past the BEAM's size limit. The shift is parsed, so that
  # Dialyzer doesn't see a call that always raises. The guard is in an Erlang module, so it runs as
  # compiled code.
  def integer_limit_result do
    shift = :erlang.binary_to_integer("18446744073709551616")

    {
      rescued_error(fn -> :erlang.bsl(1, shift) end),
      :compiled_fixture.shift_guard_clause(shift)
    }
  end

  # :lists functions compiled from bytecode, then functions given a list that would overflow
  # the JavaScript stack in compiled code that takes a stack frame per element.
  def lists_result do
    long_list = :lists.seq(1, 20_000)
    long_pairs = :lists.map(fn elem -> {rem(elem, 100), elem} end, long_list)
    sorted_pairs = :lists.keysort(1, long_pairs)

    {
      :lists.all(&(&1 > 0), [1, 2, 3]),
      :lists.any(&(&1 > 3), [1, 2, 3]),
      :lists.duplicate(3, :a),
      :lists.keytake(:b, 1, [{:a, 1}, {:b, 2}, {:c, 3}]),
      :lists.max([2, 3, 1]),
      :lists.min([2, 3, 1]),
      :lists.prefix([1, 2], [1, 2, 3]),
      :lists.suffix([1, 2], [1, 2, 3]),
      :lists.seq(10, 1, -3),
      :lists.reverse([1, 2, 3]),
      :lists.foldl(&(&1 + &2), 0, long_list),
      hd(long_pairs),
      hd(:lists.sort(&(&1 >= &2), long_list)),
      :lists.sublist(sorted_pairs, 3)
    }
  end

  def maps_result do
    map = %{a: 1, b: 2, c: 3}
    other_map = %{b: 20, c: 30, d: 40}

    pairs = :maps.to_list(map)
    ordered_iterator = :maps.iterator(map, :ordered)

    {
      :maps.fold(fn _key, value, acc -> acc + value end, 0, map),
      :maps.get(:a, map, :default),
      :maps.get(:d, map, :default),
      :maps.intersect(map, other_map),
      :maps.intersect_with(&{&1, &2, &3}, map, other_map),
      :maps.merge_with(&{&1, &2, &3}, map, other_map),
      :lists.sort(pairs),
      iterator_entries(ordered_iterator)
    }
  end

  # Each source fails in Elixir's parser. The page doesn't name the exceptions, so only the parser
  # ships them. The errors are in a tuple, since the browser prints a list of pairs with alias keys as
  # a keyword list.
  def parser_errors_result do
    sources = [
      {"5 + 5h", []},
      {"foo(", []},
      {"(1]", []},
      {~s("a" 1), []},
      {"~s(a) ~s(b)", []},
      {"5h", [file: "/foo/bar.ex"]}
    ]

    eval_errors =
      Enum.map(sources, fn {source, opts} ->
        visible_error(fn -> Code.eval_string(source, [], opts) end)
      end)

    quoted_error = visible_error(fn -> Code.string_to_quoted!("5 + 5h") end)

    List.to_tuple([quoted_error | eval_errors])
  end

  # :sets functions on both set formats. Version 1 sets are tuples of buckets, version 2 sets are maps.
  def sets_result do
    version_2_set = :sets.from_list([1, 2, 3, 4], version: 2)
    other_set = :sets.from_list([3, 4, 5], version: 2)

    long_list = :lists.seq(1, 20_000)
    long_set = :sets.from_list(long_list, version: 2)
    filtered_set = :sets.filter(&(rem(&1, 4) == 0), long_set)

    {
      set_result(1),
      set_result(2),
      sorted_elements(:sets.intersection(version_2_set, other_set)),
      sorted_elements(:sets.subtract(version_2_set, other_set)),
      :sets.size(filtered_set)
    }
  end

  # The first name mixes scripts, and its error text lists them. In the second one NFC composes
  # the first two characters to U+01F5, which goes with every script. The error text is split
  # where it has two spaces in a row, which the browser would show as one.
  def tokenizer_result do
    {:error, {reason, characters, {prefix, suffix}}} = String.Tokenizer.tokenize([?a, ?日])

    suffix_parts =
      suffix
      |> List.to_string()
      |> String.split("\n  ")

    {
      {reason, characters, List.to_string(prefix), suffix_parts},
      String.Tokenizer.tokenize([?g, 0x0301, ?日])
    }
  end

  # Characters of lib/hologram/compiler/unicode_differences.txt, which a browser alone can get
  # wrong, each group next to ordinary ones. The results are code points, since the page could
  # show the characters themselves differently.
  def unicode_differences_result do
    binaries = [
      :string.uppercase("ß"),
      :string.titlecase("ß"),
      :string.casefold("ß"),
      :string.lowercase("İ")
    ]

    {
      {
        :string.uppercase([0x019B, ?a]),
        :string.lowercase([0xA7DC, ?A]),
        :string.titlecase([0x01C4]),
        :string.titlecase([?a]),
        :string.casefold([0x13A0, ?A])
      },
      Enum.map(binaries, &String.to_charlist/1),
      {
        # Canonical decomposition and the pair it composes from
        :unicode_util.nfd([0x105C9]),
        :unicode_util.nfkc([0x105D2, 0x0307]),
        # Compatibility decomposition
        :unicode_util.nfkd([0xA7F1]),
        :unicode_util.nfkc([0xA7F1]),
        # The vulgar fraction one half, whose decomposition has the tag :fraction
        :unicode_util.nfd([0x00BD]),
        :unicode_util.nfkd([0x00BD]),
        :unicode_util.nfkc([0x00BD])
      },
      {
        :unicode_util.lookup(0x088F),
        :unicode_util.lookup(0x00BD),
        # Unassigned
        :unicode_util.lookup(0x0378)
      },
      {
        # Devanagari KA with the spacing mark AA
        grapheme_code_points("\u{0915}\u{093E}a"),
        # A combining mark doesn't join a control character
        grapheme_code_points("a\u{0001}\u{0301}\r\n")
      }
    }
  end

  # String, :string and :unicode_util functions that reach the Unicode lookups of :unicode_util.
  # The browser answers them, with the server's answers for the characters they differ about.
  def unicode_result do
    # ZWJ family emoji with skin tones
    family = "\u{1F468}\u{1F3FD}\u{200D}\u{1F469}\u{1F3FD}\u{200D}\u{1F467}\u{1F3FD}"

    # Devanagari conjunct (KA, VIRAMA, SSA) with a vowel sign
    conjunct = "\u{0915}\u{094D}\u{0937}\u{093F}"

    {
      String.length(family),
      String.graphemes(family),
      String.length(conjunct),
      String.graphemes(conjunct),
      :unicode_util.lookup(0xE9),
      :string.titlecase("\u{01C6}emo"),
      :unicode_util.nfc([?e, 0x301]),
      :unicode_util.nfc([0x1100, 0x1161, 0x11A8])
    }
  end

  def uri_string_ipv6_result do
    :uri_string.parse("http://[2001:db8::7]:8080/guides")
  end

  def uri_string_result do
    :uri_string.parse("https://user:pass@example.com:8443/guides/intro?page=2&sort=asc#top")
  end

  # The message is split where it has two spaces in a row, which the browser would show as one.
  defp argument_error_message(fun) do
    fun.()
  rescue
    error in ArgumentError -> String.split(error.message, "\n  * ")
  end

  # The length of the atom each function makes from a name of the given length, or the error it
  # raises. The names are built at run time, so that the compiler doesn't make the atoms itself.
  defp atom_lengths(name_length) do
    name = String.duplicate("a", name_length)
    charlist = List.duplicate(?a, name_length)
    alias_segment = String.duplicate("A", name_length - String.length("Elixir."))

    {
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      rescued_error(fn -> atom_length(String.to_atom(name)) end),
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      rescued_error(fn -> atom_length(List.to_atom(charlist)) end),
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      rescued_error(fn -> atom_length(Module.concat([alias_segment])) end)
    }
  end

  defp atom_length(atom) do
    atom
    |> Atom.to_string()
    |> String.length()
  end

  defp caught_error(fun) do
    fun.()
  catch
    kind, reason -> {kind, reason}
  end

  defp grapheme_code_points(string) do
    string
    |> String.graphemes()
    |> Enum.map(&String.to_charlist/1)
  end

  defp iterator_entries(iterator) do
    case :maps.next(iterator) do
      {key, value, next_iterator} -> [{key, value} | iterator_entries(next_iterator)]
      :none -> []
    end
  end

  # A rescue drops the details that :base64 gives for its errors, also on the server, so the error is
  # caught and normalized with its stacktrace.
  defp normalized_error_message(fun) do
    fun.()
  catch
    :error, reason ->
      :error
      |> Exception.normalize(reason, __STACKTRACE__)
      |> Exception.message()
      |> String.split("\n  * ")
  end

  defp raise_function_clause do
    :erlang.error(:function_clause)
  end

  defp rescued_erlang_error(fun) do
    fun.()
  rescue
    error in ErlangError -> error
  end

  # The browser prints structs as maps, so the error is given as its module and message.
  defp rescued_error(fun) do
    fun.()
  rescue
    error -> {error.__struct__, Exception.message(error)}
  end

  defp set_result(version) do
    set = :sets.from_list([1, 2, 3], version: version)
    other_set = :sets.from_list([3, 4], version: version)
    union = :sets.union(set, other_set)

    {
      sorted_elements(:sets.add_element(5, set)),
      sorted_elements(:sets.del_element(2, set)),
      sorted_elements(union),
      :sets.fold(&(&1 + &2), 0, set),
      :sets.is_subset(set, union),
      :sets.is_subset(union, set)
    }
  end

  defp sorted_elements(set) do
    set
    |> :sets.to_list()
    |> :lists.sort()
  end

  defp sum_values(map) do
    :maps.fold(fn _key, value, acc -> acc + value end, 0, map)
  end

  # The message's spaces are made visible, since the browser would show a run of them as one.
  defp visible_error(fun) do
    fun.()
  rescue
    error ->
      message =
        error
        |> Exception.message()
        |> String.replace(" ", "_")

      {error.__struct__, message}
  end
end
