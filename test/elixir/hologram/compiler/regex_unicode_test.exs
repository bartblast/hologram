defmodule Hologram.Compiler.RegexUnicodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.RegexUnicode

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.RegexUnicode.Names

  # The first 0x3001 code points, the ones around the surrogates and some astral ones: cased
  # letters, an emoji, an ideograph, a tag and the last code point.
  @sample_code_points Enum.concat([
                        0..0x3000,
                        0xD7F0..0xD7FF,
                        0xE000..0xE010,
                        0xFFF0..0x1000F,
                        0x10400..0x10450,
                        0x1E900..0x1E960,
                        0x1F600..0x1F610,
                        0x20000..0x20010,
                        0xE0020..0xE0030,
                        0x10FFF0..0x10FFFF
                      ])

  @max_code_point 0x10FFFF
  @every_code_point [{0, @max_code_point}]

  setup_all do
    [data: build()]
  end

  defp compiles?(form), do: match?({:ok, _regex}, :re.compile("\\p{#{form}}", [:unicode]))

  defp has_key?(data, key) do
    Enum.any?(data.groups, fn {_id, group} -> Map.has_key?(group.names, key) end)
  end

  # Whether any of the code points matches one in the subject caselessly.
  defp match_caselessly?(code_points, subject) do
    class = Enum.map_join(code_points, &"\\x{#{Integer.to_string(&1, 16)}}")
    opts = [:unicode, :caseless, :report_errors, {:capture, :none}]

    case :re.run(subject, "[#{class}]", opts) do
      :match -> true
      :nomatch -> false
    end
  end

  # The names in the literal, without the prefixes
  defp literal_spellings do
    ~r/(?:names|scripts):"([^"]*)"/
    |> Regex.scan(names_literal(), capture: :all_but_first)
    |> Enum.flat_map(fn [properties] -> String.split(properties, [" ", "/"]) end)
  end

  defp match_within_block?(block) do
    Enum.any?(0..11, fn bit ->
      {with_bit, without_bit} = Enum.split_with(block, &(Bitwise.band(&1, 2 ** bit) != 0))

      with_bit != [] and match_caselessly?(with_bit, List.to_string(without_bit))
    end)
  end

  defp missing_keys(data, forms_with_keys) do
    forms_with_keys
    |> Enum.chunk_every(5_000)
    |> TaskUtils.map_concurrently(fn chunk ->
      for {form, key} <- chunk, compiles?(form), not has_key?(data, key), do: key
    end)
    |> Enum.concat()
  end

  defp sample_set(form) do
    {:ok, regex} = :re.compile("\\p{#{form}}", [:unicode])

    Enum.filter(@sample_code_points, &(:re.run(<<&1::utf8>>, regex, capture: :none) == :match))
  end

  defp set(data, group_id, key) do
    group = data.groups[group_id]
    Enum.at(group.sets, Map.fetch!(group.names, key))
  end

  defp union(sets) do
    sets
    |> Enum.concat()
    |> Enum.sort()
    |> Enum.reduce([], fn
      {first, last}, [{merged_first, merged_last} | rest] when first <= merged_last + 1 ->
        [{merged_first, max(merged_last, last)} | rest]

      range, merged ->
        [range | merged]
    end)
    |> Enum.reverse()
  end

  defp words(0), do: [""]

  defp words(length), do: for(word <- words(length - 1), letter <- ?a..?z, do: word <> <<letter>>)

  defp words_up_to(length), do: Enum.flat_map(1..length, &words/1)

  describe "build/0, groups" do
    for {form, group_id, key} <- [
          {"L", :core, "l"},
          {"lu", :core, "lu"},
          {"L&", :core, "l&"},
          {"Any", :core, "any"},
          {"Xwd", :core, "xwd"},
          {"sc=Greek", :scripts, "sc=greek"},
          {"Greek", :script_extensions, "greek"},
          {"scx: greek", :script_extensions, "scx=greek"},
          {"Script_Extensions=Latin", :script_extensions, "scx=latin"},
          {"bc=AL", :bidi_classes, "bidial"},
          {"Bidi_AL", :bidi_classes, "bidial"},
          {"bc=c", :binary_properties, "bidic"},
          {"Alphabetic", :binary_properties, "alphabetic"},
          {"InCB", :binary_properties, "incb"}
        ] do
      test "\\p{#{form}} matches the code points of #{key} in #{group_id}", %{data: data} do
        set = set(data, unquote(group_id), unquote(key))

        code_points =
          Enum.filter(@sample_code_points, fn code_point ->
            Enum.any?(set, fn {first, last} -> code_point in first..last end)
          end)

        assert code_points == sample_set(unquote(form))
      end
    end

    test "a range goes over the surrogates", %{data: data} do
      assert set(data, :core, "any") == [{0, 0x10FFFF}]
    end

    test "a property only surrogates have is empty", %{data: data} do
      assert set(data, :core, "cs") == []
    end

    test "ranges are sorted and don't touch", %{data: data} do
      for {_id, group} <- data.groups, set <- group.sets do
        assert Enum.all?(set, fn {first, last} -> first <= last end)

        assert set
               |> Enum.chunk_every(2, 1, :discard)
               |> Enum.all?(fn [{_first_1, last_1}, {first_2, _last_2}] ->
                 last_1 + 1 < first_2
               end)
      end
    end

    test "sets are different within a group", %{data: data} do
      for {_id, group} <- data.groups do
        assert Enum.uniq(group.sets) == group.sets
      end
    end

    test "every key is in one group", %{data: data} do
      keys = Enum.flat_map(data.groups, fn {_id, group} -> Map.keys(group.names) end)

      assert Enum.uniq(keys) == keys
    end

    test "names :re refuses are left out", %{data: data} do
      for {form, key} <- [
            {"gc=Lu", "gc=lu"},
            {"Letter", "letter"},
            {"bc=Left_To_Right", "bidilefttoright"},
            {"InGreek", "ingreek"},
            {"Indic_Conjunct_Break", "indicconjunctbreak"}
          ] do
        refute compiles?(form)
        refute has_key?(data, key)
      end
    end

    # The sweeps below fail when a new PCRE2 takes a short name the module's lists lack. A new
    # property with only a long name, like ID_Compat_Math_Start, has to be found by hand.

    test "has every bare name of up to 4 letters that :re takes", %{data: data} do
      words = words_up_to(4)

      assert missing_keys(data, Enum.map(words, &{&1, &1})) == []
    end

    test "has every bidi class of up to 3 letters that :re takes", %{data: data} do
      words = words_up_to(3)

      assert missing_keys(data, Enum.map(words, &{"bidi" <> &1, "bidi" <> &1})) == []
      assert missing_keys(data, Enum.map(words, &{"bc=" <> &1, "bidi" <> &1})) == []
    end

    test "has every script code that :re takes", %{data: data} do
      words = words(4)

      assert missing_keys(data, Enum.map(words, &{"sc=" <> &1, "sc=" <> &1})) == []
      assert missing_keys(data, Enum.map(words, &{"scx=" <> &1, "scx=" <> &1})) == []
    end
  end

  describe "build/0, prefixes" do
    test "has the prefixes :re takes", %{data: data} do
      assert data.prefixes == %{
               "bc" => "bidi",
               "bidiclass" => "bidi",
               "sc" => "sc=",
               "script" => "sc=",
               "scriptextensions" => "scx=",
               "scx" => "scx="
             }

      for prefix <- Map.keys(data.prefixes) do
        assert compiles?("#{prefix}=Latin") or compiles?("#{prefix}=L")
      end

      refute compiles?("bidic=L")
    end

    test "has every prefix of up to 3 letters that :re takes", %{data: data} do
      words = words_up_to(3)
      prefixes = Enum.filter(words, &(compiles?("#{&1}=Latin") or compiles?("#{&1}=L")))

      assert prefixes -- Map.keys(data.prefixes) == []
    end
  end

  describe "build/0, caseless classes" do
    test "utf", %{data: data} do
      classes = data.caseless.utf

      assert [0x4B, 0x6B, 0x212A] in classes
      assert [0xC9, 0xE9] in classes
      refute Enum.any?(classes, &(0x131 in &1))
    end

    test "every class has at least 2 members and no code point is in two classes", %{data: data} do
      for {_mode, classes} <- data.caseless do
        code_points = Enum.concat(classes)

        assert Enum.all?(classes, &(length(&1) > 1))
        assert Enum.uniq(code_points) == code_points
      end
    end

    # Two code points that match each other are either in different blocks or differ in one of the
    # low bits, so each block is tried against the later ones, and its halves by each low bit
    # against each other.
    test "utf has every pair of code points that match each other", %{data: data} do
      class_code_points =
        data.caseless.utf
        |> Enum.concat()
        |> MapSet.new()

      blocks =
        [0..0xD7FF, 0xE000..0x10FFFF]
        |> Enum.concat()
        |> Enum.reject(&(&1 in class_code_points))
        |> Enum.chunk_by(&div(&1, 4096))

      subject = List.to_string(blocks)

      refute match_caselessly?(MapSet.to_list(class_code_points), subject)

      {blocks_with_rests, ""} =
        Enum.map_reduce(blocks, subject, fn block, rest ->
          size = byte_size(List.to_string(block))
          later_blocks = binary_part(rest, size, byte_size(rest) - size)
          {{block, later_blocks}, later_blocks}
        end)

      results =
        TaskUtils.map_concurrently(blocks_with_rests, fn {block, later_blocks} ->
          match_caselessly?(block, later_blocks) or match_within_block?(block)
        end)

      refute Enum.any?(results)
    end

    test "ucp", %{data: data} do
      assert length(data.caseless.ucp) == 56
      assert [0xC9, 0xE9] in data.caseless.ucp
    end

    test "ascii", %{data: data} do
      assert data.caseless.ascii == Enum.map(?A..?Z, &[&1, &1 + 32])
    end
  end

  test "build/0, version", %{data: data} do
    assert data.version == :re.version()
  end

  # Any changes to the canonical_name/1 tests should be mirrored in
  # test/javascript/erts/regex/regex_property_names_test.mjs
  describe "canonical_name/1" do
    test "returns the first spelling of a property" do
      assert canonical_name("Lu") == {:ok, "Lu"}
      assert canonical_name("L&") == {:ok, "LC"}
      assert canonical_name("LC") == {:ok, "LC"}
      assert canonical_name("Any") == {:ok, "Any"}
      assert canonical_name("Xan") == {:ok, "Xan"}
      assert canonical_name("Alphabetic") == {:ok, "Alpha"}
      assert canonical_name("White_Space") == {:ok, "space"}
    end

    test "ignores case, whitespace, hyphens and underscores" do
      assert canonical_name("lU") == {:ok, "Lu"}
      assert canonical_name(" \t\n\v\f\rL-_u ") == {:ok, "Lu"}
      assert canonical_name("ascii hex-digit") == {:ok, "AHex"}
      assert canonical_name("SCRIPT extensions = gr_eek") == {:ok, "scx=Grek"}
    end

    test "takes a bare script for its extensions" do
      assert canonical_name("Greek") == {:ok, "scx=Grek"}
      assert canonical_name("grek") == {:ok, "scx=Grek"}
      assert canonical_name("Common") == {:ok, "scx=Zyyy"}
      assert canonical_name("Qaai") == {:ok, "scx=Zinh"}
    end

    test "takes a prefix with either separator" do
      assert canonical_name("sc=Greek") == {:ok, "sc=Grek"}
      assert canonical_name("Script:Grek") == {:ok, "sc=Grek"}
      assert canonical_name("scx=Greek") == {:ok, "scx=Grek"}
      assert canonical_name("Script_Extensions:Greek") == {:ok, "scx=Grek"}
      assert canonical_name("bc=AL") == {:ok, "bidiAL"}
      assert canonical_name("Bidi_Class:al") == {:ok, "bidiAL"}
      assert canonical_name("bidi_AL") == {:ok, "bidiAL"}
    end

    # PCRE2 looks up the value with "bidi" before it, among all the names
    test "takes the binary bidi properties for bidi classes" do
      assert canonical_name("bc=C") == {:ok, "Bidi_C"}
      assert canonical_name("bc=Mirrored") == {:ok, "Bidi_M"}
    end

    test "returns :error for a name PCRE2 refuses" do
      for spelling <- [
            "",
            "Foo",
            "Letter",
            "gc=Lu",
            "sc=",
            "=Lu",
            "sc=Lu",
            "sc=Any",
            "sc=Grek=",
            "bc=bidiAL",
            "bidic=AL",
            "bc=Greek",
            "L.u"
          ] do
        refute compiles?(spelling)
        assert canonical_name(spelling) == :error
      end
    end

    test "gives every spelling the name of a property with the same code points" do
      spellings =
        for name <- literal_spellings(),
            prefix <- ["", "sc=", "scx=", "bc="],
            compiles?(prefix <> name),
            do: prefix <> name

      different =
        spellings
        |> TaskUtils.map_concurrently(fn spelling ->
          {:ok, name} = canonical_name(spelling)
          {spelling, sample_set(spelling) == sample_set(name)}
        end)
        |> Enum.reject(fn {_spelling, same?} -> same? end)

      assert different == []
    end
  end

  test "bidi_class_names/0", %{data: data} do
    keys = MapSet.new(bidi_class_names(), &String.downcase/1)

    assert keys == MapSet.new(data.groups.bidi_classes.names, fn {key, _index} -> key end)
  end

  describe "data_names/1" do
    test "gives a property with data of its own as it is" do
      assert data_names("Nd") == ["Nd"]
      assert data_names("scx=Grek") == ["scx=Grek"]
      assert data_names("bidiL") == ["bidiL"]
    end

    test "gives the caseless class with each class it replaces" do
      assert data_names("Ll") == ["LC", "Ll"]
      assert data_names("Lt") == ["LC", "Lt"]
      assert data_names("Lu") == ["LC", "Lu"]
    end

    test "gives the properties PCRE2's own ones are made of" do
      assert data_names("Any") == []
      assert data_names("Xan") == ["L", "N"]
      assert data_names("Xps") == ["space"]
      assert data_names("Xsp") == ["space"]
      assert data_names("Xuc") == []
      assert data_names("Xwd") == ["L", "Mn", "N", "Pc"]
    end

    test "gives only names with data" do
      names = property_names() ++ bidi_class_names()

      for name <- names ++ ~w(Any Xan Xps Xsp Xuc Xwd),
          do: assert(data_names(name) -- names == [])
    end
  end

  describe "names_literal/0" do
    test "has the names by their first spellings and the prefixes" do
      literal = names_literal()

      assert literal =~ ~r/^\{names:"C Cc [^"]*",prefixes:\{[^}]*\},scripts:"[^"]*"\}$/
      assert literal =~ " LC/L& "
      assert literal =~ " Alpha/Alphabetic "
      assert literal =~ " Grek/Greek "

      assert literal =~
               ~s'prefixes:{bc:"bidi",bidiclass:"bidi",sc:"sc=",script:"sc=",scriptextensions:"scx=",scx:"scx="}'
    end

    test "has only the spellings :re takes, each of a different property" do
      spellings = literal_spellings()

      assert Enum.reject(spellings, &compiles?/1) == []
      assert Enum.uniq(spellings) == spellings
    end

    test "has every name of the data", %{data: data} do
      keys = MapSet.new(literal_spellings(), &Names.key/1)

      missing =
        for {_id, group} <- data.groups,
            {key, _index} <- group.names,
            name = String.replace(key, ~r/^scx?=/, ""),
            name not in keys,
            do: key

      assert missing == []
    end
  end

  describe "property_names/0" do
    test "has every property of the data once, but the bidi classes and the special ones", %{
      data: data
    } do
      names = property_names()

      assert Enum.uniq(names) == names

      known_names = for {name, _set} <- property_sets([{0x41, 0x41}]), do: name

      # Each name stands for the ones with the same set in the data. A bare script name is the same
      # property as the one with "scx=".
      expected_sets =
        for group_id <- [:core, :scripts, :script_extensions, :binary_properties],
            {key, index} <- data.groups[group_id].names,
            key not in ["xan", "xps", "xsp", "xuc", "xwd"],
            into: MapSet.new(),
            do: {group_id, index}

      sets =
        for name <- known_names, into: MapSet.new() do
          key =
            name
            |> String.replace("_", "")
            |> String.downcase()

          Enum.find_value(data.groups, fn {group_id, group} ->
            if index = group.names[key], do: {group_id, index}
          end)
        end

      assert sets == expected_sets
      assert length(known_names) == MapSet.size(sets)
    end

    test "leaves out special properties that are made of other ones" do
      [{"L", l}, {"Mn", mn}, {"N", n}, {"Pc", pc}, {"space", space}] =
        property_sets(@every_code_point, ["L", "Mn", "N", "Pc", "space"])

      sets =
        @every_code_point
        |> property_sets(["Xan", "Xps", "Xsp", "Xuc", "Xwd"])
        |> Map.new()

      assert sets["Xan"] == union([l, n])
      assert sets["Xwd"] == union([l, mn, n, pc])
      assert sets["Xps"] == union([space, [{0x180E, 0x180E}]])
      assert sets["Xsp"] == sets["Xps"]
      assert sets["Xuc"] == [{?$, ?$}, {?@, ?@}, {?`, ?`}, {0xA0, @max_code_point}]
    end
  end

  describe "property_sets/2" do
    test "has the sets of the data, for every code point", %{data: data} do
      for {name, group_id, key} <- [
            {"Lu", :core, "lu"},
            {"LC", :core, "l&"},
            {"sc=Grek", :scripts, "sc=greek"},
            {"scx=Grek", :script_extensions, "greek"},
            {"space", :binary_properties, "whitespace"}
          ] do
        assert property_sets(@every_code_point, [name]) == [{name, set(data, group_id, key)}]
      end
    end

    test "has only code points of the given ranges" do
      # A, B, C and a, then the first letters encoded in 2, 3 and 4 bytes.
      ranges = [{0x41, 0x43}, {0x61, 0x61}, {0xC0, 0xC1}, {0x1E00, 0x1E01}, {0x10400, 0x10401}]

      assert property_sets(ranges, ["Lu", "Ll", "Nd"]) == [
               {"Lu", [{0x41, 0x43}, {0xC0, 0xC1}, {0x1E00, 0x1E00}, {0x10400, 0x10401}]},
               {"Ll", [{0x61, 0x61}, {0x1E01, 0x1E01}]},
               {"Nd", []}
             ]
    end

    test "joins ranges where the encoding gets longer" do
      assert property_sets([{0x7E, 0x81}, {0x7FE, 0x801}, {0xFFFE, 0x10001}], ["Any"]) ==
               [{"Any", [{0x7E, 0x81}, {0x7FE, 0x801}, {0xFFFE, 0x10001}]}]
    end

    test "joins ranges over the surrogates" do
      assert property_sets([{0xD7FF, 0xE000}], ["Any"]) == [{"Any", [{0xD7FF, 0xE000}]}]
    end

    test "has nothing for surrogates only" do
      assert property_sets([{0xD800, 0xDFFF}], ["Any"]) == [{"Any", []}]
    end

    test "has empty sets for no ranges" do
      assert property_sets([], ["Any", "Lu"]) == [{"Any", []}, {"Lu", []}]
    end

    test "leaves out a name that :re refuses" do
      assert property_sets([{0x41, 0x41}], ["Lu", "Letter"]) == [{"Lu", [{0x41, 0x41}]}]
    end
  end

  test "unassigned/0", %{data: data} do
    assert unassigned() == set(data, :core, "cn")
  end

  describe "ucp_class_names/1" do
    test "gives the properties a POSIX class is made of" do
      assert ucp_class_names("digit") == ["Nd"]
      assert ucp_class_names("word") == ["L", "N", "Mn", "Pc"]
    end

    test "gives none for a class that needs no property" do
      for class <- ["ascii", "blank", "xdigit"], do: assert(ucp_class_names(class) == [])
    end

    test "gives only names with data" do
      for class <- ~w(alnum alpha cntrl digit graph lower print punct space upper word) do
        names = ucp_class_names(class)

        assert names != []
        assert names -- property_names() == []
      end
    end
  end
end
