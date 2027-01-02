defmodule Hologram.ExJsConsistency.Erlang.ReTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/re_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # PCRE2 10.48 (Erlang/OTP 29.2) reports an unclosed escape at the pattern's
  # end, earlier versions one past it.
  defp pattern_end_error_offset(offset) do
    [version | _rest] = String.split(:re.version())

    if Version.compare(version <> ".0", "10.48.0") == :lt, do: offset + 1, else: offset
  end

  defp assert_ok_result(result, capture_count, unicode_flag, use_crlf) do
    assert {:ok, re_pattern} = result
    assert_re_pattern(re_pattern, capture_count, unicode_flag, use_crlf)
  end

  defp assert_re_pattern(re_pattern, capture_count, unicode_flag, use_crlf) do
    assert {:re_pattern, ^capture_count, ^unicode_flag, ^use_crlf, _code} = re_pattern
  end

  defp assert_exported_result(result, source, options) do
    assert {:ok, {:re_exported_pattern, header, ^source, ^options, code}} = result

    assert <<"re-PCRE2", _rest::binary-size(6)>> = header
    assert <<"S2RP", _rest::binary>> = code
  end

  describe "compile/1" do
    test "compiles a pattern with default options" do
      assert_ok_result(:re.compile("(a)b"), 1, 0, 0)
    end

    test "returns a compile error tuple on invalid pattern" do
      assert :re.compile("a{2,1}") ==
               {:error, {~c"numbers out of order in {} quantifier", 5}}
    end

    test "raises ArgumentError on non-iodata pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile(:abc) end
    end

    test "error frame carries args and error_info" do
      pattern = wrap_term(:abc)

      top_frame =
        try do
          :re.compile(pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:re, :compile, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "compile/2" do
    test "compiles a binary pattern" do
      assert_ok_result(:re.compile("ab", []), 0, 0, 0)
    end

    test "compiles a charlist pattern" do
      assert_ok_result(:re.compile(~c"ab", []), 0, 0, 0)
    end

    test "compiles nested iodata with an improper binary tail" do
      assert_ok_result(:re.compile([~c"a(", "b)" | "c"], []), 1, 0, 0)
    end

    test "compiles an empty pattern" do
      assert_ok_result(:re.compile("", []), 0, 0, 0)
    end

    test "counts capture groups" do
      assert_ok_result(:re.compile("(a)(b)(?<n>c)", []), 3, 0, 0)
    end

    test "counts branch reset groups with shared numbers" do
      assert_ok_result(:re.compile("(?|(a)|(b))", []), 1, 0, 0)
    end

    test "sets the unicode flag with the unicode option" do
      assert_ok_result(:re.compile("ab", [:unicode]), 0, 1, 0)
    end

    test "doesn't set the unicode flag with a UTF pattern verb" do
      assert_ok_result(:re.compile("(*UTF)ab", []), 0, 0, 0)
    end

    test "decodes a UTF-8 binary pattern with the unicode option" do
      assert_ok_result(:re.compile("é{2}", [:unicode]), 0, 1, 0)
    end

    test "decodes byte input as UTF-8 with a UTF pattern verb" do
      assert_ok_result(:re.compile("(*UTF)é{2}", []), 0, 0, 0)
    end

    test "treats bytes as latin-1 without the unicode option" do
      assert_ok_result(:re.compile(<<233, 255>>, []), 0, 0, 0)
    end

    test "accepts unicode char data with the unicode option" do
      assert_ok_result(:re.compile([233, "é"], [:unicode]), 0, 1, 0)
    end

    test "joins a character split between the binaries of a list pattern in unicode mode" do
      result = :re.compile([<<195>>, <<169>>], [:unicode])

      assert_ok_result(result, 0, 1, 0)

      {:ok, compiled} = result
      assert :re.run("é", compiled, []) == {:match, [{0, 2}]}
    end

    test "sets the use_crlf flag with a crlf newline option" do
      assert_ok_result(:re.compile("ab", [{:newline, :crlf}]), 0, 0, 1)
    end

    test "sets the use_crlf flag with an any newline option" do
      assert_ok_result(:re.compile("ab", [{:newline, :any}]), 0, 0, 1)
    end

    test "doesn't set the use_crlf flag with a cr newline option" do
      assert_ok_result(:re.compile("ab", [{:newline, :cr}]), 0, 0, 0)
    end

    test "sets the use_crlf flag with a newline verb" do
      assert_ok_result(:re.compile("(*CRLF)ab", []), 0, 0, 1)
    end

    test "newline verb beats the newline option" do
      assert_ok_result(:re.compile("(*LF)ab", [{:newline, :crlf}]), 0, 0, 0)
    end

    test "last newline option wins" do
      assert_ok_result(:re.compile("ab", [{:newline, :crlf}, {:newline, :lf}]), 0, 0, 0)
    end

    test "last newline verb wins" do
      assert_ok_result(:re.compile("(*CRLF)(*LF)ab", []), 0, 0, 0)
    end

    test "accepts all compile options" do
      opts = [
        :anchored,
        :bsr_anycrlf,
        :bsr_unicode,
        :caseless,
        :dollar_endonly,
        :dotall,
        :dupnames,
        :extended,
        :firstline,
        :multiline,
        :no_auto_capture,
        :no_start_optimize,
        :ucp,
        :ungreedy
      ]

      assert_ok_result(:re.compile("ab", opts), 0, 0, 0)
    end

    test "accepts duplicated options" do
      assert_ok_result(:re.compile("ab", [:caseless, :caseless]), 0, 0, 0)
    end

    test "returns a compile error tuple on invalid pattern" do
      assert :re.compile("a{2,1}", []) ==
               {:error, {~c"numbers out of order in {} quantifier", 5}}
    end

    test "returns an exported pattern with the export option" do
      options = [:caseless, :export]

      assert_exported_result(:re.compile("(a)b", options), "(a)b", options)
    end

    test "exports an iodata pattern as a binary" do
      result = :re.compile([~c"a(", "b)" | "c"], [:export])

      assert_exported_result(result, "a(b)c", [:export])
    end

    test "exports unicode char data as a UTF-8 binary" do
      options = [:export, :unicode]

      assert_exported_result(:re.compile([256, "é"], options), "Āé", options)
    end

    test "returns a compile error tuple on invalid pattern with the export option" do
      assert :re.compile("a{2,1}", [:export]) ==
               {:error, {~c"numbers out of order in {} quantifier", 5}}
    end

    test "returns a compile error tuple on too big VERSION condition number" do
      assert :re.compile("(?(VERSION>=1001)a|b)", []) ==
               {:error, {~c"syntax error or number too big in (?(VERSION condition", 16}}
    end

    test "returns error position as byte offset in unicode mode" do
      assert :re.compile("é(", [:unicode]) ==
               {:error, {~c"missing closing parenthesis", 3}}
    end

    test "returns error position at the end of the pattern as byte offset in unicode mode" do
      assert :re.compile("é\\x{9", [:unicode]) ==
               {:error,
                {~c"non-hex character in \\x{} (closing brace missing?)",
                 pattern_end_error_offset(6)}}
    end

    test "returns a UTF-8 error tuple for invalid UTF-8 binary in unicode mode" do
      assert :re.compile(<<255, ?a>>, [:unicode]) ==
               {:error, {~c"UTF-8 error: illegal byte (0xfe or 0xff)", 0}}
    end

    test "returns a UTF-8 error tuple for invalid UTF-8 after a UTF pattern verb" do
      assert :re.compile(["(*UTF)" | <<255>>], []) ==
               {:error, {~c"UTF-8 error: illegal byte (0xfe or 0xff)", 6}}
    end

    test "returns a disabled UTF error with never_utf option and a UTF pattern verb" do
      assert :re.compile("(*UTF)ab", [:never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 6}}
    end

    test "returns a disabled UTF error past the last start verb with never_utf option" do
      assert :re.compile("(*UTF)(*CR)a", [:never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 11}}
    end

    test "returns a disabled UTF error past the start verbs with unicode and never_utf options" do
      assert :re.compile("(*CR)a", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 5}}

      assert :re.compile("(*UTF)a", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 6}}

      assert :re.compile("(*UCP)a", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 6}}

      assert :re.compile("(*CR)(*UTF)a", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 11}}
    end

    test "returns a disabled UTF error past the start verbs of a charlist pattern with unicode and never_utf options" do
      assert :re.compile(~c"(*CR)é", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 5}}
    end

    test "disabled UTF error past the start verbs beats UTF-8 validation with unicode and never_utf options" do
      assert :re.compile(<<"(*CR)", 255>>, [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 5}}
    end

    test "disabled UTF error beats UTF-8 validation" do
      assert :re.compile(["(*UTF)" | <<255>>], [:never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 6}}
    end

    test "returns a disabled UTF error with unicode and never_utf options" do
      assert :re.compile("ab", [:unicode, :never_utf]) ==
               {:error, {~c"using UTF is disabled by the application", 0}}
    end

    test "compiles a forward reference in a lookbehind" do
      assert_ok_result(:re.compile("(?<=\\1)(a)", []), 1, 0, 0)
    end

    test "compiles a backreference to a bounded variable-length group in a lookbehind" do
      assert_ok_result(:re.compile("(a{2,255})(?<=\\1)", []), 1, 0, 0)
    end

    test "compiles a DEFINE group in a lookbehind as zero-width" do
      assert_ok_result(:re.compile("(?<=(?(DEFINE)a+)bb)", []), 0, 0, 0)
    end

    test "returns a lookbehind error tuple on a backreference to a variable-length group" do
      assert :re.compile("(a+)(?<=\\1)", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 4}}
    end

    test "returns a lookbehind error tuple on a subroutine call to a variable-length group" do
      assert :re.compile("(a+)(?<=(?1))", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 4}}
    end

    test "returns a lookbehind error tuple on whole-pattern recursion" do
      assert :re.compile("(?<=(?R))x", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 0}}
    end

    test "returns a lookbehind error tuple on a recursive subroutine call" do
      assert :re.compile("(a(?1)?)(?<=(?1))", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 8}}
    end

    test "returns a lookbehind error tuple on a backreference under branch reset" do
      assert :re.compile("(?|(a)|(b))(?<=\\1)", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 11}}
    end

    test "returns a lookbehind error tuple on a backreference to a duplicated name" do
      assert :re.compile("(?J)(?<g>a)(?<g>b)(?<=\\k<g>)", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 18}}
    end

    test "returns a branch too long error tuple on a variable-length branch over 255 chars" do
      assert :re.compile("(a{2,256})(?<=\\1)", []) ==
               {:error, {~c"branch too long in variable-length lookbehind assertion", 10}}
    end

    test "returns a branch too long error tuple on a fixed branch beside a variable branch" do
      assert :re.compile("(?<=a{300}|a{1,2})", []) ==
               {:error, {~c"branch too long in variable-length lookbehind assertion", 0}}
    end

    test "returns a too long error tuple on a fixed-length lookbehind over 65535 chars" do
      assert :re.compile("(?<=a{65535}b)", []) ==
               {:error, {~c"lookbehind assertion is too long", 0}}
    end

    test "reports a lookbehind error before a missing reference" do
      assert :re.compile("(?2)(?<=a+)", []) ==
               {:error, {~c"length of lookbehind assertion is not limited", 4}}
    end

    test "returns a reference error tuple on a missing reference inside a lookbehind" do
      assert :re.compile("(?<=\\1)", []) ==
               {:error, {~c"reference to non-existent subpattern", 6}}
    end

    test "reports the \\K error at the end of the pattern" do
      assert :re.compile("(?=a\\K)xyz", []) ==
               {:error,
                {~c"\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
                 10}}
    end

    test "raises ArgumentError on non-iodata pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile(:abc, []) end
    end

    test "raises ArgumentError on exported pattern" do
      {:ok, exported} = :re.compile("ab", [:export])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile(exported, []) end
    end

    test "raises ArgumentError on non-binary bitstring pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile(<<1::1>>, []) end
    end

    test "raises ArgumentError on code point above 255 in byte mode" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile([256], []) end
    end

    test "raises ArgumentError on improper integer tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile([?a | ?b], []) end
    end

    test "raises ArgumentError on non-binary bitstring pattern in unicode mode" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.compile(<<1::1>>, [:unicode]) end
    end

    test "raises plain ArgumentError on non-chardata pattern in unicode mode" do
      assert_error ArgumentError, "argument error", fn ->
        :re.compile(:abc, [:unicode])
      end
    end

    test "raises plain ArgumentError on surrogate code point in unicode mode" do
      assert_error ArgumentError, "argument error", fn ->
        :re.compile([0xD800], [:unicode])
      end
    end

    test "raises plain ArgumentError on code point above 0x10FFFF in unicode mode" do
      assert_error ArgumentError, "argument error", fn ->
        :re.compile([0x110000], [:unicode])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 binary inside list in unicode mode" do
      assert_error ArgumentError, "argument error", fn ->
        :re.compile([<<255>>], [:unicode])
      end
    end

    test "raises plain ArgumentError on improper integer tail in unicode mode" do
      assert_error ArgumentError, "argument error", fn ->
        :re.compile([?a | ?b], [:unicode])
      end
    end

    test "raises ArgumentError on invalid option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [:bad]) end
    end

    test "raises ArgumentError on invalid option beside the export option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [:export, :bad]) end
    end

    test "raises ArgumentError on run-only option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [:notempty]) end
    end

    test "raises ArgumentError on non-atom option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [1]) end
    end

    test "raises ArgumentError on invalid newline type" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [{:newline, :xx}]) end
    end

    test "raises ArgumentError on non-list options" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", :unicode) end
    end

    test "raises ArgumentError on improper options list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   fn -> :re.compile("ab", [:caseless | :foo]) end
    end

    test "raises ArgumentError with both bullets on non-iodata pattern and invalid options" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an iodata term"},
          {2, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.compile(:abc, [:bad]) end
    end

    test "raises ArgumentError with both bullets on parse-error pattern and invalid options" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "could not parse regular expression\nmissing closing parenthesis on character 2"},
          {2, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.compile("a(", [:bad]) end
    end

    test "error frame carries args on a char data failure in unicode mode" do
      pattern = wrap_term([0xD800])
      options = [:unicode]

      top_frame =
        try do
          :re.compile(pattern, options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :compile, [[0xD800], [:unicode]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args and error_info with badopt cause on invalid options" do
      pattern = wrap_term("abc")
      options = [:bad]

      top_frame =
        try do
          :re.compile(pattern, options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :compile, ["abc", [:bad]],
                [error_info: %{cause: :badopt, module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info on a non-iodata pattern" do
      pattern = wrap_term(:abc)
      options = []

      top_frame =
        try do
          :re.compile(pattern, options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :compile, [:abc, []], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  # The form of a node whose serialization version isn't this one's, so the code isn't read.
  defp build_exported(source, opts) do
    code = "S2RP"
    header = <<"re-PCRE2", :erlang.crc32(code)::32, 0, 0>>

    {:re_exported_pattern, header, source, opts, code}
  end

  # Changes the code and the source of a pattern this runtime exported, with the checksum that
  # matches the changed code.
  defp with_changed_code(exported, source, change_code) do
    {:re_exported_pattern, <<"re-PCRE2", _checksum::32, version::binary>>, _source, opts, code} =
      exported

    changed_code = change_code.(code)
    header = <<"re-PCRE2", :erlang.crc32(changed_code)::32, version::binary>>

    {:re_exported_pattern, header, source, opts, changed_code}
  end

  # Byte 6 is part of the version of the code.
  defp bump_version(<<start::binary-size(6), byte, rest::binary>>) do
    <<start::binary, byte + 1, rest::binary>>
  end

  # The magic bytes of the other byte order.
  defp swap_magic(<<"S2RP", rest::binary>>), do: "PR2S" <> rest

  describe "import/1" do
    test "imports an exported pattern" do
      {:ok, exported} = :re.compile("(a)b", [:export, :caseless])

      assert_re_pattern(:re.import(exported), 1, 0, 0)
    end

    test "sets the unicode flag from the exported options" do
      {:ok, exported} = :re.compile("(a)é", [:export, :unicode])

      assert_re_pattern(:re.import(exported), 1, 1, 0)
    end

    test "sets the use_crlf flag from the exported options" do
      {:ok, exported} = :re.compile("a", [:export, {:newline, :crlf}])

      assert_re_pattern(:re.import(exported), 0, 0, 1)
    end

    test "returns a new pattern ref on each call" do
      {:ok, exported} = :re.compile("(a)é", [:export, :unicode, {:newline, :crlf}])

      re_pattern_1 = :re.import(exported)
      re_pattern_2 = :re.import(exported)

      assert_re_pattern(re_pattern_1, 1, 1, 1)
      assert_re_pattern(re_pattern_2, 1, 1, 1)

      refute elem(re_pattern_1, 4) == elem(re_pattern_2, 4)
    end

    test "matches through the second import of the same pattern" do
      {:ok, exported} = :re.compile("ab", [:export])

      :re.import(exported)
      re_pattern = :re.import(exported)

      assert :re.run("xab", re_pattern) == {:match, [{1, 2}]}
    end

    test "applies each import's own options for the same source" do
      {:ok, caseless} = :re.compile("ab", [:export, :caseless])
      {:ok, case_sensitive} = :re.compile("ab", [:export])

      assert :re.run("AB", :re.import(caseless)) == {:match, [{0, 2}]}
      assert :re.run("AB", :re.import(case_sensitive)) == :nomatch
    end

    test "imports what compile/2 exports" do
      {:ok, exported} = :re.compile("(a)é", [:export, :caseless, :unicode, {:newline, :crlf}])
      re_pattern = :re.import(exported)

      assert_re_pattern(re_pattern, 1, 1, 1)
      assert :re.run("xAÉ", re_pattern, []) == {:match, [{1, 3}, {1, 1}]}
    end

    test "imports an exported pattern with a UTF pattern verb" do
      {:ok, exported} = :re.compile("(*UTF)^.$", [:export])
      re_pattern = :re.import(exported)

      assert_re_pattern(re_pattern, 0, 0, 0)
      assert :re.run("é", re_pattern, []) == {:match, [{0, 2}]}
    end

    test "imports the code of an exported pattern, not its source" do
      {:ok, exported} = :re.compile("(a)b", [:export])
      tampered = :erlang.setelement(3, exported, "x")
      re_pattern = :re.import(tampered)

      assert_re_pattern(re_pattern, 1, 0, 0)
      assert :re.run("xab", re_pattern, []) == {:match, [{1, 2}, {1, 1}]}
    end

    test "imports the source of an exported pattern when its code has another version" do
      {:ok, exported} = :re.compile("exported", [:export])
      changed = with_changed_code(exported, "fallback", &bump_version/1)
      re_pattern = :re.import(changed)

      assert :re.run("exported fallback", re_pattern, []) == {:match, [{9, 8}]}
    end

    test "imports the source of an exported pattern when its code has another byte order" do
      {:ok, exported} = :re.compile("exported", [:export])
      changed = with_changed_code(exported, "fallback", &swap_magic/1)
      re_pattern = :re.import(changed)

      assert :re.run("exported fallback", re_pattern, []) == {:match, [{9, 8}]}
    end

    test "raises ArgumentError on a code of another version with a source that doesn't compile" do
      {:ok, exported} = :re.compile("exported", [:export])
      tampered = with_changed_code(exported, "(", &bump_version/1)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "imports another node's pattern without the export option" do
      exported = build_exported("(a)b", [:caseless])
      re_pattern = :re.import(exported)

      assert_re_pattern(re_pattern, 1, 0, 0)
      assert :re.run("xAB", re_pattern, []) == {:match, [{1, 2}, {1, 1}]}
    end

    test "imports another node's pattern with a UTF pattern verb" do
      exported = build_exported("(*UTF)^.$", [:export])
      re_pattern = :re.import(exported)

      assert_re_pattern(re_pattern, 0, 0, 0)
      assert :re.run("é", re_pattern, []) == {:match, [{0, 2}]}
    end

    test "imports the source of a pattern with an unknown header version without checking its code" do
      header = <<"re-PCRE2", 0::32, 2, 0>>
      re_pattern = :re.import({:re_exported_pattern, header, "ab", [:export], :abc})

      assert :re.run("xab", re_pattern, []) == {:match, [{1, 2}]}
    end

    test "raises ArgumentError on another node's pattern that doesn't compile" do
      tampered_patterns = [
        build_exported("(", [:export]),
        build_exported("ab", [:bad]),
        build_exported("ab", [:global]),
        build_exported("ab", [:unicode, :never_utf]),
        build_exported("(*UTF)ab", [:never_utf]),
        build_exported(~c"ab", [:export]),
        build_exported("ab", :bad)
      ]

      for tampered <- tampered_patterns do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an exported regular expression"),
                     fn -> :re.import(tampered) end
      end
    end

    test "raises ArgumentError on non-tuple term" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(:foo) end
    end

    test "raises ArgumentError on wrong tuple tag" do
      {:ok, exported} = :re.compile("ab", [:export])
      tampered = :erlang.setelement(1, exported, :bad)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "raises ArgumentError on wrong tuple size" do
      {:ok, exported} = :re.compile("ab", [:export])
      truncated = :erlang.delete_element(5, exported)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(truncated) end
    end

    test "raises ArgumentError on tampered header magic" do
      {:ok, exported} = :re.compile("ab", [:export])
      tampered = :erlang.setelement(2, exported, <<"XX-PCRE2", 0, 0, 0, 0, 0, 0>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "raises ArgumentError on truncated header" do
      {:ok, exported} = :re.compile("ab", [:export])
      tampered = :erlang.setelement(2, exported, "re-PCRE2")

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "raises ArgumentError on tampered code blob" do
      {:ok, exported} = :re.compile("ab", [:export])
      tampered = :erlang.setelement(5, exported, <<1, 2, 3>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "raises ArgumentError on another node's pattern with a wrong checksum" do
      {:ok, exported} = :re.compile("ab", [:export])
      <<"re-PCRE2", checksum::32, version::binary>> = elem(exported, 1)
      header = <<"re-PCRE2", Bitwise.bxor(checksum, 1)::32, version::binary>>
      tampered = :erlang.setelement(2, exported, header)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "raises ArgumentError on another node's pattern with a code that isn't a binary" do
      {:ok, exported} = :re.compile("ab", [:export])
      tampered = :erlang.setelement(5, exported, :abc)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an exported regular expression"),
                   fn -> :re.import(tampered) end
    end

    test "error frame carries args and error_info" do
      exported_pattern = wrap_term(:abc)

      top_frame =
        try do
          :re.import(exported_pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:re, :import, [:abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "inspect/2" do
    test "returns an empty namelist without named groups" do
      {:ok, compiled} = :re.compile("(a)(b)")

      assert :re.inspect(compiled, :namelist) == {:namelist, []}
    end

    test "returns group names sorted by byte order" do
      {:ok, compiled} = :re.compile("(?<zz>a)(?<aa>b)(?<mm>c)")

      assert :re.inspect(compiled, :namelist) == {:namelist, ["aa", "mm", "zz"]}
    end

    test "deduplicates names with the dupnames option" do
      {:ok, compiled} = :re.compile("(?<x>a)|(?<x>b)", [:dupnames])

      assert :re.inspect(compiled, :namelist) == {:namelist, ["x"]}
    end

    test "returns unicode group names" do
      {:ok, compiled} = :re.compile("(?<héé>a)", [:unicode])

      assert :re.inspect(compiled, :namelist) == {:namelist, ["héé"]}
    end

    test "raises ArgumentError on non-tuple pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a compiled regular expression"),
                   fn -> :re.inspect(:foo, :namelist) end
    end

    test "raises ArgumentError on exported pattern" do
      {:ok, exported} = :re.compile("ab", [:export])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a compiled regular expression"),
                   fn -> :re.inspect(exported, :namelist) end
    end

    test "raises ArgumentError on unknown pattern reference" do
      re_pattern = {:re_pattern, 0, 0, 0, make_ref()}

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a compiled regular expression"),
                   fn -> :re.inspect(re_pattern, :namelist) end
    end

    test "raises ArgumentError on invalid item" do
      {:ok, compiled} = :re.compile("ab")

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid item"),
                   fn -> :re.inspect(compiled, :foo) end
    end

    test "raises ArgumentError on bad pattern before bad item" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a compiled regular expression"),
                   fn -> :re.inspect(:foo, :bar) end
    end

    test "error frame carries args and error_info" do
      {:ok, compiled_pattern} = :re.compile("ab")
      item = wrap_term(:foo)

      top_frame =
        try do
          :re.inspect(compiled_pattern, item)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :inspect, [compiled_pattern, :foo],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "run/2" do
    test "matches with default options" do
      assert :re.run("abbc", "b+") == {:match, [{1, 2}]}
    end

    test "returns nomatch without a match" do
      assert :re.run("x", "b+") == :nomatch
    end

    test "error frame carries run/3 args on a char data failure with a unicode compiled pattern" do
      {:ok, compiled_pattern} = :re.compile("a", [:unicode])
      subject = wrap_term([0xD800])

      top_frame =
        try do
          :re.run(subject, compiled_pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [[0xD800], ^compiled_pattern, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries run/2 args and error_info on a non-iodata subject" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :re.run(subject, "a")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:re, :run, [:abc, "a"], [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries run/2 args and error_info on an invalid UTF-8 binary subject with a unicode compiled pattern" do
      {:ok, compiled_pattern} = :re.compile("a", [:unicode])
      subject = wrap_term(<<255>>)

      top_frame =
        try do
          :re.run(subject, compiled_pattern)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, [<<255>>, compiled_pattern],
                [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "run/3" do
    test "matches with a raw binary pattern" do
      assert :re.run("abbc", "b+", []) == {:match, [{1, 2}]}
    end

    test "matches with a raw charlist pattern" do
      assert :re.run("abbc", ~c"b+", []) == {:match, [{1, 2}]}
    end

    test "matches with a compiled pattern" do
      {:ok, compiled} = :re.compile("b+")

      assert :re.run("abbc", compiled, []) == {:match, [{1, 2}]}
    end

    test "matches at the leftmost position" do
      assert :re.run("abbb", "b+", []) == {:match, [{1, 3}]}
    end

    test "matches on the interpreter route" do
      assert :re.run("abc", "b\\Kc", []) == {:match, [{2, 1}]}
    end

    test "matches an iodata subject" do
      assert :re.run(["ab" | "bc"], "b+", []) == {:match, [{1, 2}]}
    end

    test "matches an empty pattern on an empty subject" do
      assert :re.run("", "", []) == {:match, [{0, 0}]}
    end

    test "returns nomatch without a match" do
      assert :re.run("abc", "x", []) == :nomatch
    end

    test "returns capture group index tuples" do
      assert :re.run("abc", "(a)(b)(c)", []) ==
               {:match, [{0, 3}, {0, 1}, {1, 1}, {2, 1}]}
    end

    test "returns {-1, 0} for unset group before a set group" do
      assert :re.run("b", "(a)|(b)", []) == {:match, [{0, 1}, {-1, 0}, {0, 1}]}
    end

    test "omits trailing unset groups" do
      assert :re.run("ab", "(a)(b)(x)?(y)?", []) ==
               {:match, [{0, 2}, {0, 1}, {1, 1}]}
    end

    test "compiles a raw pattern with compile options" do
      assert :re.run("ABC", "abc", [:caseless]) == {:match, [{0, 3}]}
    end

    test "anchored option matches at the start" do
      assert :re.run("abc", "a", [:anchored]) == {:match, [{0, 1}]}
    end

    test "anchored option pins the match to the start" do
      assert :re.run("abc", "b", [:anchored]) == :nomatch
    end

    test "anchored option works with a compiled pattern" do
      {:ok, compiled} = :re.compile("b")

      assert :re.run("abc", compiled, [:anchored]) == :nomatch
    end

    test "compile-time anchored pattern matches at the start" do
      {:ok, compiled} = :re.compile("b", [:anchored])

      assert :re.run("bbc", compiled, []) == {:match, [{0, 1}]}
    end

    test "compile-time anchored pattern pins the match" do
      {:ok, compiled} = :re.compile("b", [:anchored])

      assert :re.run("abc", compiled, []) == :nomatch
    end

    test "the anchored option at compile time finds a match that it misses at run time" do
      pattern = "(?=a)(?:|b)A"

      {:ok, anchored} = :re.compile(pattern, [:caseless, :anchored])
      assert :re.run("ab", anchored) == {:match, [{0, 1}]}

      assert :re.run("ab", pattern, [:caseless, :anchored]) == {:match, [{0, 1}]}

      {:ok, not_anchored} = :re.compile(pattern, [:caseless])
      assert :re.run("ab", not_anchored, [:anchored]) == :nomatch
    end

    test "returns byte offsets with the unicode option" do
      assert :re.run("éb", "b", [:unicode]) == {:match, [{2, 1}]}
    end

    test "returns byte offsets past the first 64 characters with the unicode option" do
      subject = String.duplicate("é", 100) <> "b"

      assert :re.run(subject, "b", [:unicode]) == {:match, [{200, 1}]}
    end

    test "returns byte offsets after a leading byte order mark with the unicode option" do
      assert :re.run(<<0xEF, 0xBB, 0xBF, ?a>>, "a", [:unicode]) == {:match, [{3, 1}]}
    end

    test "decodes the subject with a unicode compiled pattern" do
      {:ok, compiled} = :re.compile("é", [:unicode])

      assert :re.run("aéb", compiled, []) == {:match, [{1, 2}]}
    end

    test "accepts unicode char data subject" do
      assert :re.run([233, ?b], "b", [:unicode]) == {:match, [{2, 1}]}
    end

    test "joins a character split between the binaries of a list" do
      split = [<<195>>, <<169>>]
      {:ok, compiled} = :re.compile("é", [:unicode])

      calls = [
        {split, "é", [:unicode]},
        {split, compiled, []},
        {split, "(*UTF)é", []},
        {"é", split, [:unicode]},
        {split, split, [:unicode]}
      ]

      for {subject, pattern, opts} <- calls do
        assert :re.run(subject, pattern, opts) == {:match, [{0, 2}]}
      end
    end

    test "reads a list subject as UTF-8 bytes when only a UTF verb turns unicode mode on" do
      {:ok, compiled} = :re.compile("(*UTF)^.$")

      for subject <- [[0xC3, 0xA9], [0xC3, <<0xA9>>], [0xC3 | <<0xA9>>]],
          pattern <- ["(*UTF)^.$", "(*UTF8)^.$", compiled] do
        assert :re.run(subject, pattern, []) == {:match, [{0, 2}]}
        assert :re.run(subject, pattern, [{:capture, :all, :binary}]) == {:match, ["é"]}
      end

      assert :re.run([0xEF, 0xBB, 0xBF, ?a], "(*UTF)a", []) == {:match, [{3, 1}]}
      assert :re.run([0xC3, 0xA9, ?a], "(*UTF)a", [{:offset, 2}]) == {:match, [{2, 1}]}
    end

    test "reads a list subject as code points when a UTF verb is given with the unicode option" do
      {:ok, compiled} = :re.compile("(*UTF)^.$", [:unicode])

      assert :re.run([0xE9], "(*UTF)^.$", [:unicode]) == {:match, [{0, 2}]}
      assert :re.run([0xE9], compiled, []) == {:match, [{0, 2}]}
    end

    test "caseless unicode matches a literal across a folding class" do
      # The subject is long s, which folds together with S and s
      assert :re.run("ſ", "s", [:caseless, :unicode]) == {:match, [{0, 2}]}
    end

    test "caseless unicode matches a literal across a folding class when interpreted" do
      # The subject is long s, which folds together with S and s
      assert :re.run("ſ", "(*LIMIT_MATCH=1000)s", [:caseless, :unicode]) == {:match, [{0, 2}]}
    end

    test "caseless unicode matches a range across a folding class" do
      # The subject is the Kelvin sign, which folds together with K and k
      assert :re.run("K", "[f-m]", [:caseless, :unicode]) == {:match, [{0, 3}]}
    end

    test "caseless unicode matches a range across a folding class when interpreted" do
      # The subject is the Kelvin sign, which folds together with K and k
      assert :re.run("K", "(*LIMIT_MATCH=1000)[f-m]", [:caseless, :unicode]) ==
               {:match, [{0, 3}]}
    end

    test "caseless unicode does not match a char that folds only to itself" do
      # The subject is dotless i, which neither I nor i folds to
      assert :re.run("ı", "I", [:caseless, :unicode]) == :nomatch
    end

    test "caseless unicode does not match a char that folds only to itself when interpreted" do
      # The subject is dotless i, which neither I nor i folds to
      assert :re.run("ı", "(*LIMIT_MATCH=1000)I", [:caseless, :unicode]) == :nomatch
    end

    test "caseless unicode matches a backreference across a folding class" do
      # The second subject char is the Kelvin sign, which folds together with K and k
      assert :re.run("kK", "(k)\\1", [:caseless, :unicode]) == {:match, [{0, 4}, {0, 1}]}
    end

    test "caseless unicode matches a backreference across a folding class when interpreted" do
      # The second subject char is the Kelvin sign, which folds together with K and k
      assert :re.run("kK", "(*LIMIT_MATCH=1000)(k)\\1", [:caseless, :unicode]) ==
               {:match, [{0, 4}, {0, 1}]}
    end

    test "caseless unicode keeps \\w fold-free" do
      # The subject is long s, which folds together with S and s
      assert :re.run("ſ", "\\w", [:caseless, :unicode]) == :nomatch
    end

    test "caseless unicode keeps a word boundary fold-free" do
      # The subject ends with long s, which folds together with S and s
      assert :re.run("aſ", "a\\b", [:caseless, :unicode]) == {:match, [{0, 1}]}
    end

    test "caseless unicode keeps a shorthand class member fold-free" do
      # The subject is long s, which folds together with S and s
      assert :re.run("ſ", "[\\w]", [:caseless, :unicode]) == :nomatch
    end

    test "caseless unicode keeps a POSIX class member fold-free" do
      # The subject is long s, which folds together with S and s
      assert :re.run("ſ", "[[:alpha:]]", [:caseless, :unicode]) == :nomatch
    end

    test "matches a literal digit after an atomic group" do
      assert :re.run("a1", "(?>a)1", []) == {:match, [{0, 2}]}
    end

    test "matches a literal digit after an atomic group when interpreted" do
      assert :re.run("a1", "(*LIMIT_MATCH=1000)(?>a)1", []) == {:match, [{0, 2}]}
    end

    test "matches a literal digit after a numeric backreference" do
      assert :re.run("aa1", "(a)\\g{1}1", []) == {:match, [{0, 3}, {0, 1}]}
    end

    test "matches a literal digit after a numeric backreference when interpreted" do
      assert :re.run("aa1", "(*LIMIT_MATCH=1000)(a)\\g{1}1", []) == {:match, [{0, 3}, {0, 1}]}
    end

    test "keeps \\K applied from inside an option scope" do
      assert :re.run("ab", "(?i)a\\Kb", []) == {:match, [{1, 1}]}
    end

    test "accepts the obsolete LIMIT_RECURSION limit verb" do
      assert :re.run("ab", "(*LIMIT_RECURSION=1000)a+b", []) == {:match, [{0, 2}]}
    end

    test "matches with a backreference to a fixed-length group in a lookbehind" do
      assert :re.run("aax", "(a{2})x(?<=\\1x)", []) == {:match, [{0, 3}, {0, 2}]}
    end

    test "matches with a backreference to a fixed-length group in a lookbehind when interpreted" do
      assert :re.run("aax", "(*LIMIT_MATCH=1000)(a{2})x(?<=\\1x)", []) ==
               {:match, [{0, 3}, {0, 2}]}
    end

    test "matches with a subroutine call to a fixed-length group in a lookbehind" do
      assert :re.run("aaxaa", "(a{2})x(?<=(?1)x)", []) == {:match, [{0, 3}, {0, 2}]}
    end

    test "matches with a subroutine call to a fixed-length group in a lookbehind when interpreted" do
      assert :re.run("aaxaa", "(*LIMIT_MATCH=1000)(a{2})x(?<=(?1)x)", []) ==
               {:match, [{0, 3}, {0, 2}]}
    end

    test "matches a subroutine call with the options where the group is written" do
      assert :re.run("aaa-Aaa", "(\\w+)-(?U:(?1))", []) == {:match, [{0, 7}, {0, 3}]}
    end

    test "matches a subroutine call in a case-sensitive group to a caseless one" do
      assert :re.run("AA", "(a)(?-i:(?1))", [:caseless]) == {:match, [{0, 2}, {0, 1}]}
    end

    test "matches recursion with the options of the whole pattern" do
      assert :re.run("aA", "a(?i:(?R)?)", []) == {:match, [{0, 1}]}
    end

    test "doesn't give back to a repeat before an atomic group that PCRE2 forgets it entered" do
      assert :re.run("aa", "a*(?>b?|c)a", []) == :nomatch
    end

    test "doesn't give back to a repeat before a possessive group that PCRE2 forgets it entered" do
      assert :re.run("aa", "a*(?:b?|c)?+a", []) == :nomatch
    end

    test "matches with a long fixed-length lookbehind" do
      subject = String.duplicate("x", 300) <> "y"

      assert :re.run(subject, "(?<=x{300})y", []) == {:match, [{300, 1}]}
    end

    test "matches with a long fixed-length lookbehind when interpreted" do
      subject = String.duplicate("x", 300) <> "y"

      assert :re.run(subject, "(*LIMIT_MATCH=10000000)(?<=x{300})y", []) ==
               {:match, [{300, 1}]}
    end

    test "defaults the capture type to index" do
      assert :re.run("abbc", "a(b+)", [{:capture, :all}]) == {:match, [{0, 3}, {1, 2}]}
    end

    test "captures all with the binary type" do
      assert :re.run("abbc", "a(b+)", [{:capture, :all, :binary}]) == {:match, ["abb", "bb"]}
    end

    test "captures all with the list type" do
      assert :re.run("abbc", "a(b+)", [{:capture, :all, :list}]) ==
               {:match, [~c"abb", ~c"bb"]}
    end

    test "returns UTF-8 binaries with the binary type in unicode mode" do
      assert :re.run("aéb", "(éb)", [:unicode, {:capture, :all, :binary}]) ==
               {:match, ["éb", "éb"]}
    end

    test "returns the bytes of a part of a character with the binary type in unicode mode" do
      assert :re.run("aéb", "(a\\C)(\\Cb)", [:unicode, {:capture, :all, :binary}]) ==
               {:match, ["aéb", <<97, 195>>, <<169, 98>>]}
    end

    test "returns raw bytes with the binary type in byte mode" do
      assert :re.run(<<97, 233>>, <<233>>, [{:capture, :all, :binary}]) == {:match, [<<233>>]}
    end

    test "returns the whole subject with the binary type in byte mode" do
      assert :re.run(<<233, 0, 255>>, ".+", [{:capture, :all, :binary}]) ==
               {:match, [<<233, 0, 255>>]}
    end

    test "returns the UTF-8 bytes of a text subject with the binary type in byte mode" do
      assert :re.run("aéb", <<0xA9>>, [{:capture, :all, :binary}]) == {:match, [<<0xA9>>]}
    end

    test "returns raw bytes of an iodata subject with the binary type in byte mode" do
      assert :re.run([<<97>>, <<233, 98>>], "[^a]+", [{:capture, :all, :binary}]) ==
               {:match, [<<233, 98>>]}
    end

    test "returns code points with the list type in unicode mode" do
      assert :re.run("a😀", "(😀)", [:unicode, {:capture, :all, :list}]) ==
               {:match, [[128_512], [128_512]]}
    end

    test "returns a tuple for a part of a character with the list type in unicode mode" do
      assert :re.run("aéb", "(a\\C)(\\Cb)", [:unicode, {:capture, :all, :list}]) ==
               {:match, [[97, 233, 98], {:incomplete, ~c"a", <<195>>}, {:error, [], <<169, 98>>}]}
    end

    test "returns an empty list for an empty capture inside a character with the list type in unicode mode" do
      assert :re.run("éa", "\\C()\\Ca", [:unicode, {:capture, :all, :list}]) ==
               {:match, [[233, 97], []]}
    end

    test "returns bytes with the list type in byte mode" do
      assert :re.run(<<97, 233>>, <<233>>, [{:capture, :all, :list}]) == {:match, [[233]]}
    end

    test "returns bytes with the list type when only a UTF verb turns unicode mode on" do
      {:ok, compiled} = :re.compile("(*UTF)é")
      capture = {:capture, :all, :list}

      calls = [
        {"aé😀", "(*UTF)é(.)", [], [[195, 169, 240, 159, 152, 128], [240, 159, 152, 128]]},
        {"é", compiled, [], [[195, 169]]},
        {["a", "é"], "(*UTF)é", [], [[195, 169]]},
        {"éaé", "(*UTF)é", [:global], [[[195, 169]], [[195, 169]]]},
        {"éaé", compiled, [:global], [[[195, 169]], [[195, 169]]]},
        {"é", "(*UTF)\\C", [], [[195]]},
        {"é", "(*UTF)\\C", [:global], [[[195]], [[169]]]},
        {"aéb", "(*UTF)(a\\C)(\\Cb)", [], [[97, 195, 169, 98], [97, 195], [169, 98]]}
      ]

      for {subject, pattern, opts, expected} <- calls do
        assert :re.run(subject, pattern, [capture | opts]) == {:match, expected}
      end
    end

    test "returns code points with the list type when a UTF verb is given with the unicode option" do
      {:ok, compiled} = :re.compile("(*UTF)é", [:unicode])
      capture = {:capture, :all, :list}

      assert :re.run("é", compiled, [capture]) == {:match, [[233]]}
      assert :re.run("é", compiled, [:global, capture]) == {:match, [[[233]]]}
      assert :re.run("é", "(*UTF)é", [:unicode, capture]) == {:match, [[233]]}
    end

    test "captures only the full match with the first spec" do
      assert :re.run("abbc", "a(b+)", [{:capture, :first}]) == {:match, [{0, 3}]}
    end

    test "captures the full match binary with the first spec" do
      assert :re.run("abbc", "a(b+)", [{:capture, :first, :binary}]) == {:match, ["abb"]}
    end

    test "returns bare match with the none spec" do
      assert :re.run("abbc", "a(b+)", [{:capture, :none}]) == :match
    end

    test "returns bare match with the none spec and a type" do
      assert :re.run("abbc", "a(b+)", [{:capture, :none, :binary}]) == :match
    end

    test "captures only groups with the all_but_first spec" do
      assert :re.run("abc", "a(b)(c)", [{:capture, :all_but_first}]) ==
               {:match, [{1, 1}, {2, 1}]}
    end

    test "returns empty list with the all_but_first spec and no groups" do
      assert :re.run("abc", "b", [{:capture, :all_but_first}]) == {:match, []}
    end

    test "truncates trailing unset groups with the all_but_first spec" do
      assert :re.run("ab", "(a)(b)?(c)?", [{:capture, :all_but_first}]) ==
               {:match, [{0, 1}, {1, 1}]}
    end

    test "sorts names by byte order with the all_names spec" do
      assert :re.run("xy", "(?<b>x)(?<a>y)", [{:capture, :all_names}]) ==
               {:match, [{1, 1}, {0, 1}]}
    end

    test "keeps trailing unset names with the all_names spec" do
      assert :re.run("x", "(?<a>x)(?<b>z)?", [{:capture, :all_names}]) ==
               {:match, [{0, 1}, {-1, 0}]}
    end

    test "returns bare match with the all_names spec and no named groups" do
      assert :re.run("ab", "a(b)", [{:capture, :all_names}]) == :match
    end

    test "collapses duplicate names to the first set group with the all_names spec" do
      assert :re.run("b", "(?<n>a)?(?<n>b)?", [:dupnames, {:capture, :all_names}]) ==
               {:match, [{0, 1}]}
    end

    test "captures listed group indices in the given order" do
      assert :re.run("ab", "(a)(b)", [{:capture, [2, 0]}]) == {:match, [{1, 1}, {0, 2}]}
    end

    test "treats an out-of-range group index as unset" do
      assert :re.run("ab", "(a)", [{:capture, [5]}]) == {:match, [{-1, 0}]}
    end

    test "treats the maximum group index as unset" do
      assert :re.run("ab", "(a)", [{:capture, [2_147_483_647]}]) == {:match, [{-1, 0}]}
    end

    test "resolves an atom group name" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, [:foo]}]) == {:match, [{1, 2}]}
    end

    test "resolves a binary group name" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, ["foo"]}]) == {:match, [{1, 2}]}
    end

    test "resolves a charlist group name" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, [~c"foo"]}]) == {:match, [{1, 2}]}
    end

    test "resolves a nested chardata group name" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, [["f", [111, "o"]]]}]) ==
               {:match, [{1, 2}]}
    end

    test "reads a group name given as a list as bytes" do
      calls = [
        {[195, 169], "a"},
        {[<<195>>, 169], "a"},
        {[<<195>>, <<169>>], "a"},
        {[195 | <<169>>], "a"},
        {[<<195>>], ""},
        {[233], ""},
        {[[]], ""}
      ]

      for {name, expected} <- calls do
        assert :re.run("a", "(?<é>a)", [:unicode, {:capture, [name], :binary}]) ==
                 {:match, [expected]}
      end
    end

    test "cuts a group name given as a binary or an atom at the first zero byte" do
      calls = [
        {<<195, 169, 0, 98>>, "a"},
        {<<195, 169, 0, 255>>, "a"},
        {<<0, 195, 169>>, ""},
        {:"é\0b", "a"},
        {:"\0é", ""}
      ]

      for {name, expected} <- calls do
        assert :re.run("a", "(?<é>a)", [:unicode, {:capture, [name], :binary}]) ==
                 {:match, [expected]}
      end
    end

    test "cuts a group name given as a list at the first zero byte" do
      calls = [
        {[195, 169, 0, 98], "a"},
        {[195, 169, 0, 255], "a"},
        {[0, 195, 169], ""}
      ]

      for {name, expected} <- calls do
        assert :re.run("a", "(?<é>a)", [:unicode, {:capture, [name], :binary}]) ==
                 {:match, [expected]}
      end
    end

    test "treats an unknown group name as unset" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, [:bar], :binary}]) == {:match, [""]}
    end

    test "treats an invalid UTF-8 binary name as unset" do
      assert :re.run("abbc", "(?<foo>b+)", [{:capture, [<<255>>], :binary}]) == {:match, [""]}
    end

    test "resolves a duplicate name to the first set group" do
      assert :re.run("b", "(?<n>a)?(?<n>b)?", [:dupnames, {:capture, [:n]}]) ==
               {:match, [{0, 1}]}
    end

    test "returns bare match with an empty capture list" do
      assert :re.run("abbc", "a(b+)", [{:capture, []}]) == :match
    end

    test "keeps trailing unset groups with a capture list" do
      assert :re.run("a", "(a)(b)?", [{:capture, [1, 2]}]) == {:match, [{0, 1}, {-1, 0}]}
    end

    test "returns nomatch with a capture spec" do
      assert :re.run("z", "a", [{:capture, :first, :binary}]) == :nomatch
    end

    test "uses the last capture option" do
      assert :re.run("a", "a", [{:capture, :none}, {:capture, :first}]) == {:match, [{0, 1}]}
    end

    test "keeps the capture type of an earlier capture option in a global run" do
      calls = [
        {[{:capture, :all, :list}, {:capture, :all}], ~c"a"},
        {[{:capture, :all, :binary}, {:capture, :first}, {:capture, :all}], "a"},
        {[{:capture, :all, :binary}, {:capture, :all, :list}, {:capture, :first}], ~c"a"},
        {[{:capture, :all, :binary}, {:capture, :first, :index}, {:capture, :all}], {0, 1}}
      ]

      for {capture_opts, expected} <- calls do
        assert :re.run("ab", "a", [:global | capture_opts]) == {:match, [[expected]]}
      end
    end

    test "keeps the capture type of an earlier capture option with char data in unicode mode" do
      {:ok, compiled} = :re.compile("a", [:unicode])

      calls = [
        {~c"ab", "a", [:unicode, {:capture, :all, :binary}, {:capture, :all}]},
        {"ab", ~c"a", [:unicode, {:capture, :all, :binary}, {:capture, :all}]},
        {~c"ab", compiled, [{:capture, :all, :binary}, {:capture, :all}]},
        {~c"ab", "a", [:unicode, {:capture, :bogus, :binary}, {:capture, :all}]}
      ]

      for {subject, pattern, opts} <- calls do
        assert :re.run(subject, pattern, opts) == {:match, ["a"]}
      end
    end

    test "ignores the capture type of an earlier capture option in other runs" do
      {:ok, compiled} = :re.compile("a", [:unicode])

      calls = [
        {"ab", "a", [{:capture, :all, :list}, {:capture, :all}]},
        {~c"ab", "a", [{:capture, :all, :list}, {:capture, :all}]},
        {"ab", "a", [:unicode, {:capture, :all, :list}, {:capture, :all}]},
        {"ab", compiled, [{:capture, :all, :list}, {:capture, :all}]}
      ]

      for {subject, pattern, opts} <- calls do
        assert :re.run(subject, pattern, opts) == {:match, [{0, 1}]}
      end
    end

    test "takes a bad capture type of an earlier capture option as index with char data in unicode mode" do
      opts = [:unicode, {:capture, :all, :bogus}, {:capture, :all}]

      assert :re.run(~c"ab", "a", opts) == {:match, [{0, 1}]}
    end

    test "applies the capture spec to a compiled pattern" do
      {:ok, compiled} = :re.compile("a(b+)")

      assert :re.run("abbc", compiled, [{:capture, :all_but_first, :binary}]) ==
               {:match, ["bb"]}
    end

    test "starts matching at the offset" do
      assert :re.run("abab", "ab", [{:offset, 1}]) == {:match, [{2, 2}]}
    end

    test "matches an empty pattern at the end offset" do
      assert :re.run("ab", "", [{:offset, 2}]) == {:match, [{2, 0}]}
    end

    test "uses the last offset option" do
      assert :re.run("aba", "a", [{:offset, 1}, {:offset, 0}]) == {:match, [{0, 1}]}
    end

    test "^ doesn't match at the offset" do
      assert :re.run("ab", "^b", [{:offset, 1}]) == :nomatch
    end

    test "^ matches after a newline before the offset with multiline" do
      assert :re.run("ab\ncd", "^c", [{:offset, 3}, :multiline]) == {:match, [{3, 1}]}
    end

    test "\\A doesn't match at the offset" do
      assert :re.run("aa", "\\Aa", [{:offset, 1}]) == :nomatch
    end

    test "\\G matches at the offset" do
      assert :re.run("aba", "\\Ga", [{:offset, 2}]) == {:match, [{2, 1}]}
    end

    test "a lookbehind sees before the offset" do
      assert :re.run("ab", "(?<=a)b", [{:offset, 1}]) == {:match, [{1, 1}]}
    end

    test "a lookbehind in another one sees only as far before the offset as the longest one goes back in unicode mode" do
      for {subject, pattern, offset, opts, expected} <- [
            {"abcd", "(?<=(?<=ab)c)d", 3, [], :nomatch},
            {"abcd", "(?<=(?<=ab)c)d", 3, [:anchored], :nomatch},
            {"écd", "(?<=(?<=é)c)d", 3, [], :nomatch},
            {"acd", "(?<=\\bc)d", 2, [], {:match, [{2, 1}]}},
            {"acd", "(?<=\\Bc)d", 2, [], :nomatch},
            {"acd", "(?<=(?<!a)c)d", 2, [], {:match, [{2, 1}]}},
            {"abcdabcd", "(?<=(?<=ab)c)d", 3, [], {:match, [{7, 1}]}}
          ] do
        assert {pattern, :re.run(subject, pattern, [:unicode, {:offset, offset} | opts])} ==
                 {pattern, expected}
      end

      {:ok, compiled} = :re.compile("(?<=(?<=ab)c)d", [:unicode])

      assert :re.run("abcd", compiled, [{:offset, 3}]) == :nomatch
      assert :re.run("abcd", "(*UTF)(?<=(?<=ab)c)d", [{:offset, 3}]) == :nomatch

      # Without unicode mode it sees the whole text
      assert :re.run("abcd", "(?<=(?<=ab)c)d", [{:offset, 3}]) == {:match, [{3, 1}]}
      assert :re.run("acd", "(?<=\\bc)d", [{:offset, 2}]) == :nomatch
    end

    test "a lookbehind that never runs counts as the longest one in unicode mode" do
      for {subject, pattern, offset, opts, expected} <- [
            {"abcd", "(?<=(?<=\\bb)c)d", 3, [], :nomatch},
            {"abcd", "(?<=(?<=\\bb)c)d|(*F)(?<=xy)", 3, [], {:match, [{3, 1}]}},
            {"abcd", "(?<=(?<=\\bb)c)d(?:(?<=xy)){0}", 3, [], {:match, [{3, 1}]}},
            {"abcd", "(?<=(?<=\\bb)c)d(?(DEFINE)(?<=xy))", 3, [], {:match, [{3, 1}]}}
          ] do
        assert {pattern, :re.run(subject, pattern, [:unicode, {:offset, offset} | opts])} ==
                 {pattern, expected}
      end
    end

    test "\\X counts flag halves only as far before the offset as the longest lookbehind goes back in unicode mode" do
      for {subject, pattern, offset, expected} <- [
            {"🇦🇧🇨🇩", "\\X", 4, [{4, 8}]},
            {"🇦🇧🇨🇩", "\\X", 8, [{8, 8}]},
            {"🇦🇧🇨🇩", "\\X|\\b", 4, [{4, 4}]},
            {"🇦🇧🇨🇩", "(?<=..)\\X", 8, [{8, 8}]},
            {"🇦🇧🇨🇩", "..\\X", 4, [{4, 12}]}
          ] do
        assert {pattern, :re.run(subject, pattern, [:unicode, {:offset, offset}])} ==
                 {pattern, {:match, expected}}
      end

      for {subject, pattern, offset, expected} <- [
            {"🇦🇧🇨🇩", "\\X", 4, [[{4, 8}], [{12, 4}]]},
            {"🇦🇧🇨🇩", "\\X|\\bz", 8, [[{8, 4}], [{12, 4}]]},
            {"🇦🇧🇨🇩", "\\X", 0, [[{0, 8}], [{8, 8}]]}
          ] do
        assert {pattern, :re.run(subject, pattern, [:global, :unicode, {:offset, offset}])} ==
                 {pattern, {:match, expected}}
      end
    end

    test "\\X reads on from a position inside a cluster" do
      for {subject, pattern, offset, expected} <- [
            {"👩\u200D🔬", "\\X", 4, [{4, 3}]},
            {"👩\u200D🔬", "^\\X", 0, [{0, 11}]},
            {"👩\u200D🔬", "^.\\X", 0, [{0, 7}]},
            {"👩\u200D🔬", "^..\\X", 0, [{0, 11}]},
            {"👩\u200D🔬", "(?<=.)\\X", 4, [{4, 3}]},
            {"👩\u200D🔬", "\\X|\\bz", 4, [{4, 3}]},
            {"👩🏽\u200D🔬", "^.\\X", 0, [{0, 11}]}
          ] do
        assert {pattern, :re.run(subject, pattern, [:unicode, {:offset, offset}])} ==
                 {pattern, {:match, expected}}
      end

      assert :re.run("👩\u200D🔬", ".\\X", [:global, :unicode]) == {:match, [[{0, 7}]]}
    end

    test "accepts invalid UTF-8 that a run with an offset doesn't look back to in unicode mode" do
      for {subject, pattern, offset, opts, expected} <- [
            {<<255, ?b>>, "b", 1, [], {:match, [{1, 1}]}},
            {<<255, ?b>>, "^b|\\Zq|\\zq|\\Gb|$q", 1, [], {:match, [{1, 1}]}},
            {<<255, ?b>>, "^b", 1, [:multiline], :nomatch},
            {<<255>>, "", 1, [], {:match, [{1, 0}]}},
            {<<255, "ab">>, "(?<=a)b", 2, [], {:match, [{2, 1}]}},
            {<<255, "éb">>, "(?<=é)b", 3, [], {:match, [{3, 1}]}}
          ] do
        assert {pattern, :re.run(subject, pattern, [:unicode, {:offset, offset} | opts])} ==
                 {pattern, expected}
      end

      {:ok, compiled} = :re.compile("b", [:unicode])

      assert :re.run(<<255, ?b>>, compiled, [{:offset, 1}]) == {:match, [{1, 1}]}
    end

    test "captures text after invalid UTF-8 that a run with an offset doesn't look back to in unicode mode" do
      subject = <<255, ?b>>

      assert :re.run(subject, "b", [:unicode, {:offset, 1}, {:capture, :all, :binary}]) ==
               {:match, ["b"]}

      list_opts = [:global, {:offset, 1}, {:capture, :all, :list}]
      {:ok, compiled} = :re.compile("b", [:unicode])

      assert :re.run(subject, "b", [:unicode | list_opts]) == {:match, [[~c"b"]]}
      assert :re.run(subject, compiled, list_opts) == {:match, [[~c"b"]]}
    end

    test "global accepts invalid UTF-8 that the first attempt doesn't look back to in unicode mode" do
      for {offset, expected} <- [
            {1, {:match, [[{1, 1}]]}},
            {2, :nomatch},
            {3, :nomatch}
          ] do
        assert {offset, :re.run(<<255, ?b>>, "b", [:global, :unicode, {:offset, offset}])} ==
                 {offset, expected}
      end
    end

    test "accepts invalid UTF-8 that a run with an offset doesn't look back to with a UTF verb pattern" do
      for {subject, pattern, offset, expected} <- [
            {[0xC0, 0x80], "(*UTF)x*", 2, [{2, 0}]},
            {<<0xC0, 0x80>>, "(*UTF)x*", 2, [{2, 0}]},
            {[255, ?b], "(*UTF)b", 1, [{1, 1}]}
          ] do
        {:ok, compiled} = :re.compile(pattern)

        assert :re.run(subject, pattern, [{:offset, offset}]) == {:match, expected}
        assert :re.run(subject, compiled, [{:offset, offset}]) == {:match, expected}
      end
    end

    test "global looks back at invalid UTF-8 before the offset after the first attempt in unicode mode" do
      for {subject, pattern, offset, expected} <- [
            {<<255, "abcd">>, "(?<=(?<=ab)c)d|", 4, [[{4, 0}], [{4, 1}], [{5, 0}]]},
            {<<255, "abcd">>, "(?<=(?<=ab)c)d|$", 4, [[{5, 0}], [{4, 1}]]},
            {<<255, "ab">>, "(?<=(?<=(.))a)b|", 2, [[{2, 0}], [{2, 1}, {0, 1}], [{3, 0}]]}
          ] do
        assert {pattern, :re.run(subject, pattern, [:global, :unicode, {:offset, offset}])} ==
                 {pattern, {:match, expected}}
      end
    end

    test "global captures invalid UTF-8 before the offset in unicode mode" do
      one_character = "(?<=(?<=(.))a)b|"
      two_characters = "(?<=(?<=(..))a)b|"

      # The subject, the offset, the pattern, the capture type, and what the group in the
      # lookbehind captures
      for {subject, offset, pattern, type, captured} <- [
            {<<255, "ab">>, 2, one_character, :binary, <<255>>},
            {<<255, "ab">>, 2, one_character, :list, {:error, [], <<255>>}},
            {<<0xC3, "ab">>, 2, one_character, :list, {:incomplete, [], <<0xC3>>}},
            {<<0xC0, "ab">>, 2, one_character, :list, {:incomplete, [], <<0xC0>>}},
            {<<255, "éab">>, 4, two_characters, :binary, <<255, "é">>},
            {<<255, "éab">>, 4, two_characters, :list, {:error, [], <<255, "é">>}}
          ] do
        result =
          :re.run(subject, pattern, [
            :global,
            :unicode,
            {:offset, offset},
            {:capture, :all, type}
          ])

        {empty, b} = if type == :binary, do: {"", "b"}, else: {~c"", ~c"b"}

        assert result == {:match, [[empty], [b, captured], [empty]]}
      end
    end

    test "global captures invalid UTF-8 before the offset with a UTF verb pattern" do
      pattern = "(*UTF)(?<=(?<=(.))a)b|"

      for subject <- [[255, ?a, ?b], <<255, "ab">>] do
        assert :re.run(subject, pattern, [:global, {:offset, 2}, {:capture, :all, :binary}]) ==
                 {:match, [[""], ["b", <<255>>], [""]]}

        assert :re.run(subject, pattern, [:global, {:offset, 2}, {:capture, :all, :list}]) ==
                 {:match, [[~c""], [~c"b", [255]], [~c""]]}
      end
    end

    test "offset counts bytes in unicode mode" do
      assert :re.run("éb", "b", [:unicode, {:offset, 2}]) == {:match, [{2, 1}]}
    end

    test "offset counts bytes past the first 64 characters in unicode mode" do
      subject = String.duplicate("é", 100) <> "b"

      assert :re.run(subject, "b", [:unicode, {:offset, 200}]) == {:match, [{200, 1}]}
    end

    test "offset counts bytes of a char data list subject in unicode mode" do
      assert :re.run(["é", "b"], "b", [:unicode, {:offset, 2}]) == {:match, [{2, 1}]}
    end

    test "matches the same unicode subject at successive offsets" do
      subject = String.duplicate("é", 100)

      assert :re.run(subject, "é", [:unicode, {:offset, 100}]) == {:match, [{100, 2}]}
      assert :re.run(subject, "é", [:unicode, {:offset, 4}]) == {:match, [{4, 2}]}
      assert :re.run(subject, "é", [:unicode, {:offset, 198}]) == {:match, [{198, 2}]}
    end

    test "anchored pins the match to the offset" do
      assert :re.run("abb", "b", [:anchored, {:offset, 1}]) == {:match, [{1, 1}]}
    end

    test "notbol makes ^ fail at the subject start" do
      assert :re.run("ab", "^a", [:notbol]) == :nomatch
    end

    test "notbol keeps ^ matching after an internal newline" do
      assert :re.run("a\nb", "^b", [:multiline, :notbol]) == {:match, [{2, 1}]}
    end

    test "notbol doesn't affect \\A" do
      assert :re.run("ab", "\\Aa", [:notbol]) == {:match, [{0, 1}]}
    end

    test "notbol works with a compiled pattern" do
      {:ok, compiled} = :re.compile("^a")

      assert :re.run("ab", compiled, [:notbol]) == :nomatch
    end

    test "noteol makes $ fail at the subject end" do
      assert :re.run("ab", "b$", [:noteol]) == :nomatch
    end

    test "noteol makes $ fail before a final newline" do
      assert :re.run("ab\n", "b$", [:noteol]) == :nomatch
    end

    test "noteol keeps $ matching before an internal newline" do
      assert :re.run("a\nb", "a$", [:multiline, :noteol]) == {:match, [{0, 1}]}
    end

    test "noteol doesn't affect \\z" do
      assert :re.run("ab", "b\\z", [:noteol]) == {:match, [{1, 1}]}
    end

    test "multiline $ matches between CR and LF under the anycrlf convention" do
      assert :re.run("a\r\nb", "\\r$", [:multiline, {:newline, :anycrlf}]) == {:match, [{1, 1}]}
    end

    test "multiline $ matches between CR and LF under the anycrlf convention when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)\\r$", [:multiline, {:newline, :anycrlf}]) ==
               {:match, [{1, 1}]}
    end

    test "multiline $ does not match between CR and LF under the crlf convention" do
      assert :re.run("a\r\nb", "\\r$", [:multiline, {:newline, :crlf}]) == :nomatch
    end

    test "multiline $ does not match between CR and LF under the crlf convention when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)\\r$", [:multiline, {:newline, :crlf}]) ==
               :nomatch
    end

    test "multiline ^ does not match after a newline at the subject end" do
      assert :re.run("a\nb\n", "^", [:global, :multiline]) == {:match, [[{0, 0}], [{2, 0}]]}
    end

    test "multiline ^ does not match after a newline at the subject end when interpreted" do
      assert :re.run("a\nb\n", "(*LIMIT_MATCH=1000)^", [:global, :multiline]) ==
               {:match, [[{0, 0}], [{2, 0}]]}
    end

    test "multiline ^ matches between CR and LF under the anycrlf convention" do
      assert :re.run("a\r\nb", "\\r^\\nb", [:multiline, {:newline, :anycrlf}]) ==
               {:match, [{1, 3}]}
    end

    test "multiline ^ matches between CR and LF under the anycrlf convention when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)\\r^\\nb", [:multiline, {:newline, :anycrlf}]) ==
               {:match, [{1, 3}]}
    end

    test "does not start a match between CR and LF under the crlf convention" do
      assert :re.run("a\r\nb", "[^a]b", [{:newline, :crlf}]) == :nomatch
    end

    test "does not start a match between CR and LF under the crlf convention when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)[^a]b", [{:newline, :crlf}]) == :nomatch
    end

    test "starts a match between CR and LF at the offset" do
      assert :re.run("a\r\nb", "[^a]b", [{:newline, :crlf}, {:offset, 2}]) == {:match, [{2, 2}]}
    end

    test "starts a match between CR and LF at the offset when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)[^a]b", [{:newline, :crlf}, {:offset, 2}]) ==
               {:match, [{2, 2}]}
    end

    test "starts a match between CR and LF for an explicit newline" do
      assert :re.run("a\r\nb", "\\nb", [{:newline, :crlf}]) == {:match, [{2, 2}]}
    end

    test "starts a match between CR and LF for an explicit newline when interpreted" do
      assert :re.run("a\r\nb", "(*LIMIT_MATCH=1000)\\nb", [{:newline, :crlf}]) ==
               {:match, [{2, 2}]}
    end

    test ". stops before CRLF under the crlf convention" do
      assert :re.run("ab\r\nc", "a.*", [{:newline, :crlf}]) == {:match, [{0, 2}]}
    end

    test ". stops before CRLF under the crlf convention when interpreted" do
      assert :re.run("ab\r\nc", "(*LIMIT_MATCH=1000)a.*", [{:newline, :crlf}]) ==
               {:match, [{0, 2}]}
    end

    test "\\N stops before CRLF under the crlf convention" do
      assert :re.run("ab\r\nc", "a\\N+", [{:newline, :crlf}]) == {:match, [{0, 2}]}
    end

    test "\\N stops before CRLF under the crlf convention when interpreted" do
      assert :re.run("ab\r\nc", "(*LIMIT_MATCH=1000)a\\N+", [{:newline, :crlf}]) ==
               {:match, [{0, 2}]}
    end

    test "\\R never gives back the LF of a CRLF" do
      assert :re.run("\r\n", "\\R\\n") == :nomatch
    end

    test "\\R never gives back the LF of a CRLF when interpreted" do
      assert :re.run("\r\n", "(*LIMIT_MATCH=1000)\\R\\n") == :nomatch
    end

    test "notempty backtracks to a non-empty match" do
      assert :re.run("a", "|a", [:notempty]) == {:match, [{0, 1}]}
    end

    test "notempty rejects empty matches at every position" do
      assert :re.run("b", "a*", [:notempty]) == :nomatch
    end

    test "notempty scans past rejected empty matches" do
      assert :re.run("ba", "a*", [:notempty]) == {:match, [{1, 1}]}
    end

    test "notempty_atstart rejects an empty match at the start position" do
      assert :re.run("ba", "a*", [:notempty_atstart]) == {:match, [{1, 1}]}
    end

    test "notempty_atstart allows an empty match past the offset" do
      assert :re.run("ba", "b*", [:notempty_atstart, {:offset, 1}]) == {:match, [{2, 0}]}
    end

    test "notempty rejects an empty match reported after \\K" do
      assert :re.run("aa", "a\\K", [:notempty]) == :nomatch
    end

    # PCRE2 makes the last repeat possessive. Without that it fails with an internal error here.
    test "notempty rejects an empty match before a repeat that PCRE2 makes possessive" do
      assert :re.run("aa", "(a\\K|b)(?=(?1))a?", [:notempty]) == :nomatch
    end

    test "notempty_atstart allows an empty match reported past the offset after \\K" do
      assert :re.run("aa", "a\\K", [:notempty_atstart]) == {:match, [{1, 0}]}
    end

    test "(*NOTEMPTY) scans past rejected empty matches" do
      assert :re.run("ba", "(*NOTEMPTY)a*") == {:match, [{1, 1}]}
    end

    test "(*NOTEMPTY_ATSTART) rejects an empty match at the start position" do
      assert :re.run("ba", "(*NOTEMPTY_ATSTART)a*") == {:match, [{1, 1}]}
    end

    test "notempty backtracks from an empty match that (*ACCEPT) ends" do
      assert :re.run("b", "(*ACCEPT)a|b", [:anchored, :notempty]) == {:match, [{0, 1}]}
    end

    test "firstline rejects a match past the first newline" do
      assert :re.run("a\nb", "b", [:firstline]) == :nomatch
    end

    test "firstline allows a match before the first newline" do
      assert :re.run("ab\ncd", "b", [:firstline]) == {:match, [{1, 1}]}
    end

    test "firstline allows a match crossing the first newline" do
      assert :re.run("ab\ncd", "b\\nc", [:firstline]) == {:match, [{1, 3}]}
    end

    test "firstline uses the newline convention" do
      assert :re.run("a\rb", "b", [:firstline, {:newline, :anycrlf}]) == :nomatch
    end

    test "firstline counts newlines from the offset" do
      assert :re.run("a\nb", "b", [:firstline, {:offset, 2}]) == {:match, [{2, 1}]}
    end

    test "global firstline looks up the first newline once per run" do
      subject = String.duplicate("a", 300)
      expected = for k <- 0..299, do: [{k, 1}]

      assert :re.run(subject, "a", [:global, :firstline]) == {:match, expected}
    end

    test "global firstline looks up the newline again past a crossing match" do
      assert :re.run("a\nab\nb", "a\na|b", [:global, :firstline]) ==
               {:match, [[{0, 3}], [{3, 1}]]}
    end

    test "global firstline looks up the newline again for a retry past it" do
      assert :re.run("a\nb\nb", "a\\n\\K|b", [:global, :firstline]) ==
               {:match, [[{2, 0}], [{2, 1}]]}
    end

    test "global \\X segments the subject once per run" do
      subject = String.duplicate("é", 300)
      expected = for k <- 0..299, do: [{2 * k, 2}]

      assert :re.run(subject, "\\X", [:global, :unicode]) == {:match, expected}
    end

    test "global \\X segments the subject once per run with empty matches" do
      subject = String.duplicate("é", 50)
      expected = for k <- 0..49, do: [{2 * k, 0}]

      assert :re.run(subject, "(?=\\X)", [:global, :unicode]) == {:match, expected}
    end

    test "matches the same binary subject in byte mode after unicode mode" do
      subject = String.duplicate("é", 40)

      assert :re.run(subject, ".", [:unicode, {:capture, :first, :binary}]) == {:match, ["é"]}
      assert :re.run(subject, ".", [{:capture, :first, :binary}]) == {:match, [<<0xC3>>]}
    end

    test "matches the same binary subject in unicode mode after byte mode" do
      subject = String.duplicate("é", 40)

      assert :re.run(subject, ".", [{:capture, :first, :binary}]) == {:match, [<<0xC3>>]}
      assert :re.run(subject, ".", [:unicode, {:capture, :first, :binary}]) == {:match, ["é"]}
    end

    test "raises on the same invalid UTF-8 binary subject again in unicode mode" do
      {:ok, compiled} = :re.compile("a", [:unicode])
      subject = :binary.copy(<<255>>, 64)

      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, compiled, [])
      end

      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, compiled, [])
      end
    end

    test "compile-time firstline pattern applies when running" do
      {:ok, compiled} = :re.compile("b", [:firstline])

      assert :re.run("a\nb", compiled, []) == :nomatch
    end

    test "global collects successive matches" do
      assert :re.run("abab", "a", [:global]) == {:match, [[{0, 1}], [{2, 1}]]}
    end

    test "global collects captures per match" do
      assert :re.run("abab", "a(b)", [:global]) ==
               {:match, [[{0, 2}, {1, 1}], [{2, 2}, {3, 1}]]}
    end

    test "global truncates trailing unset groups per match" do
      assert :re.run("aba", "a(b)?", [:global]) == {:match, [[{0, 2}, {1, 1}], [{2, 1}]]}
    end

    test "global advances past an empty match" do
      assert :re.run("ab", "a*", [:global]) == {:match, [[{0, 1}], [{1, 0}], [{2, 0}]]}
    end

    test "global reports a successful anchored retry after an empty match" do
      assert :re.run("a", "|a", [:global]) == {:match, [[{0, 0}], [{0, 1}], [{1, 0}]]}
    end

    test "global matches once on an empty subject" do
      assert :re.run("", "", [:global]) == {:match, [[{0, 0}]]}
    end

    test "global continues at the previous match end" do
      assert :re.run("abab", "a\\Kb", [:global]) == {:match, [[{1, 1}], [{3, 1}]]}
    end

    test "global advances over a CRLF pair as one newline" do
      assert :re.run("\r\n", "", [:global, {:newline, :crlf}]) == {:match, [[{0, 0}], [{2, 0}]]}
    end

    test "global advances over a whole character in unicode mode" do
      assert :re.run("😀", "x*", [:global, :unicode]) == {:match, [[{0, 0}], [{4, 0}]]}
    end

    test "global doesn't match inside a character in unicode mode" do
      assert :re.run("b😀", "(?<!b)", [:global, :unicode]) == {:match, [[{0, 0}], [{5, 0}]]}
    end

    test "global advances over one byte after an empty match when only a UTF verb turns unicode mode on" do
      {:ok, compiled} = :re.compile("(*UTF)x*")

      for pattern <- ["(*UTF)x*", "(*UTF8)x*", compiled] do
        assert :re.run("é", pattern, [:global]) == {:match, [[{0, 0}], [{1, 0}], [{2, 0}]]}
      end

      assert :re.run("😀", "(*UTF)x*", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}], [{2, 0}], [{3, 0}], [{4, 0}]]}

      assert :re.run("éa", "(*UTF)a|", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}], [{2, 1}], [{3, 0}]]}
    end

    test "global reads a list subject as UTF-8 bytes when only a UTF verb turns unicode mode on" do
      bytes = [0xC3, 0xA9]
      {:ok, compiled} = :re.compile("(*UTF).")

      for pattern <- ["(*UTF).", compiled] do
        assert :re.run(bytes, pattern, [:global, {:capture, :all, :list}]) == {:match, [[bytes]]}
      end

      assert :re.run(bytes, "(*UTF)x*", [:global]) == {:match, [[{0, 0}], [{1, 0}], [{2, 0}]]}
    end

    test "global advances over a whole character with a UTF verb and the unicode option" do
      assert :re.run("é", "(*UTF)x*", [:global, :unicode]) == {:match, [[{0, 0}], [{2, 0}]]}
    end

    test "global advances over a CRLF pair as one newline with a UTF verb" do
      assert :re.run("é\r\na", "(*UTF)(*CRLF)x*", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}], [{2, 0}], [{4, 0}], [{5, 0}]]}
    end

    test "global matches from inside a character with a UTF verb" do
      assert :re.run("é", "(*UTF)x*|[\\x{80}-\\x{bf}]", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}], [{1, 1}], [{2, 0}]]}

      assert :re.run("é", "(*UTF)\\Gx*", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}], [{2, 0}]]}

      assert :re.run("aé", "(*UTF)(?<=(.))|x*", [:global]) ==
               {:match, [[{0, 0}], [{1, 0}, {0, 1}], [{2, 0}, {1, 2}], [{3, 0}, {1, 2}]]}
    end

    test "global captures a part of a character with a UTF verb" do
      assert :re.run("é", "(*UTF)(?=(.))|x*", [:global]) ==
               {:match, [[{0, 0}, {0, 2}], [{1, 0}, {1, 1}], [{2, 0}]]}

      assert :re.run("é", "(*UTF)(?=(.))|x*", [:global, {:capture, [1], :binary}]) ==
               {:match, [["é"], [<<169>>], [""]]}
    end

    test "global skips the starts inside a character with a UTF verb when it's known what a match starts with" do
      assert :re.run("é", "(*UTF)(?=\\W)", [:global]) == {:match, [[{0, 0}]]}
    end

    test "global reports byte offsets of captures before the match start in unicode mode" do
      assert :re.run("aé😀b", "(?<=(é😀))b|é", [:global, :unicode]) ==
               {:match, [[{1, 2}], [{7, 1}, {1, 6}]]}
    end

    test "global reports byte offsets inside characters in unicode mode" do
      assert :re.run("a😀b", "(\\C)(\\C)", [:global, :unicode]) ==
               {:match,
                [
                  [{0, 2}, {0, 1}, {1, 1}],
                  [{2, 2}, {2, 1}, {3, 1}],
                  [{4, 2}, {4, 1}, {5, 1}]
                ]}
    end

    test "global returns the bytes of parts of characters with the binary type in unicode mode" do
      assert :re.run("a😀b", "(\\C)(\\C)", [:global, :unicode, {:capture, :all, :binary}]) ==
               {:match,
                [
                  [<<97, 240>>, <<97>>, <<240>>],
                  [<<159, 152>>, <<159>>, <<152>>],
                  [<<128, 98>>, <<128>>, <<98>>]
                ]}
    end

    test "global returns the span of a capture with a negative length" do
      assert :re.run("éx", "^\\C(.*)\\1{0,3}éx", [:global, :unicode, :caseless]) ==
               {:match, [[{0, 3}, {1, -1}]]}
    end

    test "raises MatchError on a capture with a negative length with the binary and list types" do
      for type <- [:binary, :list] do
        opts = [:global, :unicode, :caseless, {:capture, [1], type}]

        assert_error MatchError,
                     "no match of right hand side value:\n\n    \"éx\"\n",
                     fn -> :re.run("éx", "^\\C(.*)\\1{0,3}éx", opts) end
      end
    end

    test "raises the raw badmatch reason on a capture with a negative length with the binary and list types" do
      for type <- [:binary, :list] do
        opts = [:global, :unicode, :caseless, {:capture, [1], type}]

        assert catch_error(:re.run("éx", "^\\C(.*)\\1{0,3}éx", opts)) == {:badmatch, "éx"}
      end
    end

    test "raises plain ArgumentError on a capture with a negative length with the list type when only a UTF verb turns unicode mode on" do
      opts = [:global, :caseless, {:capture, [1], :list}]

      assert_error ArgumentError, "argument error", fn ->
        :re.run("éx", "(*UTF)^\\C(.*)\\1{0,3}éx", opts)
      end
    end

    test "global returns tuples for parts of characters with the list type in unicode mode" do
      assert :re.run("a😀b", "(\\C)(\\C)", [:global, :unicode, {:capture, :all, :list}]) ==
               {:match,
                [
                  [{:incomplete, ~c"a", <<240>>}, ~c"a", {:incomplete, [], <<240>>}],
                  [{:error, [], <<159, 152>>}, {:error, [], <<159>>}, {:error, [], <<152>>}],
                  [{:error, [], <<128, 98>>}, {:error, [], <<128>>}, ~c"b"]
                ]}
    end

    test "global converts byte offsets in one pass over a unicode subject" do
      subject = String.duplicate("é ", 100)
      expected = for k <- 0..99, do: [{3 * k, 2}]

      assert :re.run(subject, "é", [:global, :unicode]) == {:match, expected}
    end

    test "global converts byte offsets of a group in one pass over a unicode subject" do
      subject = String.duplicate("é ", 100)
      expected = for k <- 0..99, do: [{3 * k, 3}, {3 * k, 2}]

      assert :re.run(subject, "(é) ", [:global, :unicode]) == {:match, expected}
    end

    test "global starts at the offset" do
      assert :re.run("abab", "a", [:global, {:offset, 1}]) == {:match, [[{2, 1}]]}
    end

    test "global looks back to the subject start after the first match in unicode mode" do
      for {subject, pattern, offset, opts, expected} <- [
            {"abcd", "(?<=(?<=ab)c)d|", 3, [], {:match, [[{3, 0}], [{3, 1}], [{4, 0}]]}},
            {"acdacd cd", "(?<=\\bc)d", 2, [:ucp], {:match, [[{2, 1}], [{8, 1}]]}},
            {"abcd", "(?<=(?<=ab)c)d|abc", 0, [], {:match, [[{0, 3}], [{3, 1}]]}}
          ] do
        assert {pattern, :re.run(subject, pattern, [:global, :unicode, {:offset, offset} | opts])} ==
                 {pattern, expected}
      end
    end

    test "global retries at the offset after an empty match past it in unicode mode" do
      for {subject, pattern, offset, opts, expected} <- [
            {"abcd", "(?<=(?<=ab)c)d|$", 3, [], {:match, [[{4, 0}], [{3, 1}]]}},
            {"abcdxabcd", "(?<=(?<=ab)c)d|(?=x)", 3, [],
             {:match, [[{4, 0}], [{3, 1}], [{8, 1}]]}},
            {"acd", "(?<=\\Bc)d|$", 2, [:ucp], {:match, [[{3, 0}], [{2, 1}]]}},
            {"abcd", "(?<=(?<=(?<=a)b)c)()|(?=d)", 2, [], {:match, [[{3, 0}], [{3, 0}, {3, 0}]]}},
            {"abcdé", "(?<=(?<=ab)c)dé|$", 3, [], {:match, [[{6, 0}], [{3, 3}]]}},
            {"abcdefgh", "(?<=(?<=ab)c)de|(?=f)", 3, [], {:match, [[{5, 0}], [{3, 2}]]}},
            {"xab", "(?<=a)b\\K", 2, [], {:match, [[{3, 0}]]}},
            {"abcdy", "(?<=(?<=ab)c)d\\K|$", 3, [], {:match, [[{5, 0}], [{4, 0}]]}},
            {"abcdyx", "(?<=(?<=ab)c)d\\K|(?=x)", 3, [], {:match, [[{5, 0}], [{4, 0}], [{5, 0}]]}}
          ] do
        assert {pattern, :re.run(subject, pattern, [:global, :unicode, {:offset, offset} | opts])} ==
                 {pattern, expected}
      end
    end

    test "global returns nomatch on offset beyond the subject" do
      assert :re.run("ab", "a", [:global, {:offset, 5}]) == :nomatch
    end

    test "global returns nomatch on unicode offset beyond the subject" do
      assert :re.run("éb", "b", [:global, :unicode, {:offset, 9}]) == :nomatch
    end

    test "global returns nomatch on offset beyond a subject that isn't valid UTF-8" do
      {:ok, compiled_utf_verb} = :re.compile("(*UTF).")
      {:ok, compiled_unicode} = :re.compile(".", [:unicode])

      calls = [
        {[0xE9], "(*UTF).", []},
        {[0xE9], compiled_utf_verb, []},
        {<<0xE9>>, "(*UTF).", []},
        {<<0xE9>>, compiled_utf_verb, []},
        {<<0xE9>>, ".", [:unicode]},
        {<<0xE9>>, compiled_unicode, []}
      ]

      for {subject, pattern, opts} <- calls do
        assert :re.run(subject, pattern, [:global, {:offset, 5} | opts]) == :nomatch
      end
    end

    test "global matches at the end of a list subject with a UTF verb" do
      assert :re.run([0xC3, 0xA9], "(*UTF)x*", [:global, {:offset, 2}]) == {:match, [[{2, 0}]]}
    end

    test "global returns nomatch on offset beyond the subject with an invalid capture list" do
      for value_spec <- [[[]], [-1], [1 | 2]] do
        assert :re.run("a", "a", [:global, {:offset, 5}, {:capture, value_spec}]) == :nomatch
      end
    end

    test "global anchored continues while matches are adjacent" do
      assert :re.run("aab", "a", [:anchored, :global]) == {:match, [[{0, 1}], [{1, 1}]]}
    end

    test "global anchored stops at the first failed position" do
      assert :re.run("aba", "a", [:anchored, :global]) == {:match, [[{0, 1}]]}
    end

    test "global applies scan flags to every attempt" do
      assert :re.run("ab", "a*", [:global, :notempty]) == {:match, [[{0, 1}]]}
    end

    test "global finds every empty match reported after \\K" do
      assert :re.run("aaaa", "a\\K", [:global]) ==
               {:match, [[{1, 0}], [{2, 0}], [{3, 0}], [{4, 0}]]}
    end

    test "global advances over a CRLF pair after an empty match reported after \\K" do
      assert :re.run("aa\r\n", "a?\\K", [:global, {:newline, :crlf}]) ==
               {:match, [[{1, 0}], [{2, 0}], [{4, 0}]]}
    end

    test "global moves on by the length of a retry reported later after \\K" do
      assert :re.run("ab", "|a\\Kb", [:global]) ==
               {:match, [[{0, 0}], [{1, 1}], [{1, 0}], [{2, 0}]]}
    end

    test "global compares a match found again by the captures the capture option selects" do
      pattern = "(?<x>a)\\K|(?=b)"

      assert :re.run("ab", pattern, [:global]) == {:match, [[{1, 0}, {0, 1}], [{1, 0}]]}

      assert :re.run("ab", pattern, [:global, {:capture, :first}]) == {:match, [[{1, 0}]]}

      assert :re.run("ab", pattern, [:global, {:capture, :all_but_first}]) ==
               {:match, [[{0, 1}], []]}

      assert :re.run("ab", pattern, [:global, {:capture, [0]}]) == {:match, [[{1, 0}]]}

      assert :re.run("ab", pattern, [:global, {:capture, [1]}]) == {:match, [[{0, 1}], [{-1, 0}]]}

      assert :re.run("ab", pattern, [:global, {:capture, [5]}]) == {:match, [[{-1, 0}]]}

      assert :re.run("ab", pattern, [:global, {:capture, :all_names}]) ==
               {:match, [[{0, 1}], [{-1, 0}]]}
    end

    test "global returns nomatch without a match" do
      assert :re.run("ab", "x", [:global]) == :nomatch
    end

    test "global shapes binary captures per match" do
      assert :re.run("abab", "a(b)", [:global, {:capture, :all_but_first, :binary}]) ==
               {:match, [["b"], ["b"]]}
    end

    test "global returns bare match with the none spec" do
      assert :re.run("aa", "a", [:global, {:capture, :none}]) == :match
    end

    test "global works with a compiled pattern" do
      {:ok, compiled} = :re.compile("a")

      assert :re.run("aba", compiled, [:global]) == {:match, [[{0, 1}], [{2, 1}]]}
    end

    test "an exceeded match limit reports nomatch" do
      assert :re.run("a", "a", [{:match_limit, 0}]) == :nomatch
    end

    test "matches within the match limit" do
      assert :re.run("a", "a", [{:match_limit, 100}]) == {:match, [{0, 1}]}
    end

    test "the match limit stops runaway backtracking" do
      assert :re.run("aaaaaaaaaax", "(a+)+b", [{:match_limit, 1}]) == :nomatch
    end

    test "an exceeded recursion limit reports nomatch" do
      assert :re.run("a", "a", [{:match_limit_recursion, 0}]) == :nomatch
    end

    test "matches within the recursion limit" do
      assert :re.run("a", "a", [{:match_limit_recursion, 100}]) == {:match, [{0, 1}]}
    end

    test "match limit works with a compiled pattern" do
      {:ok, compiled} = :re.compile("(a+)+b")

      assert :re.run("aaaaaaaaaax", compiled, [{:match_limit, 1}]) == :nomatch
    end

    test "the match limit counts from zero at each start position" do
      assert :re.run("aaaaab", "(*NO_START_OPT)b", [{:match_limit, 2}]) == {:match, [{5, 1}]}
      assert :re.run("aaaaab", "(*NO_START_OPT)b", [{:match_limit, 1}]) == :nomatch
    end

    test "the lowest match limits that a pattern matches with" do
      subject = String.duplicate("a", 50) <> "b"

      for {pattern, limit} <- [
            {"a{10}b(*THEN)", 3},
            {"a+?b(*THEN)", 53},
            {"[a-c]*b(*THEN)", 5},
            {"(a)*b(*THEN)", 105},
            {"(?:ab|a)*b(*THEN)", 159},
            {"x|y|a+b(*THEN)", 6},
            {"(a)\\1*b(*THEN)", 5}
          ] do
        {:ok, compiled} = :re.compile("(*NO_AUTO_POSSESS)" <> pattern, [:no_start_optimize])

        assert {:match, _captured} =
                 :re.run(subject, compiled, [:report_errors, {:match_limit, limit}])

        assert :re.run(subject, compiled, [:report_errors, {:match_limit, limit - 1}]) ==
                 {:error, :match_limit}

        assert :re.run(subject, compiled, [{:match_limit, limit - 1}]) == :nomatch
      end
    end

    test "long repeats of a single character stay within the limits" do
      letters = String.duplicate("a", 20_000)

      for {subject, pattern, opts, expected} <- [
            {letters <> "b", "a*b(*THEN)", [], [{0, 20_001}]},
            {letters <> "b", "a{600}b(*THEN)", [], [{19_400, 601}]},
            {letters <> "b", ".*b\\K$", [], [{20_001, 0}]},
            {letters <> "b", ".*b", [:unicode, :ucp], [{0, 20_001}]},
            {letters <> "b", ".*?b", [:unicode, :ucp], [{0, 20_001}]},
            {letters <> "@" <> letters, "\\w+@\\w+", [:unicode, :ucp], [{0, 40_001}]},
            {letters, ".*\\X", [], [{0, 20_000}]},
            {String.duplicate("😀", 5_000) <> "b", "😀*b", [:unicode, :ucp], [{0, 20_001}]},
            {letters <> "b", "(a)\\1*b", [:ucp], [{0, 20_001}, {0, 1}]},
            {letters <> " " <> letters, "^(\\w+) (?1)$", [], [{0, 40_001}, {0, 20_000}]}
          ] do
        assert :re.run(subject, pattern, opts) == {:match, expected}
        assert :re.run(subject, pattern, [:report_errors | opts]) == {:match, expected}
      end
    end

    test "a pattern isn't searched for in a text without a character that it needs" do
      run_with_limit = fn subject, pattern, opts ->
        :re.run(subject, pattern, opts ++ [:report_errors, {:match_limit, 1}])
      end

      assert run_with_limit.("aaaa", "\\w+@", []) == :nomatch
      assert run_with_limit.("aaaB", "a+b", []) == :nomatch
      assert run_with_limit.("aaab", "a+c", [:caseless]) == :nomatch
      assert run_with_limit.("aaab", "a+(?i)c", [:unicode]) == :nomatch
      assert run_with_limit.("aa@", "\\w+@", []) == {:error, :match_limit}
      assert run_with_limit.("aaaB", "a+b", [:caseless]) == {:error, :match_limit}
      assert run_with_limit.("aaaa", "\\w+@", [:no_start_optimize]) == {:error, :match_limit}
      assert run_with_limit.("aaaa", "(*NO_START_OPT)\\w+@", []) == {:error, :match_limit}

      # A limited repeat counts too
      letters = String.duplicate("a", 60)
      opts = [:report_errors, {:match_limit, 1_000}]

      assert :re.run(letters, "(\\w{1,9}){1,9}@", opts) == :nomatch

      assert run_with_limit.("aaaa", "(a?){20}@", []) == :nomatch

      # An anchored run doesn't look for it in a long text
      text = String.duplicate("a", 4_999)

      assert run_with_limit.(text, "\\w+@", [:anchored]) == :nomatch
      assert run_with_limit.(text <> "a", "\\w+@", [:anchored]) == {:error, :match_limit}
      assert run_with_limit.(text <> "a", "\\w+@", []) == :nomatch
    end

    test "a start where no match can begin doesn't count towards a match limit" do
      for {subject, pattern, opts} <- [
            {"eb", "a", [{:match_limit, 0}]},
            {"eb", "a", [{:match_limit, 1}]},
            {"eb", "a", [{:match_limit, 2}]},
            {"eb", "a", [{:match_limit_recursion, 0}]},
            {"eb", "a", [:anchored, {:match_limit, 0}]},
            {"eb", "a", [:global, {:match_limit, 0}]},
            {"eb", "a", [:firstline, {:match_limit, 0}]},
            {"eb", "ab", [{:match_limit, 0}]},
            {"eb", "a|c", [{:match_limit, 0}]},
            {"eb", "(a)", [{:match_limit, 0}]},
            {"eb", "\\d", [{:match_limit, 0}]},
            {"eb", "[xyz]", [{:match_limit, 0}]},
            {"eb", "(?i)A", [{:match_limit, 0}]},
            {"eb", "^a", [{:match_limit, 0}]},
            {"eb", "^b", [{:match_limit, 0}]},
            {"ab", "^c", [{:offset, 1}, {:match_limit, 0}]},
            {"eb", "\\Ab", [{:match_limit, 0}]},
            {"eb", "(?i)^a", [{:match_limit, 0}]},
            {"eb", "\\Kx", [{:match_limit, 0}]},
            {"eb", "(?:a|c)?d", [{:match_limit, 0}]},
            {"eb", "(-?)\\d", [{:match_limit, 0}]},
            {"eb", "(*LIMIT_MATCH=0)a", []},
            {"e1", "^\\d+$", [{:match_limit, 0}]},
            {"éb", "a", [:unicode, {:match_limit, 0}]},
            {"e", "ab", [{:match_limit, 0}]},
            {"e", "[^\\D1]", [{:match_limit, 0}]},
            {"e", "[^\\w\\s]", [{:match_limit, 0}]},
            {"é", "[^\\S\\n]", [:unicode, {:match_limit, 0}]},
            {"é", "\\d", [:unicode, {:match_limit, 0}]},
            {"é", "\\R", [:unicode, {:match_limit, 0}]},
            {"é", "[a-c]", [:unicode, :caseless, {:match_limit, 0}]},
            {"ey", "(?:(?=x)x|z)y", [{:match_limit, 0}]},
            {"ey", "(?=x)(?i:X)y", [{:match_limit, 0}]},
            {"e", "(?=[ab])(?:\\d|x)", [{:match_limit, 0}]},
            {"e1", "(?=.)\\s\\d", [{:match_limit, 0}]},
            {"e", "(?=a)\\s+", [{:match_limit, 0}]},
            {"1", "(?=ab)\\d{2}", [{:match_limit, 0}]},
            {"e", "\\b(?=a)\\s+", [{:match_limit, 0}]},
            {"az", "(?=b)()a(?!(?-i))\\1?z", [{:match_limit, 0}]},
            {"az", "(?x)(?=b)()a(?!(?x))\\1?z", [{:match_limit, 0}]},
            {"bz", "(?=b)()a(?!(?i))\\1?z", [{:match_limit, 0}]},
            {"bz", "(?=b)()a(?!(?x))\\1?z", [{:match_limit, 0}]}
          ] do
        assert {pattern, :re.run(subject, pattern, [:report_errors | opts])} ==
                 {pattern, :nomatch}
      end

      {:ok, compiled} = :re.compile("a")

      assert :re.run("eb", compiled, [:report_errors, {:match_limit, 0}]) == :nomatch
    end

    test "a start where no match can begin doesn't reach the default match limit" do
      words = "hello wonderful world and more"

      for {subject, pattern, expected, opts} <- [
            {String.duplicate("a", 30) <> "cb", "(?!(a+)+$)b", {31, 1}, []},
            {words <> " $", "(?!(?:\\w+\\s?)+$)[^\\w\\s]+", {31, 1}, []},
            {words <> " xy", "(?!(?:\\w+\\s?)+!)(?:(?=x)x|z)y", {31, 2}, []},
            {words <> " xy", "(?=(?:\\w+\\s?)+;|x)(?i:X)y", {31, 2}, []},
            {words <> " $5", "(?=(?:\\w+\\s?)+;|\\$)(?<n>\\$\\d)", {31, 2}, []},
            {words <> " 5", "(?=(?:\\w+\\s?)+;|\\s)\\s\\d", {30, 2}, []},
            {words <> " $", "(?!(?:\\w+\\s?)+$)[^\\w\\s]+", {31, 1}, [:unicode]}
          ] do
        result = :re.run(subject, pattern, [:report_errors, {:capture, :first, :index} | opts])

        assert {pattern, result} ==
                 {pattern, {:match, [expected]}}
      end
    end

    test "a start where a match may begin counts towards a match limit" do
      for {subject, pattern, opts} <- [
            {"eb", "[ab]", []},
            {"eb", "a*", []},
            {"eb", "a?b", []},
            {"eb", "(*NO_START_OPT)a", []},
            {"eb", "a", [:no_start_optimize]},
            {"\n", ".", []},
            {"a", "[^a]", []},
            {"eb", "\\d", [:ucp]},
            {"  ", "\\H", []},
            {"éĨ", "è", [:unicode]},
            {"xa", "^a|b", []},
            {"ab", "^b", [{:offset, 1}]},
            {"eb\na", "a", [:firstline]},
            {"eb", "\\A\\d", []},
            {"eb", "\\G[xyz]", []},
            {"eb", "\\K\\d", []},
            {"ae", "(?=a)\\d", []},
            {"eb", "(?i)k?[xy]", [:unicode]},
            {"", ".(*ACCEPT)", []},
            {"", "\\C", [:unicode]},
            {"a", "(?=a)\\s+", []},
            {"a", "(?=[ab])(?:\\d|x)", []},
            {"a", "(?=a)(?:b){0}\\s", []},
            {"ab", "(?=a)\\d{2}", []},
            {"e", "(?!)(?=a)\\S+", []},
            {"e", "(?=\\S)[^e]", []},
            {"ł", "[a-z]", [:unicode, :caseless]},
            {"‰", "\\R", [:unicode]},
            {"é", "[^\\s]", [:unicode]},
            {"é1", "\\S1", [:unicode]},
            {"a", "(?:(?=a)\\d)+", []},
            {"a", "(?=a|(?i)a)\\d", []},
            {"a", "(?=(*MARK:x)a)\\d", []},
            {"a", "(?m)(?=(?i)^)\\d", []},
            {"a", "(?=[ab])(?=x){0}\\d", []},
            {"b", "(?=(a|b){0}c)\\s", []},
            {"1", "(?=[ab])(?!(?i))\\d", []},
            {"1hello world", "(?=\\x00)\\d(?!(?:\\w+\\s?)+$)", []},
            {"", "(?=[\\s\\S])", []},
            {"\f", "\\R", [:bsr_anycrlf]},
            {"a", "(?=b)[a-aA]", []},
            {"x", "()\\Ka(?!)\\1?", []},
            {"c", "(?=(?<n>a)|(?<n>b))\\k<n>?c", [:dupnames]},
            {"d", String.duplicate("(?:a|b)|", 1_100) <> "c", []},
            {"c", "(?:a?|){1200}[bd]", []},
            {"1z!", "(?!(?:\\w+\\s?)+$){2}+(?=a)\\dz", []},
            {"a", "(?=(?(DEFINE)x)?a)\\d", []},
            {"a", "(?=(?(VERSION>=99)x)a)\\d", []},
            {"A", "(?=(?i:x|a){0}b)\\d", []},
            {"b", "(?=(?(?=x)c|b){0}a)\\d", []},
            {"az", "(?=b)()a(?!(?i))\\1?z", []},
            # These settings change nothing, so PCRE2 makes the lookahead a (*FAIL)
            {"bz", "(?=b)()a(?!(?-i))\\1?z", []},
            {"bz", "(?x)(?=b)()a(?!(?x))\\1?z", []},
            {"bz", "(?=b)()a(?!(?x))\\1?z", [:extended]},
            {"az", "(?=b)()a(?!(?x))\\1?z", []},
            {"az", "(?=b)()a(?!(?J))\\1?z", []},
            {"1z!", "(?=(?<!x|y){0}a)\\d(*MARK:x)(?!(?:\\w+\\s?)+$)z", []}
          ] do
        assert {pattern, :re.run(subject, pattern, [:report_errors, {:match_limit, 0} | opts])} ==
                 {pattern, {:error, :match_limit}}
      end

      opts = [:report_errors, {:match_limit, 0}, :ucp, :caseless]

      # Letters with a case variant above U+00FF
      for {byte, pattern} <- [
            {0xFF, "K"},
            {0xFF, "k"},
            {0xFF, "S"},
            {0xFF, "s"},
            {0xFF, "\\xb5"},
            {0xFF, "\\xc5"},
            {0xFF, "\\xe5"},
            {0x9E, "\\xdf"},
            {0x78, "\\xff"}
          ] do
        assert {pattern, :re.run(<<byte>>, pattern, opts)} == {pattern, {:error, :match_limit}}
      end
    end

    test "a needed character can be any case variant" do
      opts = [:unicode, :caseless]

      assert :re.run("aaK", "a+k", opts) == {:match, [{0, 3}]}
      assert :re.run("aa\u212A", "a+k", opts) == {:match, [{0, 5}]}
      assert :re.run("aak", "a+\u212A", opts) == {:match, [{0, 3}]}
      assert :re.run("aaſ", "a+S", opts) == {:match, [{0, 4}]}
      assert :re.run("aaẞ", "a+ß", opts) == {:match, [{0, 5}]}
      assert :re.run("aa\u1FD3", "a+\u0390", opts) == {:match, [{0, 5}]}
      assert :re.run("aa\u03B0", "a+\u1FE3", opts) == {:match, [{0, 4}]}
      assert :re.run("aa\uFB06", "a+\uFB05", opts) == {:match, [{0, 5}]}
    end

    test "a repeat after \\C gives back only what matched" do
      assert :re.run("🅅", "\\C\\C\\R?[^a].", [:unicode]) == :nomatch

      assert :re.run("éx", "^\\C(.*)\\1{0,3}éx", [:unicode, :caseless]) ==
               {:match, [{0, 3}, {1, -1}]}
    end

    test "doesn't start inside a character that can't start a match" do
      opts = [:unicode, :global]
      unoptimized_opts = [:no_start_optimize | opts]

      assert :re.run("€€", "\\S\\C", opts) == {:match, [[{0, 4}]]}
      assert :re.run("€€", "\\S\\C", unoptimized_opts) == {:match, [[{0, 4}], [{4, 2}]]}
      assert :re.run("€", "(?=\\S)\\C", opts) == {:match, [[{0, 1}]]}

      assert :re.run("€", "(?=\\S)\\C", unoptimized_opts) ==
               {:match, [[{0, 1}], [{1, 1}], [{2, 1}]]}

      assert :re.run("€", "\\C", opts) == {:match, [[{0, 1}], [{1, 1}], [{2, 1}]]}
    end

    test "doesn't match when fewer bytes are left than a match has characters" do
      assert :re.run("b", "(aaa|b\\1?)\\C*", [:unicode]) == :nomatch

      assert :re.run("b", "(aaa|b\\1?)\\C*", [:unicode, :no_start_optimize]) ==
               {:match, [{0, 1}, {0, 1}]}
    end

    test "doesn't match a text too short for a backreference inside its own group" do
      pattern = "(aa|b\\1?)"

      assert :re.run("b", pattern) == :nomatch
      assert :re.run("b", pattern, [:unicode]) == :nomatch
      assert :re.run("b", "(?<x>aa|b\\k<x>?)") == :nomatch
      assert :re.run("b", "(aa|b\\g{-1}?)") == :nomatch
      assert :re.run("bdb", "(aa|b\\2?)(ccc|d\\1)") == :nomatch
      assert :re.run("bb", pattern) == {:match, [{0, 1}, {0, 1}]}
      assert :re.run("b", pattern, [:no_start_optimize]) == {:match, [{0, 1}, {0, 1}]}
    end

    test "matches a group that calls itself after a word boundary at the end of the text" do
      assert :re.run("a", "a\\b(?1)c|(|(?=(?1)))a") == {:match, [{0, 1}, {0, 0}]}
    end

    test "matches a group that calls itself after an empty match that notempty rejects" do
      assert :re.run("ab", "(\\K|(?1)b)a(?1)", [:notempty]) == {:match, [{1, 1}, {0, 0}]}
      assert :re.run("a", "(a?|(?=(?1)))\\K(?1)", [:notempty]) == {:match, [{0, 1}, {0, 0}]}
    end

    test "ignores a named (*SKIP) when its mark is in an atomic group or a lookahead" do
      assert :re.run("aa", "(a)(?1)(*SKIP:x)(?>(*:x))c|aa") == {:match, [{0, 2}]}
      assert :re.run("aa", "(a)(?1)(*SKIP:x)(?=(*:x))c|aa") == {:match, [{0, 2}]}
      assert :re.run("ab", "a(*SKIP:x)(?>(*:x))c|ab") == {:match, [{0, 2}]}
    end

    test "doesn't match a text too short for a call to a group around it that the match isn't in" do
      pattern = "(?2)(x|(bbbb|c(?1)))"

      assert :re.run("cxx", pattern) == :nomatch
      assert :re.run("cxx", pattern, [:unicode]) == :nomatch
      assert :re.run("xcx", "(x|(bbbb|c(?1)))(?2)") == :nomatch
      assert :re.run("cxx", pattern, [:no_start_optimize]) == {:match, [{0, 3}, {2, 1}]}
    end

    test "counts the bytes left for a backreference inside its own group" do
      assert :re.run(<<0xE9>>, "(aa|\\xE9\\1?)") == :nomatch
      assert :re.run("é", "(aa|é\\1?)", [:unicode]) == {:match, [{0, 2}, {0, 2}]}
      assert :re.run("é", "(aaa|é\\1?)", [:unicode]) == :nomatch
    end

    test "doesn't match the rest of a text too short for a backreference inside its own group" do
      pattern = "(aa|b\\1?)"

      assert :re.run("bab", pattern, [:global]) == {:match, [[{0, 1}, {0, 1}]]}
      assert :re.run("xb", pattern, [{:offset, 1}]) == :nomatch
      assert :re.run("xbx", pattern, [{:offset, 1}]) == {:match, [{1, 1}, {1, 1}]}
      assert :re.run("b", pattern, [:anchored]) == :nomatch
      assert :re.run("b", pattern, [:notempty]) == :nomatch
    end

    test "a repeated \\X gives back joined characters together" do
      assert :re.run("🇫🇷🇩🇪", "\\X*\\X", [:unicode]) == {:match, [{0, 8}]}
      assert :re.run("🇫🇷🇩🇪", "^\\X*🇩", [:unicode]) == :nomatch
      assert :re.run("a\u200D👦", "^\\X*👦", [:unicode]) == :nomatch
      assert :re.run("क्त", "^\\X*त", [:unicode]) == {:match, [{0, 9}]}
    end

    test "uses the last match limit option" do
      assert :re.run("a", "a", [{:match_limit, 0}, {:match_limit, 100}]) == {:match, [{0, 1}]}
    end

    test "reports an exceeded match limit with report_errors" do
      assert :re.run("a", "a", [{:match_limit, 0}, :report_errors]) == {:error, :match_limit}
    end

    test "reports an exceeded recursion limit with report_errors" do
      assert :re.run("a", "a", [{:match_limit_recursion, 0}, :report_errors]) ==
               {:error, :match_limit_recursion}
    end

    test "reports the match limit when both limits are exceeded with report_errors" do
      assert :re.run("a", "a", [{:match_limit_recursion, 0}, {:match_limit, 0}, :report_errors]) ==
               {:error, :match_limit}
    end

    test "reports a limit set by a verb with report_errors" do
      assert :re.run("aaaaaaaaaab", "(*LIMIT_MATCH=5)(a+)+$", [:report_errors]) ==
               {:error, :match_limit}
    end

    test "reports an exceeded limit with report_errors and capture none" do
      assert :re.run("a", "a", [:report_errors, {:capture, :none}, {:match_limit, 0}]) ==
               {:error, :match_limit}
    end

    test "reports a limit exceeded after the first match of a global run with report_errors" do
      assert :re.run("x aaaaaaaaaaaaaaaaaaaac", "x|(a+)+$", [
               :global,
               :report_errors,
               {:match_limit, 50}
             ]) == {:error, :match_limit}
    end

    test "keeps the matches before an exceeded limit of a global run without report_errors" do
      assert :re.run("x aaaaaaaaaaaaaaaaaaaac", "x|(a+)+$", [:global, {:match_limit, 50}]) ==
               {:match, [[{0, 1}]]}
    end

    test "stops at the default match limit" do
      cases = [
        {String.duplicate("a", 24) <> "b", "(a+)+$"},
        {String.duplicate("a", 24) <> "b", "(a|a)*$"},
        {String.duplicate("a", 23) <> "xb", "(.*)*x$"}
      ]

      for {subject, pattern} <- cases do
        assert {pattern, :re.run(subject, pattern)} == {pattern, :nomatch}

        assert {pattern, :re.run(subject, pattern, [:report_errors])} ==
                 {pattern, {:error, :match_limit}}
      end
    end

    test "stops a global run at the default match limit" do
      subject = "x " <> String.duplicate("a", 24) <> "b"

      assert :re.run(subject, "x|(a+)+$", [:global]) == {:match, [[{0, 1}]]}

      assert :re.run(subject, "x|(a+)+$", [:global, :report_errors]) == {:error, :match_limit}
    end

    test "gives no match on a text too short for a pattern that could reach the match limit" do
      cases = [
        {String.duplicate("a", 25), "(?:a|aa){30}"},
        {String.duplicate("a", 25), "(?:a|a){30}"},
        {String.duplicate("a", 35), "(?:a|aa){36}"}
      ]

      for {subject, pattern} <- cases do
        assert {pattern, :re.run(subject, pattern, [:report_errors])} == {pattern, :nomatch}
      end

      subject = String.duplicate("a", 25)

      assert :re.run(subject, "(*NO_START_OPT)(?:a|a){30}", [:report_errors]) ==
               {:error, :match_limit}
    end

    test "gives no match at the end of a text for a pattern that could reach the match limit" do
      assert :re.run("1", "(?:a?|c?){25}\\d", [:global, :report_errors]) ==
               {:match, [[{0, 1}]]}
    end

    test "gives no match or the match limit error in a text without a character that every match has" do
      group = "([ab]{1,9}){1,9}"
      subject = String.duplicate("a", 40)

      # The ends of the patterns that PCRE2 knows no character of with each option
      cases = [
        {[], []},
        {[:ucp], ["k", "xk*", "[k]"]},
        {[:unicode], ["é", "k", "xk*", "[k]", "中"]}
      ]

      for {opts, unknown_ends} <- cases,
          pattern_end <- ["é", "k", "xé", "xk", "xk*", "x(?:k)*", "[k]", "中"] do
        pattern = group <> pattern_end
        expected = if pattern_end in unknown_ends, do: {:error, :match_limit}, else: :nomatch

        assert {pattern, opts, :re.run(subject, pattern, [:report_errors | opts])} ==
                 {pattern, opts, :nomatch}

        assert {pattern, opts, :re.run(subject, pattern, [:caseless, :report_errors | opts])} ==
                 {pattern, opts, expected}
      end

      # PCRE2 still looks for the é
      assert :re.run(subject, group <> "é(?i:k)", [:report_errors, :unicode]) == :nomatch

      # PCRE2 still looks for the x
      assert :re.run(subject <> "x", group <> "xk", [:caseless, :report_errors, :unicode]) ==
               {:error, :match_limit}
    end

    test "wants a repeat before a character that every match has only in an anchored pattern" do
      subject = String.duplicate("a", 40)

      cases = [
        {"(?:a|a){30}b", [], :nomatch},
        {"^(?:a|a){30}b", [], {:error, :match_limit}},
        {"(?(?=^)^|^)(?:a|a){30}b", [], {:error, :match_limit}},
        {"(?:x|^){0}(?:a|a){30}b", [], {:error, :match_limit}},
        {"^(?:a|a){30,31}b", [], :nomatch},
        {"^(?:a|a){30}b", [:multiline], :nomatch},
        {"(?:a|a){30}b", [:anchored], {:error, :match_limit}}
      ]

      for {pattern, opts, expected} <- cases do
        assert {pattern, :re.run(subject, pattern, [:report_errors | opts])} ==
                 {pattern, expected}
      end
    end

    test "tries only the first start when PCRE2 takes the pattern as anchored" do
      pattern = "(?:x|^){0}a(?:a|a)*b"

      assert :re.run("ab", pattern) == {:match, [{0, 2}]}
      assert :re.run("cab", pattern) == :nomatch
      assert :re.run("cab", pattern, [{:offset, 1}]) == {:match, [{1, 2}]}
    end

    test "looks for a character that every match has only after the first one" do
      cases = [
        {"\"(?:[^\"]+)*\"", [], "\"", :nomatch},
        {"^\"(?:[^\"]+)*\"", [], "\"", :nomatch},
        {"\"(?:[^\"]+)*\"", [:anchored], "\"", :nomatch},
        {"x(?:[^x]+)*X", [:caseless], "x", :nomatch},
        {"(?m)^\"(?:[^\"]+)*\"", [], "\"", {:error, :match_limit}},
        {"\"?(?:[^\"]+)*\"", [], "\"", {:error, :match_limit}},
        {"\\*\\*(?:[^*]+)*\\*\\*", [], "**", {:error, :match_limit}},
        {"é(?:[^é]+)*é", [:unicode], "é", {:error, :match_limit}}
      ]

      for {pattern, opts, start, expected} <- cases do
        subject = start <> String.duplicate("a", 44)

        assert {pattern, opts, :re.run(subject, pattern, [:report_errors | opts])} ==
                 {pattern, opts, expected}
      end
    end

    test "doesn't look for a character that every match has in 5,000 bytes when anchored" do
      cases = [
        {"^(?:a|a)+b", [], "a", 4_999, :nomatch},
        {"^(?:a|a)+b", [], "a", 5_000, {:error, :match_limit}},
        {"\\A(?:a|a)+b", [], "a", 5_000, {:error, :match_limit}},
        {"(?:a|a)+b", [], "a", 5_000, :nomatch},
        {"(?:a|a)+b", [:anchored], "a", 5_000, {:error, :match_limit}},
        {".*(?:a|a)+b", [:dotall], "a", 4_999, :nomatch},
        {".*(?:a|a)+b", [:dotall], "a", 5_000, {:error, :match_limit}},
        {".*(?:a|a)+b", [], "a", 5_000, :nomatch},
        {"(?>.*)(?:a|a)+b", [:dotall], "a", 5_000, :nomatch},
        {"^(?:é|é)+b", [:unicode], "é", 2_499, :nomatch},
        {"^(?:é|é)+b", [:unicode], "é", 2_500, {:error, :match_limit}},
        {"(?:é|é)+b", [:anchored, :unicode], "é", 2_499, :nomatch},
        {"(?:é|é)+b", [:anchored, :unicode], "é", 2_500, {:error, :match_limit}}
      ]

      for {pattern, opts, character, count, expected} <- cases do
        subject = String.duplicate(character, count)

        assert {pattern, opts, count,
                :re.run(subject, pattern, [:report_errors, {:match_limit, 2_000} | opts])} ==
                 {pattern, opts, count, expected}
      end
    end

    test "returns nomatch on runaway recursion with report_errors" do
      assert :re.run("a", "a?(?R)", [:report_errors]) == :nomatch
    end

    test "returns nomatch instead of a limit on a group that calls itself at the same position" do
      assert :re.run("aaaa", "(.|(?1)a*)[xy]", [:report_errors, {:match_limit, 500}]) == :nomatch
    end

    test "matches a group that calls itself at the same position but looks further ahead each time" do
      assert :re.run("acc", "^(a|(?1)c)$", [:report_errors]) == {:match, [{0, 3}, {0, 3}]}
    end

    test "matches with report_errors" do
      assert :re.run("abc", "b", [:report_errors]) == {:match, [{1, 1}]}
    end

    test "returns nomatch without a match with report_errors" do
      assert :re.run("abc", "x", [:report_errors]) == :nomatch
    end

    test "returns nomatch without a match in a global run with report_errors" do
      assert :re.run("abc", "x", [:global, :report_errors]) == :nomatch
    end

    test "returns a compile error with report_errors" do
      assert :re.run("", "(", [:report_errors]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "returns a compile error of a global run with report_errors" do
      assert :re.run("", "(", [:report_errors, :global]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "returns a compile error with byte error position in unicode mode with report_errors" do
      assert :re.run("", "é(", [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 3}}}
    end

    test "returns a compile error of a charlist pattern in unicode mode with report_errors" do
      assert :re.run("", ~c"é(", [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 3}}}
    end

    test "compile error wins over subject error in byte mode with report_errors" do
      assert :re.run(:x, "(", [:report_errors]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over invalid UTF-8 subject in unicode mode with report_errors" do
      assert :re.run(<<255>>, "(", [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over non-binary bitstring subject in unicode mode with report_errors" do
      assert :re.run(<<1::1>>, "(", [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over offset error with report_errors" do
      assert :re.run("", "(", [:report_errors, {:offset, 5}]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over capture spec error with report_errors" do
      assert :re.run("", "(", [:report_errors, {:capture, :bogus}]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "returns a compile error on UTF pattern verb with never_utf and report_errors" do
      assert :re.run("", "(*UTF)a", [:report_errors, :never_utf]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 6}}}
    end

    test "returns a compile error on never_utf and unicode option clash with report_errors" do
      assert :re.run("", "a", [:report_errors, :never_utf, :unicode]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 0}}}
    end

    test "never_utf and unicode option clash wins over invalid UTF-8 pattern with report_errors" do
      assert :re.run("", <<255>>, [:report_errors, :never_utf, :unicode]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 0}}}
    end

    test "never_utf and unicode option clash wins over invalid UTF-8 subject with report_errors" do
      assert :re.run(<<255>>, "a", [:report_errors, :never_utf, :unicode]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 0}}}
    end

    test "returns a disabled UTF error past the last start verb with never_utf and report_errors" do
      assert :re.run("", "(*UTF)(*CR)a", [:report_errors, :never_utf]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 11}}}
    end

    test "returns a disabled UTF error past the start verbs with never_utf, unicode and report_errors" do
      opts = [:report_errors, :never_utf, :unicode]

      assert :re.run("", "(*CR)a", opts) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 5}}}

      assert :re.run("", "(*UTF)a", opts) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 6}}}

      assert :re.run("", "(*UCP)a", opts) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 6}}}

      assert :re.run("", "(*CR)(*UTF)a", opts) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 11}}}
    end

    test "returns a disabled UTF error past the start verbs of a charlist pattern with never_utf, unicode and report_errors" do
      assert :re.run("", ~c"(*CR)é", [:report_errors, :never_utf, :unicode]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 5}}}
    end

    test "disabled UTF error past the start verbs wins over invalid UTF-8 pattern with report_errors" do
      assert :re.run("", <<"(*CR)", 255>>, [:report_errors, :never_utf, :unicode]) ==
               {:error, {:compile, {~c"using UTF is disabled by the application", 5}}}
    end

    test "invalid UTF-8 subject wins over compile error with capture type list and report_errors" do
      for value_spec <- [:all, :none] do
        opts = [:report_errors, :unicode, {:capture, value_spec, :list}]

        assert_error ArgumentError, "argument error", fn -> :re.run(<<255>>, "(", opts) end
      end
    end

    test "non-binary bitstring subject wins over compile error with capture type list and report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<1::1>>, "(", [:report_errors, :unicode, {:capture, :all, :list}])
      end
    end

    test "invalid UTF-8 subject wins over never_utf and unicode option clash with capture type list and report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255>>, "a", [:report_errors, :never_utf, :unicode, {:capture, :all, :list}])
      end
    end

    test "returns a compile error of a valid subject with capture type list and report_errors" do
      assert :re.run("é", "(", [:report_errors, :unicode, {:capture, :all, :list}]) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over invalid UTF-8 subject in a global run with capture type list and report_errors" do
      opts = [:report_errors, :unicode, :global, {:capture, :all, :list}]

      assert :re.run(<<255>>, "(", opts) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "compile error wins over invalid UTF-8 subject when the last capture type isn't list with report_errors" do
      opts = [:report_errors, :unicode, {:capture, :all, :list}, {:capture, :all}]

      assert :re.run(<<255>>, "(", opts) ==
               {:error, {:compile, {~c"missing closing parenthesis", 1}}}
    end

    test "returns a compile error on invalid UTF-8 pattern in unicode mode with report_errors" do
      assert :re.run("", <<255>>, [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"UTF-8 error: illegal byte (0xfe or 0xff)", 0}}}
    end

    test "returns a compile error on invalid UTF-8 pattern with a charlist subject in unicode mode with report_errors" do
      assert :re.run(~c"ab", <<255>>, [:report_errors, :unicode]) ==
               {:error, {:compile, {~c"UTF-8 error: illegal byte (0xfe or 0xff)", 0}}}
    end

    test "matches in unicode mode with report_errors" do
      assert :re.run("éb", "b", [:report_errors, :unicode]) == {:match, [{2, 1}]}
    end

    test "raises plain ArgumentError on non-chardata subject in unicode mode with report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(:x, "(", [:report_errors, :unicode])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 subject in unicode mode with report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255>>, "a", [:report_errors, :unicode])
      end
    end

    test "invalid UTF-8 subject with a charlist pattern wins over never_utf and unicode option clash with report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255>>, ~c"a", [:report_errors, :never_utf, :unicode])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 in pattern char data with report_errors" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("", ["a" | <<255>>], [:report_errors, :unicode])
      end
    end

    test "raises ArgumentError on invalid option with report_errors" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {2,
                      "could not parse regular expression\nmissing closing parenthesis on character 1"},
                     {3, "invalid options"}
                   ]),
                   fn -> :re.run("", "(", [:report_errors, {:newline, :bogus}]) end
    end

    test "raises ArgumentError on non-iodata pattern with report_errors" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("", :x, [:report_errors]) end
    end

    test "raises ArgumentError on non-iodata subject" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(:abc, "a", []) end
    end

    test "raises ArgumentError on non-binary bitstring subject" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(<<1::1>>, "a", []) end
    end

    test "raises ArgumentError on subject code point above 255 in byte mode" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run([256], "a", []) end
    end

    test "raises ArgumentError on non-iodata pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("x", :foo, []) end
    end

    test "raises ArgumentError on exported pattern" do
      {:ok, exported} = :re.compile("ab", [:export])

      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("ab", exported, []) end
    end

    test "raises ArgumentError on non-binary bitstring pattern" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("x", <<1::1>>, []) end
    end

    test "raises ArgumentError on pattern code point above 255 in byte mode" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("x", [256], []) end
    end

    test "raises ArgumentError on unknown compiled pattern reference" do
      re_pattern = {:re_pattern, 0, 0, 0, make_ref()}

      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("x", re_pattern, []) end
    end

    test "raises ArgumentError on non-chardata pattern with the unicode option" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run("x", :foo, [:unicode]) end
    end

    test "raises ArgumentError on invalid raw pattern" do
      expected_msg =
        build_argument_error_msg(
          2,
          "could not parse regular expression\nnumbers out of order in {} quantifier on character 5"
        )

      assert_error ArgumentError, expected_msg, fn -> :re.run("abc", "a{2,1}", []) end
    end

    test "raises ArgumentError with byte error position in unicode mode" do
      expected_msg =
        build_argument_error_msg(
          2,
          "could not parse regular expression\nmissing closing parenthesis on character 3"
        )

      assert_error ArgumentError, expected_msg, fn -> :re.run("x", "é(", [:unicode]) end
    end

    test "raises ArgumentError on invalid UTF-8 after a UTF pattern verb" do
      expected_msg =
        build_argument_error_msg(
          2,
          "could not parse regular expression\nUTF-8 error: illegal byte (0xfe or 0xff) on character 6"
        )

      assert_error ArgumentError, expected_msg, fn ->
        :re.run("x", ["(*UTF)" | <<255>>], [])
      end
    end

    test "raises ArgumentError on invalid option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("x", "a", [:bad]) end
    end

    test "raises ArgumentError on non-list options" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("x", "a", :bad) end
    end

    test "raises ArgumentError on improper options list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("x", "a", [:anchored | :bad]) end
    end

    test "combines subject and pattern errors" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an iodata term"},
          {2, "neither an iodata term nor a compiled regular expression"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.run(:a, :b, []) end
    end

    test "combines pattern and options errors" do
      expected_msg =
        build_multi_argument_error_msg([
          {2,
           "could not parse regular expression\nnumbers out of order in {} quantifier on character 5"},
          {3, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.run("x", "a{2,1}", [:bad]) end
    end

    test "combines subject and options errors" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an iodata term"},
          {3, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.run(:a, "ok", [:bad]) end
    end

    test "combines subject, pattern and options errors" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an iodata term"},
          {2, "neither an iodata term nor a compiled regular expression"},
          {3, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn -> :re.run(:a, :b, [:bad]) end
    end

    test "combines pattern shape and options errors with the unicode option" do
      expected_msg =
        build_multi_argument_error_msg([
          {2, "neither an iodata term nor a compiled regular expression"},
          {3, "invalid options"}
        ])

      assert_error ArgumentError, expected_msg, fn ->
        :re.run("x", :foo, [:unicode, :bad])
      end
    end

    test "subject error wins over compile option error with a compiled pattern" do
      {:ok, compiled} = :re.compile("b")

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(:abc, compiled, [:caseless]) end
    end

    test "options error wins over unicode conversion errors" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("x", <<255>>, [:unicode, :bad]) end
    end

    test "raises plain ArgumentError on compile option with a compiled pattern" do
      {:ok, compiled} = :re.compile("b")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", compiled, [:caseless])
      end
    end

    test "raises plain ArgumentError on unicode option with a compiled pattern" do
      {:ok, compiled} = :re.compile("b")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", compiled, [:unicode])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 pattern with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", <<255>>, [:unicode])
      end
    end

    test "raises plain ArgumentError on invalid pattern char data with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", [:bad], [:unicode])
      end
    end

    test "raises plain ArgumentError on surrogate pattern code point with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", [0xD800], [:unicode])
      end
    end

    test "raises plain ArgumentError on never_utf and unicode option clash" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", "a", [:unicode, :never_utf])
      end
    end

    test "raises plain ArgumentError on UTF pattern verb with never_utf option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("x", "(*UTF)a", [:never_utf])
      end
    end

    test "raises plain ArgumentError on bad subject with parse error and unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(:abc, "a{2,1}", [:unicode])
      end
    end

    test "raises plain ArgumentError on non-chardata subject with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(:abc, "a", [:unicode])
      end
    end

    test "raises plain ArgumentError on surrogate subject code point with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run([0xD800], "a", [:unicode])
      end
    end

    test "raises plain ArgumentError on a character split between a binary and an integer with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run([<<195>>, 169], "a", [:unicode])
      end
    end

    test "raises plain ArgumentError on parse error with a charlist subject and the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(~c"a", "(", [:unicode])
      end
    end

    test "raises plain ArgumentError on parse error in a charlist pattern with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", ~c"(", [:unicode])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 subject with a charlist pattern and the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255>>, ~c"(", [:unicode])
      end
    end

    test "raises plain ArgumentError on non-binary bitstring subject with a charlist pattern and the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<1::3>>, ~c"a", [:unicode])
      end
    end

    test "raises plain ArgumentError on non-binary bitstring pattern with a charlist subject and the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(~c"a", <<1::3>>, [:unicode])
      end
    end

    test "raises plain ArgumentError on non-binary bitstring subject in a global run with the unicode option" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<1::3>>, "a", [:unicode, :global])
      end
    end

    test "raises plain ArgumentError on non-iodata subject in a global run" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(:abc, "a", [:global])
      end
    end

    test "raises plain ArgumentError on non-iodata subject in a global run with a compiled pattern" do
      {:ok, compiled} = :re.compile("a")

      assert_error ArgumentError, "argument error", fn ->
        :re.run(:abc, compiled, [:global])
      end
    end

    test "raises ArgumentError on non-iodata subject with a compiled UTF verb pattern" do
      {:ok, compiled} = :re.compile("(*UTF)a")

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(:abc, compiled, []) end
    end

    test "raises ArgumentError on an integer above 255 in a list subject with a compiled UTF verb pattern" do
      {:ok, compiled} = :re.compile("(*UTF).")
      subject = wrap_term([300])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(subject, compiled, []) end

      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, compiled, [:global])
      end
    end

    test "raises ArgumentError on parse error with an invalid UTF-8 subject in a global run with the unicode option" do
      expected_msg =
        build_argument_error_msg(
          2,
          "could not parse regular expression\nmissing closing parenthesis on character 1"
        )

      assert_error ArgumentError, expected_msg, fn ->
        :re.run(<<255>>, "(", [:unicode, :global])
      end
    end

    test "raises ArgumentError on invalid option with a charlist subject and the unicode option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run(~c"a", "a", [:unicode, :banana]) end
    end

    test "raises ArgumentError on non-chardata pattern with a charlist subject and the unicode option" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     2,
                     "neither an iodata term nor a compiled regular expression"
                   ),
                   fn -> :re.run(~c"a", :x, [:unicode]) end
    end

    test "raises plain ArgumentError on invalid UTF-8 subject with a unicode compiled pattern" do
      {:ok, compiled} = :re.compile("é", [:unicode])

      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255, "ab">>, compiled, [])
      end
    end

    test "raises plain ArgumentError on non-iodata subject with a unicode compiled pattern" do
      {:ok, compiled} = :re.compile("é", [:unicode])

      assert_error ArgumentError, "argument error", fn ->
        :re.run(:abc, compiled, [])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 subject with a UTF verb pattern" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run(<<255>>, "(*UTF)é", [])
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 that a run with an offset looks at in unicode mode" do
      list_capture = {:capture, :all, :list}

      for {subject, pattern, opts} <- [
            {<<255, ?b>>, "\\bb", [{:offset, 1}]},
            {<<255, ?b>>, "\\Ab|b", [{:offset, 1}]},
            {<<255, ?b>>, "b(?:\\b){0}", [{:offset, 1}]},
            {<<255, ?b>>, "b", [{:offset, 1}, list_capture]},
            {<<255, ?b>>, "b", [:global]},
            {<<255, ?b>>, "b", [{:offset, 0}]},
            {<<255, ?b>>, "b", [{:offset, 5}]},
            {<<?b, 255>>, "b", [{:offset, 1}]},
            {<<255, 0xA9, ?b>>, "b", [{:offset, 1}]},
            {<<255, "ab">>, "(?<=..)b", [{:offset, 2}]},
            {<<255, "éb">>, "b", [{:offset, 2}]}
          ] do
        assert_error ArgumentError, "argument error", fn ->
          :re.run(subject, pattern, [:unicode | opts])
        end
      end

      subject = <<255, ?b>>
      {:ok, compiled} = :re.compile("b", [:unicode])

      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, compiled, [{:offset, 1}, list_capture])
      end

      # The server converts these before it runs them
      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, ~c"b", [:unicode, {:offset, 1}])
      end

      for {pattern, opts} <- [{"b", [:unicode]}, {compiled, []}] do
        assert_error ArgumentError, "argument error", fn ->
          :re.run([<<255>>, ?b], pattern, [{:offset, 1} | opts])
        end
      end
    end

    test "raises plain ArgumentError on a list subject that isn't valid UTF-8 with a UTF verb pattern" do
      {:ok, compiled} = :re.compile("(*UTF).")

      for pattern <- ["(*UTF).", compiled], opts <- [[], [:global]] do
        assert_error ArgumentError, "argument error", fn ->
          :re.run([0xE9], pattern, opts)
        end
      end
    end

    test "raises plain ArgumentError on invalid UTF-8 in a list subject in a global run with an offset beyond the subject and the unicode option" do
      {:ok, compiled} = :re.compile(".", [:unicode])

      assert_error ArgumentError, "argument error", fn ->
        :re.run([<<0xE9>>], ".", [:unicode, :global, {:offset, 5}])
      end

      assert_error ArgumentError, "argument error", fn ->
        :re.run([<<0xE9>>], compiled, [:global, {:offset, 5}])
      end
    end

    test "raises plain ArgumentError on invalid capture spec atom" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, :bogus}])
      end
    end

    test "raises plain ArgumentError on non-list capture spec" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, 1}])
      end
    end

    test "raises plain ArgumentError on improper capture spec list" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [0 | 1]}])
      end
    end

    test "raises plain ArgumentError on invalid capture type" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, :all, :bogus}])
      end
    end

    test "raises plain ArgumentError on non-atom capture type" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, :all, 5}])
      end
    end

    test "raises plain ArgumentError on invalid capture type with the none spec" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, :none, :bogus}])
      end
    end

    test "raises plain ArgumentError on negative group index" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [-1]}])
      end
    end

    test "raises plain ArgumentError on group index above the 32-bit range" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [2_147_483_648]}])
      end
    end

    test "raises plain ArgumentError on float capture spec element" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [1.5]}])
      end
    end

    test "raises plain ArgumentError on non-binary bitstring capture spec element" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [<<1::1>>]}])
      end
    end

    test "raises plain ArgumentError on invalid code point in a name" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [[99_999_999]]}])
      end
    end

    test "raises plain ArgumentError on a name list that isn't a list of bytes" do
      names = [
        [],
        [256],
        [-1],
        [97, 0, 256],
        [:a],
        [<<1::1>>],
        [97 | <<1::1>>]
      ]

      for name <- names do
        assert_error ArgumentError, "argument error", fn ->
          :re.run("a", "a", [{:capture, [name]}])
        end
      end
    end

    test "raises plain ArgumentError on improper name charlist" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [{:capture, [[102 | 111]]}])
      end
    end

    test "raises plain ArgumentError on invalid capture spec without a match" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("z", "a", [{:capture, :bogus}])
      end
    end

    test "raises plain ArgumentError on invalid capture spec atom in a global run with an offset beyond the subject" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("a", "a", [:global, {:offset, 5}, {:capture, :bogus}])
      end
    end

    test "raises plain ArgumentError on invalid capture list element in a global run without a match" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("b", "a", [:global, {:capture, [[]]}])
      end
    end

    test "raises ArgumentError on capture option with extra elements" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:capture, :all, :index, :extra}]) end
    end

    test "subject error wins over capture spec error" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :re.run(:x, "a", [{:capture, :bogus}]) end
    end

    test "unicode pattern error wins over capture spec error" do
      expected_msg =
        build_argument_error_msg(
          2,
          "could not parse regular expression\nmissing closing parenthesis on character 1"
        )

      assert_error ArgumentError, expected_msg, fn ->
        :re.run("x", "(", [:unicode, {:capture, :bogus}])
      end
    end

    test "raises ArgumentError on negative offset" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("ab", "a", [{:offset, -1}]) end
    end

    test "raises ArgumentError on non-integer offset" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("ab", "a", [{:offset, :x}]) end
    end

    test "raises ArgumentError on offset above the 32-bit range" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("ab", "a", [{:offset, 2_147_483_648}]) end
    end

    test "raises ArgumentError on offset tuple with extra elements" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("ab", "a", [{:offset, 1, 2}]) end
    end

    test "raises plain ArgumentError on offset beyond the subject" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("ab", "a", [{:offset, 3}])
      end
    end

    test "raises plain ArgumentError on maximum offset beyond the subject" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("ab", "a", [{:offset, 2_147_483_647}])
      end
    end

    test "raises plain ArgumentError on offset inside a character" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("éb", "b", [:unicode, {:offset, 1}])
      end
    end

    test "raises plain ArgumentError on offset inside a character past the first 64 characters" do
      subject = String.duplicate("é", 100) <> "b"

      assert_error ArgumentError, "argument error", fn ->
        :re.run(subject, "b", [:unicode, {:offset, 199}])
      end
    end

    test "raises plain ArgumentError on firstline with a compiled pattern" do
      {:ok, compiled} = :re.compile("b")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("a\nb", compiled, [:firstline])
      end
    end

    test "raises plain ArgumentError on offset inside a character with global" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("éb", "b", [:global, :unicode, {:offset, 1}])
      end
    end

    test "capture spec error wins over global nomatch" do
      assert_error ArgumentError, "argument error", fn ->
        :re.run("ab", "a", [:global, {:offset, 5}, {:capture, :bogus}])
      end
    end

    test "raises ArgumentError on negative match limit" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:match_limit, -1}]) end
    end

    test "raises ArgumentError on non-integer match limit" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:match_limit, :x}]) end
    end

    test "raises ArgumentError on match limit above the 32-bit range" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:match_limit, 2_147_483_648}]) end
    end

    test "raises ArgumentError on match limit recursion above the 32-bit range" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:match_limit_recursion, 2_147_483_648}]) end
    end

    test "raises ArgumentError on match limit tuple with extra elements" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", "a", [{:match_limit, 1, 2}]) end
    end

    test "raises plain ArgumentError on newline option with a compiled pattern" do
      {:ok, compiled} = :re.compile("a.b")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("a\rb", compiled, [{:newline, :cr}])
      end
    end

    test "raises plain ArgumentError on bsr option with a compiled pattern" do
      {:ok, compiled} = :re.compile("a\\Rb")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("a\vb", compiled, [:bsr_anycrlf])
      end
    end

    test "accepts newline option equal to the default with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert :re.run("abc", compiled, [{:newline, :lf}]) == {:match, [{0, 3}]}
    end

    test "accepts newline option equal to the compile option with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc", [{:newline, :crlf}])

      assert :re.run("abc", compiled, [{:newline, :crlf}]) == {:match, [{0, 3}]}
    end

    test "accepts newline option equal to the newline verb with a compiled pattern" do
      {:ok, compiled} = :re.compile("(*CRLF)abc")

      assert :re.run("abc", compiled, [{:newline, :crlf}]) == {:match, [{0, 3}]}
    end

    test "raises plain ArgumentError on newline option equal to a compile option beaten by a verb" do
      {:ok, compiled} = :re.compile("(*CRLF)abc", [{:newline, :cr}])

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [{:newline, :cr}])
      end
    end

    test "accepts changed newline option followed by an unchanged one with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert :re.run("abc", compiled, [{:newline, :cr}, {:newline, :lf}]) == {:match, [{0, 3}]}
    end

    test "raises plain ArgumentError on unchanged newline option followed by a changed one with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [{:newline, :lf}, {:newline, :cr}])
      end
    end

    test "raises plain ArgumentError on compile option next to an unchanged newline option with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [{:newline, :lf}, :caseless])
      end
    end

    test "accepts bsr option equal to the default with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert :re.run("abc", compiled, [:bsr_unicode]) == {:match, [{0, 3}]}
    end

    test "accepts bsr option equal to the compile option with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc", [:bsr_anycrlf])

      assert :re.run("abc", compiled, [:bsr_anycrlf]) == {:match, [{0, 3}]}
    end

    test "accepts bsr option equal to the bsr verb with a compiled pattern" do
      {:ok, compiled} = :re.compile("(*BSR_ANYCRLF)abc")

      assert :re.run("abc", compiled, [:bsr_anycrlf]) == {:match, [{0, 3}]}
    end

    test "raises plain ArgumentError on bsr option equal to a compile option beaten by a verb" do
      {:ok, compiled} = :re.compile("(*BSR_UNICODE)abc", [:bsr_anycrlf])

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [:bsr_anycrlf])
      end
    end

    test "accepts changed bsr option followed by an unchanged one with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert :re.run("abc", compiled, [:bsr_anycrlf, :bsr_unicode]) == {:match, [{0, 3}]}
    end

    test "raises plain ArgumentError on unchanged bsr option followed by a changed one with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [:bsr_unicode, :bsr_anycrlf])
      end
    end

    test "raises plain ArgumentError on compile option next to an unchanged bsr option with a compiled pattern" do
      {:ok, compiled} = :re.compile("abc")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("abc", compiled, [:bsr_unicode, :caseless])
      end
    end

    test "raises plain ArgumentError on newline or bsr option beaten by a verb in a global run" do
      {:ok, compiled} = :re.compile("(*CR)a")

      calls = [
        {"a\r\nb", "(*CR)a", [{:newline, :crlf}]},
        {"ab", "(*BSR_UNICODE)a", [:bsr_anycrlf]},
        {"b", "(*CR)a", [{:newline, :crlf}]},
        {~c"ab", ~c"(*CR)a", [:unicode, {:newline, :crlf}]},
        {"ab", "(*CR)a", [{:newline, :crlf}, {:offset, 2}]},
        {"ab", "(*CR)a", [:report_errors, {:newline, :crlf}]},
        {"ab", compiled, [{:newline, :crlf}]}
      ]

      for {subject, pattern, opts} <- calls do
        assert_error ArgumentError, "argument error", fn ->
          :re.run(subject, pattern, [:global | opts])
        end
      end
    end

    test "returns :nomatch on newline option beaten by a verb in a global run with offset past the subject" do
      {:ok, compiled} = :re.compile("(*CR)a")

      for pattern <- ["(*CR)a", compiled] do
        assert :re.run("ab", pattern, [:global, {:newline, :crlf}, {:offset, 5}]) == :nomatch
      end
    end

    test "raises plain ArgumentError on compile option with a compiled pattern in a global run with offset past the subject" do
      {:ok, compiled} = :re.compile("a")

      assert_error ArgumentError, "argument error", fn ->
        :re.run("ab", compiled, [:global, :caseless, {:offset, 5}])
      end
    end

    test "accepts newline or bsr option that agrees with the verb in a global run" do
      calls = [
        {"(*CRLF)a", [{:newline, :crlf}]},
        {"(*BSR_ANYCRLF)a", [:bsr_anycrlf]},
        {"(*CRLF)a", [{:newline, :cr}, {:newline, :crlf}]}
      ]

      for {pattern, opts} <- calls do
        assert :re.run("ab", pattern, [:global | opts]) == {:match, [[{0, 1}]]}
      end
    end

    test "accepts newline option beaten by a verb in a run that isn't global" do
      assert :re.run("a\r\nb", "(*CR)a", [{:newline, :crlf}]) == {:match, [{0, 1}]}
    end

    test "raises ArgumentError on invalid newline type with a compiled pattern" do
      {:ok, compiled} = :re.compile("a")

      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid options"),
                   fn -> :re.run("a", compiled, [{:newline, :bogus}]) end
    end

    test "error frame carries args on a non-chardata subject with the unicode option" do
      subject = wrap_term(:abc)

      top_frame =
        try do
          :re.run(subject, "a", [:unicode])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [:abc, "a", [:unicode]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args on an invalid UTF-8 binary subject with capture type list and report_errors" do
      opts = [:report_errors, :unicode, {:capture, :all, :list}]

      top_frame =
        try do
          :re.run(<<255>>, "(", opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [<<255>>, "(", ^opts], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args on a surrogate pattern code point with the unicode option" do
      pattern = wrap_term([0xD800])

      top_frame =
        try do
          :re.run("abc", pattern, [:unicode])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, ["abc", [0xD800], [:unicode]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args on an offset beyond the subject with a charlist subject and the unicode option" do
      subject = wrap_term(~c"abc")
      opts = [:unicode, {:offset, 10}]

      top_frame =
        try do
          :re.run(subject, "a", opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [^subject, "a", ^opts], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args on an invalid UTF-8 binary subject in a global run with the unicode option" do
      subject = wrap_term(<<255>>)
      opts = [:unicode, :global]

      top_frame =
        try do
          :re.run(subject, "a", opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [^subject, "a", ^opts], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args on an invalid capture spec in a global run" do
      subject = wrap_term("abc")
      opts = [:global, {:capture, :bad_kind}]

      top_frame =
        try do
          :re.run(subject, "a", opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside re.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:re, :run, [^subject, "a", ^opts], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args and error_info on a compile option in a global run with a compiled pattern" do
      {:ok, compiled_pattern} = :re.compile("a")
      options = wrap_term([:global, :caseless])

      top_frame =
        try do
          :re.run("a", compiled_pattern, options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, ["a", compiled_pattern, [:global, :caseless]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info on an invalid UTF-8 binary subject with a unicode compiled pattern" do
      {:ok, compiled_pattern} = :re.compile("a", [:unicode])
      subject = wrap_term(<<255>>)

      top_frame =
        try do
          :re.run(subject, compiled_pattern, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, [<<255>>, compiled_pattern, []],
                [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info on an invalid UTF-8 binary pattern with the unicode option" do
      pattern = wrap_term(<<255, ?a>>)

      top_frame =
        try do
          :re.run("abc", pattern, [:unicode])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, ["abc", <<255, ?a>>, [:unicode]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info with badopt cause on invalid options" do
      options = wrap_term([:bad])

      top_frame =
        try do
          :re.run("x", "a", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, ["x", "a", [:bad]],
                [error_info: %{cause: :badopt, module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info on an invalid capture spec" do
      options = wrap_term(capture: :bad_kind)

      top_frame =
        try do
          :re.run("abc", "a", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, ["abc", "a", [capture: :bad_kind]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "error frame carries args and error_info on an offset beyond the subject" do
      options = wrap_term(offset: 10)

      top_frame =
        try do
          :re.run("abc", "a", options)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:re, :run, ["abc", "a", [offset: 10]],
                [error_info: %{module: :erl_stdlib_errors}]}
    end

    test "returns the whole binary for a capture of a whole iolist subject in byte mode" do
      assert :re.run([<<97>>, <<233, 98>>], ".+", [{:capture, :all, :binary}]) ==
               {:match, [<<97, 233, 98>>]}
    end

    test "returns new binaries for captures that only touch one end of the subject in byte mode" do
      assert :re.run("abc", "ab", [{:capture, :all, :binary}]) == {:match, ["ab"]}
      assert :re.run("abc", "bc", [{:capture, :all, :binary}]) == {:match, ["bc"]}
    end
  end

  describe "version/0" do
    test "returns the version of the server's PCRE2" do
      assert :re.version() =~ ~r/^\d+\.\d+ \d{4}-\d{2}-\d{2}$/
    end
  end
end
