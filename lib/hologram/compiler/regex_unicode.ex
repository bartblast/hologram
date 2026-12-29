defmodule Hologram.Compiler.RegexUnicode do
  @moduledoc false

  # The Unicode data the server's regexes answer from: the code points of each property \p{...}
  # takes, and the code points that match each other caselessly. PCRE2 has its own tables, with no
  # API to read them, so the data is found by running regexes with :re on every code point. The
  # client then gives the server's answers on any OTP version.

  alias Hologram.Commons.TaskUtils

  defmodule Names do
    @moduledoc false

    # The functions the lists of names are read with. They have their own module, because a module
    # can't call its own functions while it compiles.

    @doc """
    Returns the name each spelling of the given properties stands for, their first one with the given
    prefix, by the spelling's key with that prefix.
    """
    @spec by_key([String.t()], String.t(), String.t()) :: %{String.t() => String.t()}
    def by_key(properties, name_prefix \\ "", key_prefix \\ "") do
      for property <- properties,
          spellings = String.split(property, "/"),
          spelling <- spellings,
          into: %{},
          do: {key_prefix <> key(spelling), name_prefix <> hd(spellings)}
    end

    @doc """
    Returns the given name the way PCRE2 compares names: it ignores the case of ASCII letters,
    whitespace, "-" and "_".
    """
    @spec key(String.t()) :: String.t()
    def key(name) do
      name
      |> String.replace([" ", "\t", "\n", "\v", "\f", "\r", "-", "_"], "")
      |> String.downcase(:ascii)
    end
  end

  # The names \p{...} takes, as PCRE2 10.48 (Unicode 17) has them. Refresh the lists when PCRE2
  # moves to a new Unicode version. A name the running PCRE2 doesn't know is left out of the data.
  #
  # - The scripts and the bidi classes come from Unicode's PropertyValueAliases.txt, and the binary
  #   properties from PropertyAliases.txt, each with its aliases.
  # - PCRE2 takes only the short names of the general categories and the bidi classes, the latter
  #   with "bidi" before them.
  # - The spellings of one property are joined with "/", first the one that stands for the property
  #   in parsed regexes and property_names/0, which JS regexes take too when they have the property.
  # - ASCII is PCRE2's own. InCB is an enumerated property in Unicode, but PCRE2 takes it as a
  #   binary one, by its short name only.

  @general_categories ~w(
    C Cc Cf Cn Co Cs L LC/L& Ll Lm Lo Lt Lu M Mc Me Mn N Nd Nl No P Pc Pd Pe Pf Pi Po Ps S Sc Sk
    Sm So Z Zl Zp Zs
  )

  @special_properties ~w(Any Xan Xps Xsp Xuc Xwd)

  @scripts ~w(
    Adlm/Adlam Aghb/Caucasian_Albanian Ahom Arab/Arabic Armi/Imperial_Aramaic Armn/Armenian
    Avst/Avestan Bali/Balinese Bamu/Bamum Bass/Bassa_Vah Batk/Batak Beng/Bengali Berf/Beria_Erfe
    Bhks/Bhaiksuki Bopo/Bopomofo Brah/Brahmi Brai/Braille Bugi/Buginese Buhd/Buhid Cakm/Chakma
    Cans/Canadian_Aboriginal Cari/Carian Cham Cher/Cherokee Chrs/Chorasmian Copt/Coptic/Qaac
    Cpmn/Cypro_Minoan Cprt/Cypriot Cyrl/Cyrillic Deva/Devanagari Diak/Dives_Akuru Dogr/Dogra
    Dsrt/Deseret Dupl/Duployan Egyp/Egyptian_Hieroglyphs Elba/Elbasan Elym/Elymaic Ethi/Ethiopic
    Gara/Garay Geor/Georgian Glag/Glagolitic Gong/Gunjala_Gondi Gonm/Masaram_Gondi Goth/Gothic
    Gran/Grantha Grek/Greek Gujr/Gujarati Gukh/Gurung_Khema Guru/Gurmukhi Hang/Hangul Hani/Han
    Hano/Hanunoo Hatr/Hatran Hebr/Hebrew Hira/Hiragana Hluw/Anatolian_Hieroglyphs
    Hmng/Pahawh_Hmong Hmnp/Nyiakeng_Puachue_Hmong Hung/Old_Hungarian Ital/Old_Italic
    Java/Javanese Kali/Kayah_Li Kana/Katakana Kawi Khar/Kharoshthi Khmr/Khmer Khoj/Khojki
    Kits/Khitan_Small_Script Knda/Kannada Krai/Kirat_Rai Kthi/Kaithi Lana/Tai_Tham Laoo/Lao
    Latn/Latin Lepc/Lepcha Limb/Limbu Lina/Linear_A Linb/Linear_B Lisu Lyci/Lycian Lydi/Lydian
    Mahj/Mahajani Maka/Makasar Mand/Mandaic Mani/Manichaean Marc/Marchen Medf/Medefaidrin
    Mend/Mende_Kikakui Merc/Meroitic_Cursive Mero/Meroitic_Hieroglyphs Mlym/Malayalam Modi
    Mong/Mongolian Mroo/Mro Mtei/Meetei_Mayek Mult/Multani Mymr/Myanmar Nagm/Nag_Mundari
    Nand/Nandinagari Narb/Old_North_Arabian Nbat/Nabataean Newa Nkoo/Nko Nshu/Nushu Ogam/Ogham
    Olck/Ol_Chiki Onao/Ol_Onal Orkh/Old_Turkic Orya/Oriya Osge/Osage Osma/Osmanya
    Ougr/Old_Uyghur Palm/Palmyrene Pauc/Pau_Cin_Hau Perm/Old_Permic Phag/Phags_Pa
    Phli/Inscriptional_Pahlavi Phlp/Psalter_Pahlavi Phnx/Phoenician Plrd/Miao
    Prti/Inscriptional_Parthian Rjng/Rejang Rohg/Hanifi_Rohingya Runr/Runic Samr/Samaritan
    Sarb/Old_South_Arabian Saur/Saurashtra Sgnw/SignWriting Shaw/Shavian Shrd/Sharada
    Sidd/Siddham Sidt/Sidetic Sind/Khudawadi Sinh/Sinhala Sogd/Sogdian Sogo/Old_Sogdian
    Sora/Sora_Sompeng Soyo/Soyombo Sund/Sundanese Sunu/Sunuwar Sylo/Syloti_Nagri Syrc/Syriac
    Tagb/Tagbanwa Takr/Takri Tale/Tai_Le Talu/New_Tai_Lue Taml/Tamil Tang/Tangut Tavt/Tai_Viet
    Tayo/Tai_Yo Telu/Telugu Tfng/Tifinagh Tglg/Tagalog Thaa/Thaana Thai Tibt/Tibetan
    Tirh/Tirhuta Tnsa/Tangsa Todr/Todhri Tols/Tolong_Siki Toto Tutg/Tulu_Tigalari Ugar/Ugaritic
    Vaii/Vai Vith/Vithkuqi Wara/Warang_Citi Wcho/Wancho Xpeo/Old_Persian Xsux/Cuneiform
    Yezi/Yezidi Yiii/Yi Zanb/Zanabazar_Square Zinh/Inherited/Qaai Zyyy/Common Zzzz/Unknown
  )

  @bidi_classes ~w(
    bidiAL bidiAN bidiB bidiBN bidiCS bidiEN bidiES bidiET bidiFSI bidiL bidiLRE bidiLRI bidiLRO
    bidiNSM bidiON bidiPDF bidiPDI bidiR bidiRLE bidiRLI bidiRLO bidiS bidiWS
  )

  @binary_properties ~w(
    AHex/ASCII_Hex_Digit Alpha/Alphabetic ASCII Bidi_C/Bidi_Control Bidi_M/Bidi_Mirrored Cased
    CI/Case_Ignorable CWCF/Changes_When_Casefolded CWCM/Changes_When_Casemapped
    CWL/Changes_When_Lowercased CWT/Changes_When_Titlecased CWU/Changes_When_Uppercased Dash
    Dep/Deprecated DI/Default_Ignorable_Code_Point Dia/Diacritic EBase/Emoji_Modifier_Base
    EComp/Emoji_Component EMod/Emoji_Modifier Emoji EPres/Emoji_Presentation Ext/Extender
    ExtPict/Extended_Pictographic Gr_Base/Grapheme_Base Gr_Ext/Grapheme_Extend
    Gr_Link/Grapheme_Link Hex/Hex_Digit ID_Compat_Math_Continue ID_Compat_Math_Start
    IDC/ID_Continue Ideo/Ideographic IDS/ID_Start IDSB/IDS_Binary_Operator
    IDST/IDS_Trinary_Operator IDSU/IDS_Unary_Operator InCB Join_C/Join_Control
    LOE/Logical_Order_Exception Lower/Lowercase Math MCM/Modifier_Combining_Mark
    NChar/Noncharacter_Code_Point Pat_Syn/Pattern_Syntax Pat_WS/Pattern_White_Space
    PCM/Prepended_Concatenation_Mark QMark/Quotation_Mark Radical RI/Regional_Indicator
    SD/Soft_Dotted STerm/Sentence_Terminal Term/Terminal_Punctuation UIdeo/Unified_Ideograph
    Upper/Uppercase VS/Variation_Selector space/White_Space/WSpace XIDC/XID_Continue
    XIDS/XID_Start
  )

  # The names to try before "=", each with what the value's key is appended to and a value to try
  # it with. The ones PCRE2 refuses are left out of the data. PCRE2 reads bc=AL as bidiAL.
  @prefix_candidates [
    {"sc", "sc=", "Latin"},
    {"script", "sc=", "Latin"},
    {"scx", "scx=", "Latin"},
    {"scriptextensions", "scx=", "Latin"},
    {"bc", "bidi", "L"},
    {"bidiclass", "bidi", "L"},
    {"bidic", "bidi", "L"}
  ]

  # The name each spelling stands for, by the spelling's key. A bare script name stands for the script
  # extensions.
  @canonical_names Enum.reduce(
                     [
                       Names.by_key(@general_categories),
                       Names.by_key(@special_properties),
                       Names.by_key(@bidi_classes),
                       Names.by_key(@binary_properties),
                       Names.by_key(@scripts, "scx="),
                       Names.by_key(@scripts, "sc=", "sc="),
                       Names.by_key(@scripts, "scx=", "scx=")
                     ],
                     &Map.merge/2
                   )

  # Every code point with a caseless partner has one of these properties.
  @cased_properties ["Cased", "Changes_When_Casemapped", "LC"]

  # The properties the POSIX classes are made of with ucp, where PCRE2 reads them by Unicode. The
  # classes that aren't here need no property: ascii, blank and xdigit.
  #
  # WARNING: must have the names of the client's UCP_POSIX_SETS (regex_auto_possessifier.mjs).
  @ucp_posix_classes %{
    "alnum" => ["L", "N"],
    "alpha" => ["L"],
    "cntrl" => ["Cc"],
    "digit" => ["Nd"],
    "graph" => ["Z", "Cc", "Cn", "Co", "Cs"],
    "lower" => ["Ll"],
    "print" => ["Zl", "Zp", "Cc", "Cn", "Co", "Cs"],
    "punct" => ["P"],
    "space" => ["space"],
    "upper" => ["Lu"],
    "word" => ["L", "N", "Mn", "Pc"]
  }

  @max_code_point 0x10FFFF
  @surrogates_first 0xD800
  @surrogates_last 0xDFFF

  @all_code_points [{0, @max_code_point}]

  # The code points a subject can hold, by the number of bytes UTF-8 encodes them in.
  @encodings [
    {0, 0x7F, 1},
    {0x80, 0x7FF, 2},
    {0x800, @surrogates_first - 1, 3},
    {@surrogates_last + 1, 0xFFFF, 3},
    {0x10000, @max_code_point, 4}
  ]

  @typedoc """
  The code points of a property: sorted ranges that don't touch, each with its first and last code
  point. A range can go over the surrogates, which no subject holds.
  """
  @type set :: [{non_neg_integer, non_neg_integer}]

  @typedoc """
  The different sets of a group, and the index of each property's set by the property's key: its
  name the way PCRE2 compares names (see `Names.key/1`), with `sc=` or `scx=` before it for a script
  that is looked up by that prefix.
  """
  @type group :: %{sets: [set], names: %{String.t() => non_neg_integer}}

  @typedoc """
  The code points that match each other caselessly, sorted, in classes sorted by their first code
  point. A code point that only matches itself is in no class.
  """
  @type caseless_classes :: [[non_neg_integer]]

  @typedoc """
  - `version` - what `:re.version/0` returns
  - `prefixes` - the key of each prefix a property name can have, with what the key of the value
    after it is appended to
  - `caseless` - the caseless classes in unicode mode (`utf`), and those of bytes with the `ucp`
    option (`ucp`) and without it (`ascii`)
  - `groups` - the properties. No key is in two groups.
  """
  @type data :: %{
          version: String.t(),
          prefixes: %{String.t() => String.t()},
          caseless: %{
            utf: caseless_classes,
            ucp: caseless_classes,
            ascii: caseless_classes
          },
          groups: %{
            core: group,
            scripts: group,
            script_extensions: group,
            bidi_classes: group,
            binary_properties: group
          }
        }

  @doc """
  Returns the name of each bidi class, like `bidiAL`. The running PCRE2 may not know some of them.
  """
  @spec bidi_class_names() :: [String.t()]
  def bidi_class_names, do: @bidi_classes

  @doc """
  Builds the Unicode data of the PCRE2 the running `:re` uses. It runs over a thousand scans of
  every code point, which takes several seconds, and longer on a machine with few cores.
  """
  @spec build() :: data
  def build do
    subject = subject(@all_code_points)

    %{
      version: :re.version(),
      prefixes: build_prefixes(),
      caseless: %{
        utf: build_utf_caseless_classes(subject),
        ucp: build_byte_caseless_classes([:caseless, :ucp]),
        ascii: build_byte_caseless_classes([:caseless])
      },
      groups: build_groups(subject)
    }
  end

  @doc """
  Returns the name that stands for the property with the given spelling, the text between the braces
  of `\\p{...}` without a leading `^`, or `:error` when PCRE2 has no such property. A script comes
  with `sc=` or `scx=` before it, and a bare script name stands for its extensions.

  Meant for the spellings in patterns that compile: a name the running PCRE2 doesn't know yet has
  a result too.

  WARNING: must give the same names as the client's `canonicalPropertyName()` in
  `regex_property_names.mjs`.
  """
  @spec canonical_name(String.t()) :: {:ok, String.t()} | :error
  def canonical_name(spelling) do
    case String.split(spelling, [":", "="], parts: 2) do
      [name] ->
        Map.fetch(@canonical_names, Names.key(name))

      [prefix, value] ->
        with {:ok, key_start} <- fetch_key_start(Names.key(prefix)) do
          Map.fetch(@canonical_names, key_start <> Names.key(value))
        end
    end
  end

  @doc """
  Returns the names of the properties whose data the client needs to match the given one, itself
  included when it has data of its own (see `property_names/0` and `bidi_class_names/0`). A caseless
  regex matches `Ll`, `Lt` and `Lu` as `LC`.

  ## Examples

      iex> data_names("Xan")
      ["L", "N"]

      iex> data_names("Lu")
      ["LC", "Lu"]
  """
  @spec data_names(String.t()) :: [String.t()]
  def data_names(name) when name in ["Any", "Xuc"], do: []

  def data_names("Xan"), do: ["L", "N"]

  def data_names(name) when name in ["Xps", "Xsp"], do: ["space"]

  def data_names("Xwd"), do: ["L", "Mn", "N", "Pc"]

  def data_names(name) when name in ["Ll", "Lt", "Lu"], do: ["LC", name]

  def data_names(name), do: [name]

  @doc """
  Builds the JS literal with the names the running PCRE2 takes, which the client resolves the
  spellings in patterns with:

    * `names` - the properties but the scripts, separated by spaces, each with its spellings
      separated by `/`, first the one that stands for the property
    * `prefixes` - the key of each prefix a name can have, with what the key of the value after it is
      appended to
    * `scripts` - the scripts, like `names`
  """
  @spec names_literal() :: String.t()
  def names_literal do
    names =
      known_spellings(
        Enum.concat([
          @general_categories,
          @special_properties,
          @bidi_classes,
          @binary_properties
        ])
      )

    prefixes =
      Enum.map_join(build_prefixes(), ",", fn {prefix, key_start} ->
        ~s'#{prefix}:"#{key_start}"'
      end)

    ~s'{names:"#{names}",prefixes:{#{prefixes}},scripts:"#{known_spellings(@scripts)}"}'
  end

  @doc """
  Returns the name of each property but the bidi classes and PCRE2's own `Xan`, `Xps`, `Xsp`, `Xuc`
  and `Xwd`, which are made of other properties and fixed characters. A property is there once,
  whatever its spellings, and a script twice: as `sc=...` and, with its extensions, as `scx=...`. The
  running PCRE2 may not know some of them.
  """
  @spec property_names() :: [String.t()]
  def property_names do
    scripts = first_spellings(@scripts)

    Enum.concat([
      ["Any" | first_spellings(@general_categories)],
      Enum.map(scripts, &"sc=#{&1}"),
      Enum.map(scripts, &"scx=#{&1}"),
      first_spellings(@binary_properties)
    ])
  end

  @doc """
  Returns the code points of the given sorted ranges that each of the given properties has, by the
  property's name. A property the running PCRE2 doesn't know is left out.
  """
  @spec property_sets(set, [String.t()]) :: [{String.t(), set}]
  def property_sets(ranges, names \\ property_names()) do
    subject = subject(ranges)

    sets = TaskUtils.map_concurrently(names, &{&1, property_set(subject, &1)})

    for {name, {:ok, set}} <- sets, do: {name, set}
  end

  @doc """
  Returns the names of the properties that the given POSIX class is made of in a regex with ucp. None
  for a class that needs no property.

  ## Examples

      iex> ucp_class_names("alnum")
      ["L", "N"]

      iex> ucp_class_names("blank")
      []
  """
  @spec ucp_class_names(String.t()) :: [String.t()]
  def ucp_class_names(class), do: Map.get(@ucp_posix_classes, class, [])

  @doc """
  Returns the code points that are unassigned in the PCRE2 the running `:re` uses.
  """
  @spec unassigned() :: set
  def unassigned do
    {:ok, set} = property_set(subject(@all_code_points), "Cn")
    set
  end

  # Adds a range to the reversed ranges, joined with the previous one when nothing but surrogates is
  # between them.
  defp add_range([{previous_first, previous_last} | rest], first, last)
       when first == previous_last + 1
       when previous_last == @surrogates_first - 1 and first == @surrogates_last + 1 do
    [{previous_first, last} | rest]
  end

  defp add_range(ranges, first, last), do: [{first, last} | ranges]

  defp build_byte_caseless_classes(opts) do
    subject = for byte <- 0..0xFF, into: <<>>, do: <<byte>>

    caseless_classes(0..0xFF, fn byte ->
      for {offset, 1} <- scan(subject, "\\x{#{hex(byte)}}", opts), do: offset
    end)
  end

  defp build_group(forms, sets_by_form) do
    entries =
      for {key, form} <- forms, {:ok, set} <- [Map.fetch!(sets_by_form, form)], do: {key, set}

    sets =
      entries
      |> Enum.map(fn {_key, set} -> set end)
      |> Enum.uniq()

    indexes =
      sets
      |> Enum.with_index()
      |> Map.new()

    %{sets: sets, names: Map.new(entries, fn {key, set} -> {key, indexes[set]} end)}
  end

  # A bare script name stands for the script extensions.
  defp build_groups(subject) do
    forms = %{
      core: forms(@general_categories ++ @special_properties),
      scripts: forms(@scripts, "sc="),
      script_extensions: forms(@scripts) ++ forms(@scripts, "scx="),
      bidi_classes: forms(@bidi_classes),
      binary_properties: forms(@binary_properties)
    }

    # The forms of all the groups are scanned together, so that no scheduler waits for the last
    # scans of a group.
    sets_by_form =
      forms
      |> Enum.flat_map(fn {_group, group_forms} -> group_forms end)
      |> TaskUtils.map_concurrently(fn {_key, form} -> {form, property_set(subject, form)} end)
      |> Map.new()

    Map.new(forms, fn {group, group_forms} -> {group, build_group(group_forms, sets_by_form)} end)
  end

  defp build_prefixes do
    for {prefix, _key_start, _value} <- @prefix_candidates,
        {:ok, key_start} <- [fetch_key_start(prefix)],
        into: %{},
        do: {prefix, key_start}
  end

  defp build_utf_caseless_classes(subject) do
    candidates =
      @cased_properties
      |> Enum.flat_map(fn name ->
        {:ok, set} = property_set(subject, name)
        Enum.flat_map(set, fn {first, last} -> Enum.to_list(first..last) end)
      end)
      |> Enum.uniq()
      |> Enum.sort()

    candidates_subject = List.to_string(candidates)

    caseless_classes(candidates, fn code_point ->
      for {offset, length} <-
            scan(candidates_subject, "\\x{#{hex(code_point)}}", [:unicode, :caseless]) do
        <<partner::utf8>> = binary_part(candidates_subject, offset, length)
        partner
      end
    end)
  end

  defp caseless_classes(code_points, partners_fun) do
    code_points
    |> TaskUtils.map_concurrently(partners_fun)
    |> Enum.filter(&match?([_first, _second | _rest], &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The forms come from the lists above, never from input.
  # sobelow_skip ["DOS.Regex"]
  defp compile_property(form, quantifier \\ "") do
    :re.compile("\\p{#{form}}#{quantifier}", [:unicode])
  end

  # Gives :error for a prefix that this PCRE2 doesn't know.
  defp fetch_key_start(prefix) do
    with {_prefix, key_start, value} <- List.keyfind(@prefix_candidates, prefix, 0, :error),
         true <- known?("#{prefix}=#{value}") do
      {:ok, key_start}
    else
      _unknown -> :error
    end
  end

  defp first_spellings(properties) do
    Enum.map(properties, fn property ->
      property
      |> String.split("/")
      |> hd()
    end)
  end

  # The names with their keys. Aliases that PCRE2 reads as the same name are kept once.
  defp forms(names, prefix \\ "") do
    names
    |> Enum.flat_map(&String.split(&1, "/"))
    |> Enum.map(fn name -> {prefix <> Names.key(name), prefix <> name} end)
    |> Enum.uniq_by(fn {key, _form} -> key end)
  end

  defp hex(code_point), do: Integer.to_string(code_point, 16)

  defp known?(form), do: match?({:ok, _regex}, compile_property(form))

  # The properties without the spellings the running PCRE2 refuses, separated by spaces. The first
  # spelling names the property, so a property is left out when that one is refused.
  defp known_spellings(properties) do
    properties
    |> Enum.map(&String.split(&1, "/"))
    |> Enum.filter(fn [name | _aliases] -> known?(name) end)
    |> Enum.map_join(" ", fn spellings ->
      spellings
      |> Enum.filter(&known?/1)
      |> Enum.join("/")
    end)
  end

  # The ranges of code points that the matches cover. A match goes over the end of a segment when the
  # next one matches too. Both lists are sorted.
  defp matched_ranges(matches, segments, ranges \\ [])

  defp matched_ranges([], _segments, ranges), do: Enum.reverse(ranges)

  defp matched_ranges([{offset, _length} | _rest] = matches, [segment | segments], ranges)
       when offset >= segment.offset + segment.size do
    matched_ranges(matches, segments, ranges)
  end

  defp matched_ranges([{offset, length} | rest], [segment | next_segments] = segments, ranges) do
    segment_end = segment.offset + segment.size
    match_end = min(offset + length, segment_end)

    first = segment.first + div(offset - segment.offset, segment.width)
    last = segment.first + div(match_end - segment.offset, segment.width) - 1
    new_ranges = add_range(ranges, first, last)

    if offset + length > segment_end do
      remaining_match = {segment_end, offset + length - segment_end}
      matched_ranges([remaining_match | rest], next_segments, new_ranges)
    else
      matched_ranges(rest, segments, new_ranges)
    end
  end

  # Gives :error for a name that this PCRE2 doesn't know.
  defp property_set(subject, form) do
    case compile_property(form, "+") do
      {:ok, regex} ->
        {:ok, matched_ranges(scan(subject.text, regex, []), subject.segments)}

      {:error, _reason} ->
        :error
    end
  end

  # The offset and the length of each match. Without :report_errors, a match that hits a limit of
  # PCRE2 would look like no match.
  defp scan(subject, regex, opts) do
    case :re.run(subject, regex, [:global, :report_errors, {:capture, :first, :index} | opts]) do
      {:match, matches} -> Enum.map(matches, fn [match] -> match end)
      :nomatch -> []
    end
  end

  # The text to scan for the code points of the given sorted ranges, and what turns an offset in it
  # into a code point: segments of successive code points that are encoded in the same number of
  # bytes. The surrogates are left out, since UTF-8 can't encode them.
  defp subject(ranges) do
    segment_ranges =
      for {first, last} <- ranges,
          {encoding_first, encoding_last, width} <- @encodings,
          first <= encoding_last and encoding_first <= last,
          do: {max(first, encoding_first), min(last, encoding_last), width}

    {segments, _size} =
      Enum.map_reduce(segment_ranges, 0, fn {first, last, width}, offset ->
        size = (last - first + 1) * width
        {%{offset: offset, size: size, first: first, width: width}, offset + size}
      end)

    text =
      for {first, last, _width} <- segment_ranges,
          code_point <- first..last,
          into: <<>>,
          do: <<code_point::utf8>>

    %{text: text, segments: segments}
  end
end
