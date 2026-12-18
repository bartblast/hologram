defmodule Hologram.Compiler.RegexUnicodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.RegexUnicode

  alias Hologram.Commons.SerializationUtils
  alias Hologram.Commons.TaskUtils
  alias Hologram.Reflection

  @cache_dir Path.join([Reflection.tmp_dir(), "tests", "compiler", "regex_unicode"])
  @cache_path Path.join(@cache_dir, Reflection.regex_unicode_file_name())

  @fixture_path "test/javascript/support/fixtures/regex_unicode_data.json"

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

  setup_all do
    [data: build()]
  end

  defp compiles?(form), do: match?({:ok, _regex}, :re.compile("\\p{#{form}}", [:unicode]))

  defp decode_classes(string) do
    string
    |> String.split(";")
    |> Enum.map_reduce(0, fn class, previous_first ->
      [delta | offsets] = decode_numbers(class)
      first = previous_first + delta
      {[first | Enum.map(offsets, &(first + &1))], first}
    end)
    |> elem(0)
  end

  defp decode_literals(literals) do
    Map.new(literals, fn {id, json} -> {to_string(id), Jason.decode!(json)} end)
  end

  defp decode_numbers(string) do
    string
    |> String.split(",", trim: true)
    |> Enum.map(&String.to_integer(&1, 36))
  end

  defp decode_set(string) do
    string
    |> decode_numbers()
    |> Enum.chunk_every(2)
    |> Enum.map_reduce(0, fn [gap, length], next ->
      {{next + gap, next + gap + length}, next + gap + length + 1}
    end)
    |> elem(0)
  end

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

  describe "literals/1" do
    test "has the groups in a fixed order", %{data: data} do
      ids = for {id, _json} <- literals(data), do: id

      assert ids == [:core, :scripts, :script_extensions, :bidi_classes, :binary_properties]
    end

    test "every group decodes to its data", %{data: data} do
      for {id, json} <- literals(data) do
        %{"s" => sets, "n" => names} = Jason.decode!(json)

        assert Enum.map(sets, &decode_set/1) == data.groups[id].sets
        assert names == data.groups[id].names
      end
    end

    test "only core has the version, the prefixes and the caseless classes", %{data: data} do
      {core, others} =
        data
        |> literals()
        |> decode_literals()
        |> Map.pop!("core")

      assert core["v"] == data.version
      assert core["p"] == data.prefixes

      assert Map.new(core["c"], fn {mode, classes} ->
               {String.to_existing_atom(mode), decode_classes(classes)}
             end) == data.caseless

      assert Enum.all?(others, fn {_id, group} -> Enum.sort(Map.keys(group)) == ["n", "s"] end)
    end

    # Run scripts/regex_unicode/generate_fixture.exs when this fails.
    test "the JavaScript tests' fixture has the same data", %{data: data} do
      fixture =
        @fixture_path
        |> File.read!()
        |> Jason.decode!()

      if fixture["core"]["v"] == data.version do
        assert decode_literals(literals(data)) == fixture
      end
    end
  end

  describe "literals_js/1 and read_or_build/2" do
    setup do
      clean_dir(@cache_dir)
    end

    test "writes the cache, then reads it", %{data: data} do
      literals = literals(data)

      assert read_or_build(@cache_dir, fn -> data end) == literals
      assert File.ls!(@cache_dir) == [Reflection.regex_unicode_file_name()]

      assert read_or_build(@cache_dir, fn -> flunk("built again") end) == literals
    end

    test "keeps the literals in memory", %{data: data} do
      literals = read_or_build(@cache_dir, fn -> data end)
      assert literals_js(@cache_dir) == literals

      File.rm!(@cache_path)

      assert literals_js(@cache_dir) == literals
      refute File.exists?(@cache_path)
    end

    test "creates the cache dir", %{data: data} do
      cache_dir = Path.join(@cache_dir, "missing")
      cache_path = Path.join(cache_dir, Reflection.regex_unicode_file_name())

      assert read_or_build(cache_dir, fn -> data end) == literals(data)
      assert File.exists?(cache_path)
    end

    test "rebuilds a cache that is damaged or has another key", %{data: data} do
      literals = literals(data)
      other_key = SerializationUtils.serialize({:other_key, [core: "{}"]})

      for content <- ["garbage", SerializationUtils.serialize(:other_term), other_key] do
        File.write!(@cache_path, content)

        assert read_or_build(@cache_dir, fn -> data end) == literals
        assert read_or_build(@cache_dir, fn -> flunk("not overwritten") end) == literals
      end
    end

    test "concurrent calls build once", %{data: data} do
      test_pid = self()

      build_fun = fn ->
        send(test_pid, :built)
        data
      end

      results =
        TaskUtils.map_concurrently(1..4, fn _i -> read_or_build(@cache_dir, build_fun) end)

      assert Enum.uniq(results) == [literals(data)]
      assert_received :built
      refute_received :built
    end
  end
end
