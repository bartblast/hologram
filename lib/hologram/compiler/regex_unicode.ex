defmodule Hologram.Compiler.RegexUnicode do
  @moduledoc false

  # The Unicode data the server's regexes answer from: the code points of each property \p{...}
  # takes, and the code points that match each other caselessly. PCRE2 has its own tables, with no
  # API to read them, so the data is found by running regexes with :re on every code point. The
  # client then gives the server's answers on any OTP version.

  alias Hologram.Commons.SerializationUtils
  alias Hologram.Commons.TaskUtils
  alias Hologram.Reflection

  # The names \p{...} takes, as PCRE2 10.48 (Unicode 17) has them. Refresh the lists when PCRE2
  # moves to a new Unicode version. A name the running PCRE2 doesn't know is left out of the data.
  #
  # - The scripts and the bidi classes come from Unicode's PropertyValueAliases.txt, and the binary
  #   properties from PropertyAliases.txt, each with its aliases.
  # - PCRE2 takes only the short names of the general categories and the bidi classes, the latter
  #   with "bidi" before them.
  # - ASCII is PCRE2's own. InCB is an enumerated property in Unicode, but PCRE2 takes it as a
  #   binary one, by its short name only.

  @general_categories ~w(
    C Cc Cf Cn Co Cs L L& LC Ll Lm Lo Lt Lu M Mc Me Mn N Nd Nl No P Pc Pd Pe Pf Pi Po Ps S Sc Sk
    Sm So Z Zl Zp Zs
  )

  @special_properties ~w(Any Xan Xps Xsp Xuc Xwd)

  @scripts ~w(
    Adlm Adlam Aghb Caucasian_Albanian Ahom Arab Arabic Armi Imperial_Aramaic Armn Armenian Avst
    Avestan Bali Balinese Bamu Bamum Bass Bassa_Vah Batk Batak Beng Bengali Berf Beria_Erfe Bhks
    Bhaiksuki Bopo Bopomofo Brah Brahmi Brai Braille Bugi Buginese Buhd Buhid Cakm Chakma Cans
    Canadian_Aboriginal Cari Carian Cham Cher Cherokee Chrs Chorasmian Copt Coptic Qaac Cpmn
    Cypro_Minoan Cprt Cypriot Cyrl Cyrillic Deva Devanagari Diak Dives_Akuru Dogr Dogra Dsrt
    Deseret Dupl Duployan Egyp Egyptian_Hieroglyphs Elba Elbasan Elym Elymaic Ethi Ethiopic Gara
    Garay Geor Georgian Glag Glagolitic Gong Gunjala_Gondi Gonm Masaram_Gondi Goth Gothic Gran
    Grantha Grek Greek Gujr Gujarati Gukh Gurung_Khema Guru Gurmukhi Hang Hangul Hani Han Hano
    Hanunoo Hatr Hatran Hebr Hebrew Hira Hiragana Hluw Anatolian_Hieroglyphs Hmng Pahawh_Hmong
    Hmnp Nyiakeng_Puachue_Hmong Hung Old_Hungarian Ital Old_Italic Java Javanese Kali Kayah_Li
    Kana Katakana Kawi Khar Kharoshthi Khmr Khmer Khoj Khojki Kits Khitan_Small_Script Knda
    Kannada Krai Kirat_Rai Kthi Kaithi Lana Tai_Tham Laoo Lao Latn Latin Lepc Lepcha Limb Limbu
    Lina Linear_A Linb Linear_B Lisu Lyci Lycian Lydi Lydian Mahj Mahajani Maka Makasar Mand
    Mandaic Mani Manichaean Marc Marchen Medf Medefaidrin Mend Mende_Kikakui Merc
    Meroitic_Cursive Mero Meroitic_Hieroglyphs Mlym Malayalam Modi Mong Mongolian Mroo Mro Mtei
    Meetei_Mayek Mult Multani Mymr Myanmar Nagm Nag_Mundari Nand Nandinagari Narb
    Old_North_Arabian Nbat Nabataean Newa Nkoo Nko Nshu Nushu Ogam Ogham Olck Ol_Chiki Onao
    Ol_Onal Orkh Old_Turkic Orya Oriya Osge Osage Osma Osmanya Ougr Old_Uyghur Palm Palmyrene
    Pauc Pau_Cin_Hau Perm Old_Permic Phag Phags_Pa Phli Inscriptional_Pahlavi Phlp
    Psalter_Pahlavi Phnx Phoenician Plrd Miao Prti Inscriptional_Parthian Rjng Rejang Rohg
    Hanifi_Rohingya Runr Runic Samr Samaritan Sarb Old_South_Arabian Saur Saurashtra Sgnw
    SignWriting Shaw Shavian Shrd Sharada Sidd Siddham Sidt Sidetic Sind Khudawadi Sinh Sinhala
    Sogd Sogdian Sogo Old_Sogdian Sora Sora_Sompeng Soyo Soyombo Sund Sundanese Sunu Sunuwar
    Sylo Syloti_Nagri Syrc Syriac Tagb Tagbanwa Takr Takri Tale Tai_Le Talu New_Tai_Lue Taml
    Tamil Tang Tangut Tavt Tai_Viet Tayo Tai_Yo Telu Telugu Tfng Tifinagh Tglg Tagalog Thaa
    Thaana Thai Tibt Tibetan Tirh Tirhuta Tnsa Tangsa Todr Todhri Tols Tolong_Siki Toto Tutg
    Tulu_Tigalari Ugar Ugaritic Vaii Vai Vith Vithkuqi Wara Warang_Citi Wcho Wancho Xpeo
    Old_Persian Xsux Cuneiform Yezi Yezidi Yiii Yi Zanb Zanabazar_Square Zinh Inherited Qaai
    Zyyy Common Zzzz Unknown
  )

  @bidi_classes ~w(
    bidiAL bidiAN bidiB bidiBN bidiCS bidiEN bidiES bidiET bidiFSI bidiL bidiLRE bidiLRI bidiLRO
    bidiNSM bidiON bidiPDF bidiPDI bidiR bidiRLE bidiRLI bidiRLO bidiS bidiWS
  )

  @binary_properties ~w(
    AHex ASCII_Hex_Digit Alpha Alphabetic ASCII Bidi_C Bidi_Control Bidi_M Bidi_Mirrored Cased
    CI Case_Ignorable CWCF Changes_When_Casefolded CWCM Changes_When_Casemapped CWL
    Changes_When_Lowercased CWT Changes_When_Titlecased CWU Changes_When_Uppercased Dash Dep
    Deprecated DI Default_Ignorable_Code_Point Dia Diacritic EBase Emoji_Modifier_Base EComp
    Emoji_Component EMod Emoji_Modifier Emoji EPres Emoji_Presentation Ext Extender ExtPict
    Extended_Pictographic Gr_Base Grapheme_Base Gr_Ext Grapheme_Extend Gr_Link Grapheme_Link Hex
    Hex_Digit ID_Compat_Math_Continue ID_Compat_Math_Start IDC ID_Continue Ideo Ideographic IDS
    ID_Start IDSB IDS_Binary_Operator IDST IDS_Trinary_Operator IDSU IDS_Unary_Operator InCB
    Join_C Join_Control LOE Logical_Order_Exception Lower Lowercase Math MCM
    Modifier_Combining_Mark NChar Noncharacter_Code_Point Pat_Syn Pattern_Syntax Pat_WS
    Pattern_White_Space PCM Prepended_Concatenation_Mark QMark Quotation_Mark Radical RI
    Regional_Indicator SD Soft_Dotted STerm Sentence_Terminal Term Terminal_Punctuation UIdeo
    Unified_Ideograph Upper Uppercase VS Variation_Selector WSpace White_Space space XIDC
    XID_Continue XIDS XID_Start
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

  # Every code point with a caseless partner has one of these properties.
  @cased_properties ["Cased", "Changes_When_Casemapped", "LC"]

  @group_ids [:core, :scripts, :script_extensions, :bidi_classes, :binary_properties]

  @max_code_point 0x10FFFF
  @surrogates_first 0xD800
  @surrogates_last 0xDFFF
  @surrogates_count @surrogates_last - @surrogates_first + 1

  # Where the code points encoded in 2, 3 and 4 bytes start in the subject of every code point.
  @two_bytes_offset 0x80
  @three_bytes_offset @two_bytes_offset + (0x800 - 0x80) * 2
  @four_bytes_offset @three_bytes_offset + (0x10000 - 0x800 - @surrogates_count) * 3

  @typedoc """
  The code points of a property: sorted ranges that don't touch, each with its first and last code
  point. A range can go over the surrogates, which no subject holds.
  """
  @type set :: [{non_neg_integer, non_neg_integer}]

  @typedoc """
  The different sets of a group, and the index of each property's set by the property's key: its
  name the way PCRE2 compares names (see `key/1`), with `sc=` or `scx=` before it for a script that
  is looked up by that prefix.
  """
  @type group :: %{sets: [set], names: %{String.t() => non_neg_integer}}

  @typedoc """
  The code points that match each other caselessly, sorted, in classes sorted by their first code
  point. A code point that only matches itself is in no class.
  """
  @type caseless_classes :: [[non_neg_integer]]

  @typedoc """
  The JSON object of each group, in the order the client loads them.
  """
  @type literals :: [{atom, String.t()}]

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
  Builds the Unicode data of the PCRE2 the running `:re` uses. It runs over a thousand scans of every code
  point, which takes several seconds, and longer on a machine with few cores.
  """
  @spec build() :: data
  def build do
    subject = all_code_points()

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
  Encodes the data as JSON objects, one per group, for the client's `RegexUnicodeData`. Sets and
  classes are strings of base 36 numbers separated by ",".

  - `s` - the list of the group's sets. A set has two numbers per range: the gap after the previous
    range (for the first one, its first code point) and the range's length minus 1. An empty set is
    an empty string.
  - `n` - the index of each property's set, by the property's key
  - `v` and `p` - in `core` only: the version and the prefixes
  - `c` - in `core` only: the caseless classes by mode, each mode's classes joined with ";". A class
    is its first code point minus the one of the class before it (minus 0 for the first class), then
    the other members, each minus the first one.
  """
  @spec literals(data) :: literals
  def literals(data) do
    caseless = Map.new(data.caseless, fn {mode, classes} -> {mode, encode_classes(classes)} end)

    core = [
      v: data.version,
      p: sorted_object(data.prefixes),
      c: sorted_object(caseless)
    ]

    for id <- @group_ids do
      fields = if id == :core, do: core, else: []
      {id, encode_group(data.groups[id], fields)}
    end
  end

  @doc """
  Returns the literals of the running `:re`'s data, cached in memory and in the given dir.
  """
  @spec literals_js(String.t()) :: literals
  def literals_js(cache_dir) do
    key = {__MODULE__, :literals, cache_key()}

    case :persistent_term.get(key, nil) do
      nil ->
        literals = read_or_build(cache_dir)
        :persistent_term.put(key, literals)
        literals

      literals ->
        literals
    end
  end

  @doc """
  Returns the literals cached in the given dir. When there are none, or they are for another PCRE2,
  OTP or version of this module, they are made from the data the given function builds, and cached.
  """
  @spec read_or_build(String.t(), (-> data)) :: literals
  def read_or_build(cache_dir, build_fun \\ &build/0) do
    path = Path.join(cache_dir, Reflection.regex_unicode_file_name())

    # Read again under the lock, since another process may have written the file while this one
    # waited.
    with nil <- read_cache(path) do
      :global.trans(
        {{__MODULE__, :build}, self()},
        fn -> read_cache(path) || build_cache(path, build_fun) end,
        [node()]
      )
    end
  end

  # Every code point but the surrogates, which UTF-8 can't encode.
  defp all_code_points do
    for range <- [0..(@surrogates_first - 1), (@surrogates_last + 1)..@max_code_point],
        code_point <- range,
        into: <<>>,
        do: <<code_point::utf8>>
  end

  defp build_byte_caseless_classes(opts) do
    subject = for byte <- 0..0xFF, into: <<>>, do: <<byte>>

    caseless_classes(0..0xFF, fn byte ->
      for {offset, 1} <- scan(subject, "\\x{#{hex(byte)}}", opts), do: offset
    end)
  end

  defp build_cache(path, build_fun) do
    literals = literals(build_fun.())

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    # The lock holds on this node only. Two OS processes that write at once, like two test runs, need
    # temporary files of their own, so FileUtils.write_atomically!/2 won't do.
    tmp_path = "#{path}.#{System.pid()}.tmp"
    File.write!(tmp_path, SerializationUtils.serialize({cache_key(), literals}))
    File.rename!(tmp_path, path)

    literals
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
    for {prefix, key_start, value} <- @prefix_candidates,
        match?({:ok, _regex}, compile_property("#{prefix}=#{value}")),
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

  defp cache_key do
    {:re.version(), System.otp_release(), :erlang.system_info(:version),
     __MODULE__.module_info(:md5)}
  end

  defp caseless_classes(code_points, partners_fun) do
    code_points
    |> TaskUtils.map_concurrently(partners_fun)
    |> Enum.filter(&match?([_first, _second | _rest], &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The code point that the byte at the given offset of all_code_points/0 is a part of.
  defp code_point_at(offset) when offset < @two_bytes_offset, do: offset

  defp code_point_at(offset) when offset < @three_bytes_offset do
    0x80 + div(offset - @two_bytes_offset, 2)
  end

  defp code_point_at(offset) when offset < @four_bytes_offset do
    code_point = 0x800 + div(offset - @three_bytes_offset, 3)

    if code_point < @surrogates_first, do: code_point, else: code_point + @surrogates_count
  end

  defp code_point_at(offset), do: 0x10000 + div(offset - @four_bytes_offset, 4)

  # The forms come from the lists above, never from input.
  # sobelow_skip ["DOS.Regex"]
  defp compile_property(form, quantifier \\ "") do
    :re.compile("\\p{#{form}}#{quantifier}", [:unicode])
  end

  defp encode_classes(classes) do
    {encoded, _last_first} =
      Enum.map_reduce(classes, 0, fn [first | rest], previous_first ->
        {encode_numbers([first - previous_first | Enum.map(rest, &(&1 - first))]), first}
      end)

    Enum.join(encoded, ";")
  end

  defp encode_group(group, fields) do
    object = fields ++ [s: Enum.map(group.sets, &encode_set/1), n: sorted_object(group.names)]

    object
    |> Jason.OrderedObject.new()
    |> Jason.encode!()
  end

  defp encode_numbers(numbers), do: Enum.map_join(numbers, ",", &Integer.to_string(&1, 36))

  defp encode_set(set) do
    {numbers, _next} =
      Enum.flat_map_reduce(set, 0, fn {first, last}, next ->
        {[first - next, last - first], last + 1}
      end)

    encode_numbers(numbers)
  end

  # The names with their keys. Aliases that PCRE2 reads as the same name are kept once.
  defp forms(names, prefix \\ "") do
    names
    |> Enum.map(fn name -> {prefix <> key(name), prefix <> name} end)
    |> Enum.uniq_by(fn {key, _form} -> key end)
  end

  defp hex(code_point), do: Integer.to_string(code_point, 16)

  # PCRE2 ignores the case of ASCII letters, whitespace, "-" and "_" in names.
  defp key(name) do
    name
    |> String.replace([" ", "\t", "\n", "\v", "\f", "\r", "-", "_"], "")
    |> String.downcase(:ascii)
  end

  # Gives :error for a name that this PCRE2 doesn't know.
  defp property_set(subject, form) do
    case compile_property(form, "+") do
      {:ok, regex} ->
        set =
          for {offset, length} <- scan(subject, regex, []) do
            {code_point_at(offset), code_point_at(offset + length - 1)}
          end

        {:ok, set}

      {:error, _reason} ->
        :error
    end
  end

  # Gives nil when there is no cache file, or it's damaged or has another key.
  defp read_cache(path) do
    key = cache_key()

    with {:ok, binary} <- File.read(path),
         {^key, literals} <- SerializationUtils.deserialize(binary, true) do
      literals
    else
      _no_cache -> nil
    end
  rescue
    ArgumentError -> nil
  end

  # The offset and the length of each match. Without :report_errors, a match that hits a limit of
  # PCRE2 would look like no match.
  defp scan(subject, regex, opts) do
    case :re.run(subject, regex, [:global, :report_errors, {:capture, :first, :index} | opts]) do
      {:match, matches} -> Enum.map(matches, fn [match] -> match end)
      :nomatch -> []
    end
  end

  # A map's own order can differ between builds.
  defp sorted_object(map) do
    map
    |> Enum.sort()
    |> Jason.OrderedObject.new()
  end
end
