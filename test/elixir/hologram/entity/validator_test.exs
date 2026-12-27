defmodule Hologram.Entity.ValidatorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Entity.Validator

  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module10
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module19
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module29
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module30
  alias Hologram.Test.Fixtures.Entity.Module4
  alias Hologram.Test.Fixtures.Entity.Module52
  alias Hologram.Test.Fixtures.Entity.Module53
  alias Hologram.Test.Fixtures.Entity.Module54
  alias Hologram.Test.Fixtures.Entity.Module66

  # Where a declaration on the given line of this file is, as a whole-model refusal spells it.
  defp location(line), do: "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: "

  defmodule AnyDayCalendar do
    @spec valid_date?(integer, integer, integer) :: boolean
    def valid_date?(_year, _month, _day), do: true
  end

  describe "attribute_value_valid?/3" do
    test "validates :boolean values" do
      assert attribute_value_valid?(true, :boolean)
      assert attribute_value_valid?(false, :boolean)
      refute attribute_value_valid?("true", :boolean)
      refute attribute_value_valid?(1, :boolean)
    end

    test "validates :date values" do
      assert attribute_value_valid?(~D[2026-07-17], :date)
      assert attribute_value_valid?(%Date{year: 2024, month: 2, day: 29}, :date)
      refute attribute_value_valid?("2026-07-17", :date)
      refute attribute_value_valid?(~N[2026-07-17 12:00:00], :date)
      refute attribute_value_valid?(~U[2026-07-17 12:00:00Z], :date)
      refute attribute_value_valid?(%Date{year: 2026, month: 13, day: 40}, :date)
      refute attribute_value_valid?(%Date{year: 2026, month: 2, day: 30}, :date)
    end

    # Calendar.ISO.valid_date?/3 is defined for integers only, so without the clause guard these
    # raise FunctionClauseError out of a function that owes a boolean.
    test "refuses a :date whose fields are not integers" do
      refute attribute_value_valid?(%Date{year: 2026, month: 6.5, day: 15}, :date)
      refute attribute_value_valid?(%Date{year: 2026.0, month: 6, day: 15}, :date)
      refute attribute_value_valid?(%Date{year: 2026, month: 6, day: 15.5}, :date)
      refute attribute_value_valid?(%Date{year: "2026", month: 6, day: 15}, :date)
      refute attribute_value_valid?(%Date{year: 2026, month: :june, day: 15}, :date)
    end

    test "accepts a :date only within what a date column holds" do
      assert attribute_value_valid?(Date.new!(-4713, 11, 24), :date)
      assert attribute_value_valid?(Date.new!(5_874_897, 12, 31), :date)
      refute attribute_value_valid?(Date.new!(-4713, 11, 23), :date)
      refute attribute_value_valid?(Date.new!(-5000, 1, 1), :date)
      refute attribute_value_valid?(Date.new!(5_874_898, 1, 1), :date)
    end

    test "refuses a :date in a calendar the driver can't encode" do
      refute attribute_value_valid?(%{~D[2026-01-01] | calendar: AnyDayCalendar}, :date)
    end

    test "accepts a :datetime only within what can be stored" do
      assert attribute_value_valid?(~U[-4713-11-24 00:00:00.000000Z], :datetime)
      assert attribute_value_valid?(~U[9999-12-31 23:59:59.999999Z], :datetime)
      refute attribute_value_valid?(~U[-4713-11-23 23:59:59.999999Z], :datetime)
      refute attribute_value_valid?(%{~U[0000-01-01 00:00:00.000000Z] | year: 10_000}, :datetime)
    end

    test "judges a :datetime by its instant, so an offset can move it past either end" do
      assert attribute_value_valid?(%{~U[9999-12-31 23:59:59Z] | utc_offset: 3600}, :datetime)
      refute attribute_value_valid?(%{~U[9999-12-31 23:59:59Z] | utc_offset: -3600}, :datetime)

      assert attribute_value_valid?(
               %{~U[-4713-11-24 00:00:00Z] | utc_offset: -3600},
               :datetime
             )

      refute attribute_value_valid?(%{~U[-4713-11-24 00:00:00Z] | utc_offset: 3600}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | std_offset: 3600.5}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | utc_offset: "0"}, :datetime)
    end

    test "validates :datetime values" do
      assert attribute_value_valid?(~U[2026-07-17 12:00:00Z], :datetime)
      assert attribute_value_valid?(~U[2024-02-29 23:59:59.999999Z], :datetime)
      refute attribute_value_valid?(~N[2026-07-17 12:00:00], :datetime)
      refute attribute_value_valid?(~D[2026-07-17], :datetime)
      refute attribute_value_valid?("2026-07-17T12:00:00Z", :datetime)

      # Each half alone - a valid clock does not excuse an impossible date, and the other way round.
      refute attribute_value_valid?(
               %{~U[2026-07-17 12:00:00Z] | month: 13, day: 40},
               :datetime
             )

      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | month: 2, day: 30}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | hour: 25}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | second: 60}, :datetime)

      refute attribute_value_valid?(
               %{~U[2026-07-17 12:00:00Z] | microsecond: {0, 7}},
               :datetime
             )
    end

    test "refuses a :datetime whose fields are not integers" do
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | month: 6.5}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | hour: 11.5}, :datetime)
      refute attribute_value_valid?(%{~U[2026-07-17 12:00:00Z] | year: "2026"}, :datetime)

      refute attribute_value_valid?(
               %{~U[2026-07-17 12:00:00Z] | microsecond: {0.5, 6}},
               :datetime
             )
    end

    test "accepts :datetime values in any time zone representation" do
      shifted_datetime = %{~U[2026-07-17 12:00:00Z] | time_zone: "Europe/Warsaw"}

      assert attribute_value_valid?(shifted_datetime, :datetime)
    end

    test "validates :enum values against the declared value set" do
      assert attribute_value_valid?(:done, :enum, values: [:done, :todo])
      refute attribute_value_valid?(:cancelled, :enum, values: [:done, :todo])
      refute attribute_value_valid?("done", :enum, values: [:done, :todo])
    end

    test "validates :float values" do
      assert attribute_value_valid?(1.5, :float)
      assert attribute_value_valid?(-0.0, :float)
      refute attribute_value_valid?(1, :float)
      refute attribute_value_valid?("1.5", :float)
    end

    test "validates :integer values within Postgres int8 bounds" do
      assert attribute_value_valid?(5, :integer)
      assert attribute_value_valid?(-9_223_372_036_854_775_808, :integer)
      assert attribute_value_valid?(9_223_372_036_854_775_807, :integer)
      refute attribute_value_valid?(-9_223_372_036_854_775_809, :integer)
      refute attribute_value_valid?(9_223_372_036_854_775_808, :integer)
      refute attribute_value_valid?(1.0, :integer)
    end

    test "validates :string values" do
      assert attribute_value_valid?("abc", :string)
      assert attribute_value_valid?("", :string)
      refute attribute_value_valid?(<<255>>, :string)
      refute attribute_value_valid?(5, :string)
      refute attribute_value_valid?(:abc, :string)
    end

    test "refuses a :string holding a NUL, which a text column can't store" do
      refute attribute_value_valid?("a\0b", :string)
      refute attribute_value_valid?("\0", :string)
    end

    test "validates :time values" do
      assert attribute_value_valid?(~T[11:00:00], :time)
      assert attribute_value_valid?(~T[11:00:00.123456], :time)
      assert attribute_value_valid?(~T[23:59:59.999999], :time)
      refute attribute_value_valid?("11:00:00", :time)
      refute attribute_value_valid?(~N[2026-07-17 11:00:00], :time)
      refute attribute_value_valid?(~U[2026-07-17 11:00:00Z], :time)

      refute attribute_value_valid?(
               %Time{hour: 25, minute: 0, second: 0, microsecond: {0, 0}, calendar: Calendar.ISO},
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 0, minute: 60, second: 0, microsecond: {0, 0}, calendar: Calendar.ISO},
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 0, minute: 0, second: 60, microsecond: {0, 0}, calendar: Calendar.ISO},
               :time
             )

      refute attribute_value_valid?(
               %Time{
                 hour: 0,
                 minute: 0,
                 second: 0,
                 microsecond: {1_000_000, 6},
                 calendar: Calendar.ISO
               },
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 0, minute: 0, second: 0, microsecond: {0, 7}, calendar: Calendar.ISO},
               :time
             )
    end

    test "refuses a :time in a calendar the driver can't encode" do
      refute attribute_value_valid?(%{~T[01:00:00] | calendar: AnyDayCalendar}, :time)
    end

    test "refuses a :time whose fields are not integers" do
      refute attribute_value_valid?(
               %Time{hour: 11.5, minute: 0, second: 0, microsecond: {0, 0}},
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 11, minute: "0", second: 0, microsecond: {0, 0}},
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 11, minute: 0, second: 0, microsecond: {0.5, 6}},
               :time
             )

      refute attribute_value_valid?(
               %Time{hour: 11, minute: 0, second: 0, microsecond: {0, 6.0}},
               :time
             )
    end

    test "validates :id values" do
      assert attribute_value_valid?("02y1zRviSAYGVwSyzxs4q7", :id)
      assert attribute_value_valid?("0000000000000000000000", :id)
      assert attribute_value_valid?("7n42DGM5Tflk9n8mt7Fhc7", :id)
      refute attribute_value_valid?("02y1zRviSAYGVwSyzxs4q", :id)
      refute attribute_value_valid?("02y1zRviSAYGVwSyzxs4q70", :id)
      refute attribute_value_valid?("02y1zRviSAYGVwSyzxs4q-", :id)
      refute attribute_value_valid?("0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f", :id)
      refute attribute_value_valid?(5, :id)
    end

    test "refuses an :id value past 2^128 - 1" do
      refute attribute_value_valid?("7n42DGM5Tflk9n8mt7Fhc8", :id)
      refute attribute_value_valid?("zzzzzzzzzzzzzzzzzzzzzz", :id)
    end

    test "refuses an :id value followed by a newline" do
      refute attribute_value_valid?("02y1zRviSAYGVwSyzxs4q7\n", :id)
    end

    test "validates :uuid values" do
      assert attribute_value_valid?("018f4571-a1b2-7c3d-8e4f-5a6b7c8d9e0f", :uuid)
      refute attribute_value_valid?("018f4571a1b27c3d8e4f5a6b7c8d9e0f", :uuid)
      refute attribute_value_valid?("018f45-71a1b2-7c3d-8e4f-5a6b7c8d9e0f", :uuid)
      refute attribute_value_valid?("018F4571-A1B2-7C3D-8E4F-5A6B7C8D9E0F", :uuid)
      refute attribute_value_valid?("018f4571-a1b2-7c3d-8e4f", :uuid)
      refute attribute_value_valid?("not-a-uuid", :uuid)
      refute attribute_value_valid?(5, :uuid)
    end

    test "refuses a :uuid value followed by a newline" do
      refute attribute_value_valid?("018f4571-a1b2-7c3d-8e4f-5a6b7c8d9e0f\n", :uuid)
    end

    test "accepts nil only when the optional option is true" do
      assert attribute_value_valid?(nil, :string, optional: true)
      refute attribute_value_valid?(nil, :string)
      refute attribute_value_valid?(nil, :string, optional: false)
      assert attribute_value_valid?(nil, :enum, optional: true, values: [:done, :todo])
    end
  end

  describe "default_min_length_hint/2" do
    test "gives the hint for the default bound" do
      assert default_min_length_hint({:min_length, 1}, []) ==
               " - text needs at least 1 character unless the attribute sets min_length: 0"
    end

    test "gives no hint for a min_length the attribute sets" do
      assert default_min_length_hint({:min_length, 1}, min_length: 1) == ""
    end

    test "gives no hint for other reasons" do
      assert default_min_length_hint({:max_length, 1}, []) == ""
      assert default_min_length_hint(:required, []) == ""
    end
  end

  describe "effective_opts/2" do
    test "adds min_length: 1 to a string attribute setting neither length nor min_length" do
      assert effective_opts(:string, optional: true) == [min_length: 1, optional: true]
    end

    test "keeps a string attribute's length" do
      assert effective_opts(:string, length: 3) == [length: 3]
    end

    test "keeps a string attribute's min_length" do
      assert effective_opts(:string, min_length: 0) == [min_length: 0]
    end

    test "keeps the options of a non-string attribute" do
      assert effective_opts(:integer, optional: true) == [optional: true]
    end
  end

  describe "error_message/3" do
    test "describes a max_bytes violation as the most the unique index carries" do
      data = %{slug: String.duplicate("a", 2693)}
      {:error, errors} = validate(Module19, data)

      assert error_message(Module19, data, errors) =~
               "attribute :slug must hold at most 2692 bytes (the most its unique index can carry), got: "
    end

    test "builds one line per violation naming attribute, expectation, and received value" do
      data = %{count: 0, priority: 9}
      {:error, errors} = validate(Module10, data)

      expected =
        normalize_newlines("""
        invalid data for Hologram.Test.Fixtures.Entity.Module10:
          * attribute :count must be at least 1, got: 0
          * attribute :priority must be in 1..5, got: 9\
        """)

      assert error_message(Module10, data, errors) == expected
    end

    test "describes required and unknown violations without received values" do
      data = %{b: 1, e: 2}
      {:error, errors} = validate(Module2, data)

      expected =
        normalize_newlines("""
        invalid data for Hologram.Test.Fixtures.Entity.Module2:
          * attribute :a is required
          * attribute :c is required
          * :e is not a declared attribute or to-one reference\
        """)

      assert error_message(Module2, data, errors) == expected
    end

    test "describes reference violations with reference wording" do
      required_data = %{}
      {:error, required_errors} = validate(Module3, required_data)

      expected_required =
        normalize_newlines("""
        invalid data for Hologram.Test.Fixtures.Entity.Module3:
          * reference :c_id is required\
        """)

      assert error_message(Module3, required_data, required_errors) == expected_required

      invalid_data = %{c_id: "garbage"}
      {:error, invalid_errors} = validate(Module3, invalid_data)

      expected_invalid =
        normalize_newlines("""
        invalid data for Hologram.Test.Fixtures.Entity.Module3:
          * reference :c_id must be a valid entity id, got: "garbage"\
        """)

      assert error_message(Module3, invalid_data, invalid_errors) == expected_invalid
    end

    test "describes each constraint violation kind" do
      data = %{
        bio: "01234567890",
        country_code: "USA",
        email: "nope",
        held_at: ~U[2027-01-01 00:00:00Z],
        rating: "high",
        status: "x",
        username: "ab"
      }

      errors = [
        {:bio, {:max_length, 10}},
        {:country_code, {:length, 2}},
        {:email, {:format, ~r/@/}},
        {:held_at, {:max, ~U[2026-12-31 23:59:59Z]}},
        {:rating, {:type, :float}},
        {:status, {:values, [:draft, :published]}},
        {:username, {:min_length, 3}}
      ]

      expected =
        normalize_newlines("""
        invalid data for Hologram.Test.Fixtures.Entity.Module10:
          * attribute :bio must be at most 10 characters, got: "01234567890"
          * attribute :country_code must be exactly 2 characters, got: "USA"
          * attribute :email must match ~r/@/, got: "nope"
          * attribute :held_at must be at most ~U[2026-12-31 23:59:59Z], got: ~U[2027-01-01 00:00:00Z]
          * attribute :rating must be of type :float, got: "high"
          * attribute :status must be one of [:draft, :published], got: "x"
          * attribute :username must be at least 3 characters, got: "ab"\
        """)

      assert error_message(Module10, data, errors) == expected
    end
  end

  describe "key_string_max_bytes/1" do
    test "gives a string alone in its index the whole entry" do
      assert key_string_max_bytes([:string]) == 2692
    end

    test "splits the entry between the strings of a key, rounded down" do
      assert key_string_max_bytes([:string, :string]) == 1335
      assert key_string_max_bytes([:string, :string, :string]) == 886
    end

    test "sets the key's other columns aside" do
      for type <- [:boolean, :date, :datetime, :enum, :float, :integer, :time] do
        assert key_string_max_bytes([:string, type]) == 2673
      end

      for type <- [:id, :reference, :uuid] do
        assert key_string_max_bytes([:string, type]) == 2665
      end

      assert key_string_max_bytes([:string, :enum, :reference]) == 2657
    end

    test "gives the same bound whatever the order of the columns" do
      assert key_string_max_bytes([:string, :string, :integer]) == 1331
      assert key_string_max_bytes([:integer, :string, :string]) == 1331
      assert key_string_max_bytes([:string, :integer, :string]) == 1331
    end

    test "bounds each string of a key as long as an index can be" do
      assert key_string_max_bytes(List.duplicate(:string, 32)) == 73
    end

    test "gives no bound to a key over no string" do
      assert key_string_max_bytes([:integer]) == nil
      assert key_string_max_bytes([:integer, :reference]) == nil
    end
  end

  describe "requirement_description/1" do
    test "says what a reason requires" do
      assert requirement_description({:type, :string}) == "must be of type :string"
      assert requirement_description({:values, [:a]}) == "must be one of [:a]"
      assert requirement_description({:min, 1}) == "must be at least 1"
      assert requirement_description({:max, 2}) == "must be at most 2"
      assert requirement_description({:in, 1..2}) == "must be in 1..2"
      assert requirement_description({:length, 3}) == "must be exactly 3 characters"
      assert requirement_description({:min_length, 4}) == "must be at least 4 characters"
      assert requirement_description({:max_length, 5}) == "must be at most 5 characters"
      assert requirement_description({:format, ~r/a/}) == "must match ~r/a/"

      assert requirement_description({:length, 1}) == "must be exactly 1 character"
      assert requirement_description({:min_length, 1}) == "must be at least 1 character"
      assert requirement_description({:max_length, 1}) == "must be at most 1 character"

      assert requirement_description({:max_bytes, 6}) ==
               "must hold at most 6 bytes (the most its unique index can carry)"

      assert requirement_description({:cast, :integer}) == "can't be cast to :integer"

      assert requirement_description({:not_incrementable, :float}) ==
               "can't be incremented or decremented"
    end
  end

  describe "unique_string_max_bytes/2" do
    test "bounds a unique string by the whole of a btree entry" do
      attributes = [{:code, :string, [unique: true]}, {:title, :string, []}]

      assert unique_string_max_bytes(attributes, []) == %{code: 2692}
    end

    test "splits a key between its strings" do
      attributes = [{:a, :string, []}, {:b, :string, []}, {:n, :integer, []}]

      assert unique_string_max_bytes(attributes, [{[:a, :b, :n], []}]) == %{a: 1331, b: 1331}
    end

    test "takes the smallest of a string's bounds" do
      attributes = [{:a, :string, [unique: true]}, {:b, :string, []}]

      assert %{a: bound} = unique_string_max_bytes(attributes, [{[:a, :b], []}])
      assert bound < 2692
    end

    test "gives what the module form gives" do
      assert unique_string_max_bytes(Hologram.Test.Fixtures.Entity.Module52) ==
               unique_string_max_bytes(
                 Module52.__attributes__(),
                 Module52.__uniques__()
               )
    end
  end

  describe "unique_string_max_bytes/1" do
    test "gives a unique string the whole index entry" do
      assert unique_string_max_bytes(Module19) == %{code: 2692, slug: 2692}
    end

    test "holds no string for a type with no unique index over one" do
      assert unique_string_max_bytes(Module2) == %{}
    end

    # Each string gives up 11 bytes, a reference 16 and any other column 8, and the strings
    # split what is left of 2692:
    #   [:a, :b]             -> (2692 - 22) / 2 = 1335
    #   [:b, :d]             -> 1335
    #   [:c, :kind, :owner]  -> 2692 - 11 - 8 - 16 = 2657
    #   [:d, :e, :f]         -> (2692 - 33) / 3 = 886, rounded down
    #   [:kind, :slug]       -> 2692 - 8 - 11 = 2673
    # d is in two keys and takes the smaller bound, slug is unique on its own too and takes its
    # key's, and title is in no index.
    test "splits a key's index entry among its strings, the smallest bound winning" do
      assert unique_string_max_bytes(Module53) == %{
               a: 1335,
               b: 1335,
               c: 2657,
               d: 886,
               e: 886,
               f: 886,
               slug: 2673
             }
    end

    test "sets the reference aside for a key over a to-one and a string" do
      assert unique_string_max_bytes(Module52) == %{slug: 2665}
    end

    #   [:name, :count]                              -> 2692 - 8 - 11 = 2673
    #   [:s1, :n1, :s2, :n2, :s3, :n3, :s4, :n4, :u] -> (2692 - 32 - 16 - 44) / 4 = 650
    #   [:s5, :n1, :s6, :n2, :n3]                    -> (2692 - 24 - 22) / 2 = 1323
    test "sets every other column aside for a long key" do
      assert unique_string_max_bytes(Module54) == %{
               name: 2673,
               s1: 650,
               s2: 650,
               s3: 650,
               s4: 650,
               s5: 1323,
               s6: 1323
             }
    end
  end

  describe "user_delete_explanation/0" do
    test "says what to do instead of deleting a user" do
      assert user_delete_explanation() ==
               "deleting users is not supported yet. To close an account, overwrite its personal fields with DB.update, revoke the roles the user holds with Auth.revoke_role and log out each of their sessions with delete_user_id"
    end
  end

  describe "user_delete_message/1" do
    test "names the type and explains the refusal" do
      assert user_delete_message(Module14) ==
               "cannot delete Hologram.Test.Fixtures.Entity.Module14 - " <>
                 user_delete_explanation()
    end
  end

  describe "validate/2" do
    test "returns :ok for complete valid data" do
      assert validate(Module2, %{a: true, b: 1, c: "x"}) == :ok
    end

    test "returns :ok when optional attributes are absent" do
      assert validate(Module2, %{a: false, c: "x"}) == :ok
    end

    test "returns :ok for entity type with no declared attributes and empty data" do
      assert validate(Module1, %{}) == :ok
    end

    test "passes declaration options through to value validation" do
      data = %{a: ~D[2026-07-17], b: ~U[2026-07-17 12:00:00Z], c: :x, d: 1.5}

      assert validate(Module4, data) == :ok
    end

    test "reports required violations for absent non-optional attributes regardless of declared defaults" do
      assert validate(Module2, %{b: 1}) == {:error, [{:a, :required}, {:c, :required}]}
    end

    test "reports required violation for nil non-optional attribute" do
      assert validate(Module2, %{a: true, b: nil, c: nil}) == {:error, [{:c, :required}]}
    end

    test "reports type violations with the expected type" do
      assert validate(Module2, %{a: 5, c: "x"}) == {:error, [{:a, {:type, :boolean}}]}

      impossible_date_data = %{
        a: %Date{year: 2026, month: 13, day: 40},
        b: ~U[2026-07-17 12:00:00Z],
        c: :x,
        d: 1.5
      }

      assert validate(Module4, impossible_date_data) == {:error, [{:a, {:type, :date}}]}

      impossible_datetime_data = %{
        a: ~D[2026-07-17],
        b: %{~U[2026-07-17 12:00:00Z] | hour: 25},
        c: :x,
        d: 1.5
      }

      assert validate(Module4, impossible_datetime_data) == {:error, [{:b, {:type, :datetime}}]}

      fractional_field_data = %{
        a: %Date{year: 2026, month: 6.5, day: 15},
        b: ~U[2026-07-17 12:00:00Z],
        c: :x,
        d: 1.5
      }

      assert validate(Module4, fractional_field_data) == {:error, [{:a, {:type, :date}}]}
    end

    test "reports values violations for enum attributes" do
      data = %{a: ~D[2026-07-17], b: ~U[2026-07-17 12:00:00Z], d: 1.5}

      assert validate(Module4, Map.put(data, :c, :z)) == {:error, [{:c, {:values, [:x, :y]}}]}
      assert validate(Module4, Map.put(data, :c, "x")) == {:error, [{:c, {:values, [:x, :y]}}]}
    end

    test "returns :ok for values on the declared bounds" do
      data = %{
        bio: "0123456789",
        count: 1,
        country_code: "us",
        held_at: ~U[2026-01-01 00:00:00Z],
        priority: 1,
        rating: 0.0,
        released_on: ~D[2030-12-31],
        username: "abc"
      }

      assert validate(Module10, data) == :ok
    end

    test "reports min violations with the declared minimum" do
      assert validate(Module10, %{count: 0}) == {:error, [{:count, {:min, 1}}]}

      assert validate(Module10, %{count: 5, held_at: ~U[2025-12-31 23:59:59Z]}) ==
               {:error, [{:held_at, {:min, ~U[2026-01-01 00:00:00Z]}}]}

      assert validate(Module10, %{count: 5, rating: -0.5}) == {:error, [{:rating, {:min, 0}}]}
    end

    test "reports max violations with the declared maximum" do
      assert validate(Module10, %{count: 11}) == {:error, [{:count, {:max, 10}}]}

      assert validate(Module10, %{count: 5, rating: 5.5}) == {:error, [{:rating, {:max, 5.0}}]}

      assert validate(Module10, %{count: 5, released_on: ~D[2031-01-01]}) ==
               {:error, [{:released_on, {:max, ~D[2030-12-31]}}]}
    end

    # TODO: fold these into the Module10 cases beside them. Module10 carries every other type's
    # bounded attribute, and it can declare a :time one once the mapper and the DDL know the type.
    test "validates a :time attribute against its type and declared bounds" do
      defmodule InlineEntityFixture94 do
        use Hologram.Entity

        attribute :opens_at, :time, min: ~T[08:00:00], max: ~T[20:00:00], optional: true
      end

      assert validate(InlineEntityFixture94, %{opens_at: ~T[11:00:00]}) == :ok
      assert validate(InlineEntityFixture94, %{opens_at: ~T[08:00:00]}) == :ok
      assert validate(InlineEntityFixture94, %{opens_at: ~T[20:00:00]}) == :ok
      assert validate(InlineEntityFixture94, %{opens_at: nil}) == :ok

      assert validate(InlineEntityFixture94, %{opens_at: "11:00:00"}) ==
               {:error, [{:opens_at, {:type, :time}}]}

      impossible_hour = %Time{
        hour: 25,
        minute: 0,
        second: 0,
        microsecond: {0, 0},
        calendar: Calendar.ISO
      }

      assert validate(InlineEntityFixture94, %{opens_at: impossible_hour}) ==
               {:error, [{:opens_at, {:type, :time}}]}

      assert validate(InlineEntityFixture94, %{opens_at: ~T[07:59:59]}) ==
               {:error, [{:opens_at, {:min, ~T[08:00:00]}}]}

      assert validate(InlineEntityFixture94, %{opens_at: ~T[20:00:01]}) ==
               {:error, [{:opens_at, {:max, ~T[20:00:00]}}]}
    end

    test "reports in violations with the declared range" do
      assert validate(Module10, %{count: 5, priority: 0}) ==
               {:error, [{:priority, {:in, 1..5}}]}

      assert validate(Module10, %{count: 5, priority: 6}) ==
               {:error, [{:priority, {:in, 1..5}}]}
    end

    test "honors the step of a stepped in range" do
      assert validate(Module10, %{count: 5, percent: 15}) == :ok

      assert validate(Module10, %{count: 5, percent: 3}) ==
               {:error, [{:percent, {:in, 0..100//5}}]}
    end

    test "reports length violations with the declared exact length" do
      assert validate(Module10, %{count: 5, country_code: "USA"}) ==
               {:error, [{:country_code, {:length, 2}}]}

      assert validate(Module10, %{count: 5, country_code: "U"}) ==
               {:error, [{:country_code, {:length, 2}}]}
    end

    test "reports min_length violations with the declared minimum" do
      assert validate(Module10, %{count: 5, username: "ab"}) ==
               {:error, [{:username, {:min_length, 3}}]}
    end

    test "reports empty text in a required string attribute setting no length rule" do
      data = %{code: "abc", handle: "ab", suffix: "", title: ""}

      assert validate(Module66, data) == {:error, [{:title, {:min_length, 1}}]}
    end

    test "reports empty text in an optional string attribute setting no length rule" do
      data = %{code: "abc", handle: "ab", note: "", suffix: "", title: "a"}

      assert validate(Module66, data) == {:error, [{:note, {:min_length, 1}}]}
    end

    test "reports nil in a required string attribute as required" do
      data = %{code: "abc", handle: "ab", suffix: "", title: nil}

      assert validate(Module66, data) == {:error, [{:title, :required}]}
    end

    test "accepts empty text in a string attribute setting min_length: 0" do
      assert validate(Module66, %{code: "abc", handle: "ab", suffix: "", title: "a"}) == :ok
    end

    test "accepts whitespace-only text" do
      assert validate(Module66, %{code: "abc", handle: "ab", suffix: "", title: "   "}) == :ok
    end

    test "keeps the length option's own rule for empty text" do
      data = %{code: "", handle: "ab", suffix: "", title: "a"}

      assert validate(Module66, data) == {:error, [{:code, {:length, 3}}]}
    end

    test "keeps a declared min_length for empty text" do
      data = %{code: "abc", handle: "", suffix: "", title: "a"}

      assert validate(Module66, data) == {:error, [{:handle, {:min_length, 2}}]}
    end

    test "reports max_length violations with the declared maximum" do
      assert validate(Module10, %{count: 5, bio: "01234567890"}) ==
               {:error, [{:bio, {:max_length, 10}}]}
    end

    test "counts string lengths in code points" do
      # e + combining acute accent: 1 grapheme, 2 code points, 3 bytes
      assert validate(Module10, %{count: 5, country_code: "e\u0301"}) == :ok

      # precomposed e with acute: 1 grapheme, 1 code point, 2 bytes
      assert validate(Module10, %{count: 5, country_code: "\u00E9"}) ==
               {:error, [{:country_code, {:length, 2}}]}
    end

    test "reports format violations with the declared pattern" do
      assert validate(Module10, %{count: 5, email: "a@b.com"}) == :ok

      assert {:error, [{:email, {:format, format}}]} =
               validate(Module10, %{count: 5, email: "nope"})

      assert Regex.source(format) == "@"
    end

    # The bound is measured, not derived: 2692 incompressible bytes always fit the btree entry
    # PostgreSQL builds for the unique index, 2693 never do. Byte-for-byte on purpose - a bound
    # checked one byte off is the kind that passes every test and fails the first real value.
    test "accepts a unique string holding exactly the most bytes its index carries" do
      assert validate(Module19, %{slug: String.duplicate("a", 2692)}) == :ok
    end

    test "reports max_bytes violations for a unique string one byte over" do
      assert validate(Module19, %{slug: String.duplicate("a", 2693)}) ==
               {:error, [{:slug, {:max_bytes, 2692}}]}
    end

    # Bytes, not code points: a 4-byte character counts four times, so 673 of them (2692 bytes)
    # fit where 674 (2696) do not - while 674 CHARACTERS would pass any code-point bound.
    test "counts a unique string's bytes rather than its characters" do
      assert validate(Module19, %{slug: String.duplicate("😀", 673)}) == :ok

      assert validate(Module19, %{slug: String.duplicate("😀", 674)}) ==
               {:error, [{:slug, {:max_bytes, 2692}}]}
    end

    test "leaves a string that is not unique unbounded" do
      assert validate(Module2, %{a: true, c: String.duplicate("a", 5000)}) == :ok
    end

    # The strings of a key share one index entry: two strings get 1335 bytes each.
    test "accepts a key's string holding exactly its share of the index entry" do
      assert validate(Module53, %{a: String.duplicate("a", 1335)}) == :ok
    end

    test "reports max_bytes violations for a key's string one byte over its share" do
      assert validate(Module53, %{a: String.duplicate("a", 1336)}) ==
               {:error, [{:a, {:max_bytes, 1335}}]}
    end

    test "reports max_bytes violations for every string of a key that is over" do
      data = %{e: String.duplicate("a", 887), f: String.duplicate("a", 887)}

      assert validate(Module53, data) ==
               {:error, [{:e, {:max_bytes, 886}}, {:f, {:max_bytes, 886}}]}
    end

    test "reports a type violation alone for a key's field that is not a string" do
      assert validate(Module53, %{a: 123}) == {:error, [{:a, {:type, :string}}]}
    end

    test "accumulates multiple constraint violations per attribute" do
      assert {:error, [{:handle, {:format, format}}, {:handle, {:min_length, 3}}]} =
               validate(Module10, %{count: 5, handle: "A?"})

      assert Regex.source(format) == "^[a-z_]+$"
    end

    test "type violation suppresses constraint checks" do
      assert validate(Module10, %{count: "5"}) == {:error, [{:count, {:type, :integer}}]}
    end

    test "validates reference fields" do
      target_id = "02wSyz8E9khZO82QLJOgGt"

      assert validate(Module3, %{c_id: target_id}) == :ok
      assert validate(Module3, %{b_id: nil, c_id: target_id}) == :ok
      assert validate(Module3, %{}) == {:error, [{:c_id, :required}]}
      assert validate(Module3, %{c_id: nil}) == {:error, [{:c_id, :required}]}
      assert validate(Module3, %{c_id: "garbage"}) == {:error, [{:c_id, {:type, :id}}]}
    end

    test "reports to-many relationship names as unknown" do
      target_id = "02wSyz8E9khZO82QLJOgGt"

      assert validate(Module3, %{a: [target_id], c_id: target_id}) ==
               {:error, [{:a, :unknown}]}
    end

    test "reports unknown keys" do
      assert validate(Module2, %{a: true, c: "x", e: 1}) == {:error, [{:e, :unknown}]}
    end

    test "accumulates all errors sorted by name" do
      assert validate(Module2, %{b: "nope", e: 1}) ==
               {:error,
                [{:a, :required}, {:b, {:type, :integer}}, {:c, :required}, {:e, :unknown}]}
    end
  end

  describe "validate_allow!/3" do
    test "accepts a bare allow line as an unconditional rule" do
      defmodule InlineEntityFixture71 do
        use Hologram.Entity

        allow :read
      end

      assert InlineEntityFixture71.__policies__() == [{:read, nil, nil, [], nil, nil}]
    end

    test "accepts a condition through a path" do
      defmodule InlineEntityFixture105 do
        use Hologram.Entity

        allow :read, when: parent.public == true
      end

      assert InlineEntityFixture105.__policies__() == [
               {:read, nil, nil, [{[:parent, :public], {:==, true}}], nil, nil}
             ]
    end

    test "accepts a to option naming a role held through a path" do
      defmodule InlineEntityFixture107 do
        use Hologram.Entity

        allow :update, to: {:owner, trip.user}
      end

      assert InlineEntityFixture107.__policies__() == [
               {:update, {:owner, [:trip, :user]}, nil, [], nil, nil}
             ]
    end

    test "accepts a grant lifecycle operation naming a role" do
      defmodule InlineEntityFixture96 do
        use Hologram.Entity

        role :editor
        role :viewer

        allow {:grant_role, :viewer}, to: :editor
      end

      assert InlineEntityFixture96.__policies__() == [
               {{:grant_role, :viewer}, :editor, nil, [], nil, nil}
             ]
    end

    test "accepts a grant lifecycle operation naming several roles" do
      defmodule InlineEntityFixture97 do
        use Hologram.Entity

        role :editor
        role :viewer

        allow {:revoke_role, [:viewer, :editor]}, to: :editor
      end

      assert InlineEntityFixture97.__policies__() == [
               {{:revoke_role, [:viewer, :editor]}, :editor, nil, [], nil, nil}
             ]
    end

    test "rejects an operation that is not one of the framework's, pointing at a named line" do
      expected_msg =
        "unknown operation :pin used for allow in Hologram.Entity.ValidatorTest.CustomOperationFixture - an allow line names one of the framework's operations, :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, or on a job type :cancel. To keep :pin as a name can? and via: ask by, put it on a line of the operation the rule grants, like allow :update, as: :pin, only: [...] or allow :delete, as: :pin"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule CustomOperationFixture do
          use Hologram.Entity

          allow :pin
        end
      end
    end

    test "offers no name for an operation that couldn't be one" do
      expected_msg =
        "unknown operation nil used for allow in Hologram.Entity.ValidatorTest.NilOperationFixture - an allow line names one of the framework's operations, :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, or on a job type :cancel"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilOperationFixture do
          use Hologram.Entity

          allow nil
        end
      end
    end

    test "rejects non-atom operation" do
      expected_msg =
        "invalid operation \"read\" used for allow in Hologram.Entity.ValidatorTest.InlineEntityFixture73 - an allow line names a framework operation, or {:grant_role, role} / {:revoke_role, role} naming a declared role or a list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture73 do
          use Hologram.Entity

          allow "read"
        end
      end
    end

    test "rejects a grant lifecycle operation naming an empty role list" do
      expected_msg =
        "invalid operation {:grant_role, []} used for allow in Hologram.Entity.ValidatorTest.InlineEntityFixture98 - an allow line names a framework operation, or {:grant_role, role} / {:revoke_role, role} naming a declared role or a list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture98 do
          use Hologram.Entity

          role :editor

          allow {:grant_role, []}, to: :editor
        end
      end
    end

    test "rejects a grant lifecycle operation naming a non-atom role" do
      expected_msg =
        "invalid operation {:grant_role, \"viewer\"} used for allow in Hologram.Entity.ValidatorTest.InlineEntityFixture99 - an allow line names a framework operation, or {:grant_role, role} / {:revoke_role, role} naming a declared role or a list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture99 do
          use Hologram.Entity

          role :editor

          allow {:grant_role, "viewer"}, to: :editor
        end
      end
    end

    test "rejects a nil to option" do
      expected_msg =
        "invalid to option nil for allow :read in Hologram.Entity.ValidatorTest.NilToOptionFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilToOptionFixture do
          use Hologram.Entity

          allow :read, to: nil
        end
      end
    end

    test "rejects a nil via option" do
      expected_msg =
        "invalid via option nil for allow :read in Hologram.Entity.ValidatorTest.NilViaOptionFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilViaOptionFixture do
          use Hologram.Entity

          allow :read, via: nil
        end
      end
    end

    test "accepts a name" do
      defmodule NamedLineFixture do
        use Hologram.Entity

        allow :update, as: :archive
      end

      assert NamedLineFixture.__policies__() == [{:update, nil, nil, [], :archive, nil}]
    end

    test "rejects a nil as option" do
      expected_msg =
        "invalid as option nil for allow :update in Hologram.Entity.ValidatorTest.NilAsOptionFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilAsOptionFixture do
          use Hologram.Entity

          allow :update, as: nil
        end
      end
    end

    test "rejects a name that is not an atom" do
      expected_msg =
        ~s(invalid as option "archive" for allow :update in Hologram.Entity.ValidatorTest.StringAsOptionFixture - the as option must be an atom naming the rule)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule StringAsOptionFixture do
          use Hologram.Entity

          allow :update, as: "archive"
        end
      end
    end

    test "rejects a boolean name" do
      expected_msg =
        "invalid as option true for allow :update in Hologram.Entity.ValidatorTest.BooleanAsOptionFixture - the as option must be an atom naming the rule"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule BooleanAsOptionFixture do
          use Hologram.Entity

          allow :update, as: true
        end
      end
    end

    test "rejects a name that is not a plain atom (1)" do
      expected_msg =
        "invalid as option MyApp.User for allow :update in Hologram.Entity.ValidatorTest.NonPlainAsOptionFixture1 - a name is a plain atom, like :archive"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NonPlainAsOptionFixture1 do
          use Hologram.Entity

          allow :update, as: MyApp.User
        end
      end
    end

    test "rejects a name that is not a plain atom (2)" do
      expected_msg =
        ~s(invalid as option :"grant_role:editor" for allow :update in Hologram.Entity.ValidatorTest.NonPlainAsOptionFixture2 - a name is a plain atom, like :archive)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NonPlainAsOptionFixture2 do
          use Hologram.Entity

          allow :update, as: :"grant_role:editor"
        end
      end
    end

    test "rejects a name that is not a plain atom (3)" do
      expected_msg =
        "invalid as option :Archive for allow :update in Hologram.Entity.ValidatorTest.NonPlainAsOptionFixture3 - a name is a plain atom, like :archive"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NonPlainAsOptionFixture3 do
          use Hologram.Entity

          allow :update, as: :Archive
        end
      end
    end

    test "rejects a name that is not a plain atom (4)" do
      expected_msg =
        "invalid as option :__proto__ for allow :update in Hologram.Entity.ValidatorTest.NonPlainAsOptionFixture4 - a name is a plain atom, like :archive"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NonPlainAsOptionFixture4 do
          use Hologram.Entity

          allow :update, as: :__proto__
        end
      end
    end

    test "accepts an update line limited to some fields" do
      defmodule LimitedLineFixture do
        use Hologram.Entity

        attribute :name, :string
        attribute :topic, :string

        allow :update, only: [topic]
        allow :update, except: [topic]
      end

      assert LimitedLineFixture.__policies__() == [
               {:update, nil, nil, [], nil, {:only, [:topic]}},
               {:update, nil, nil, [], nil, {:except, [:topic]}}
             ]
    end

    test "rejects only and except on one line" do
      expected_msg =
        "invalid options for allow :update in Hologram.Entity.ValidatorTest.OnlyAndExceptFixture - a line takes only or except, not both"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule OnlyAndExceptFixture do
          use Hologram.Entity

          attribute :topic, :string

          allow :update, only: [topic], except: [topic]
        end
      end
    end

    test "rejects a field option on a line of another operation" do
      expected_msg =
        "invalid only option for allow :read in Hologram.Entity.ValidatorTest.ReadOnlyOptionFixture - only and except name the fields an update line covers, so they go on allow :update lines alone"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule ReadOnlyOptionFixture do
          use Hologram.Entity

          attribute :topic, :string

          allow :read, only: [topic]
        end
      end
    end

    test "rejects an empty field list" do
      expected_msg =
        "invalid except option [] for allow :update in Hologram.Entity.ValidatorTest.EmptyExceptFixture - the except option must be a non-empty list of field names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule EmptyExceptFixture do
          use Hologram.Entity

          allow :update, except: []
        end
      end
    end

    test "names a named line by its name in a refusal" do
      expected_msg =
        "invalid only option [] for allow :update, as: :pin in Hologram.Entity.ValidatorTest.NamedEmptyOnlyFixture - the only option must be a non-empty list of field names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NamedEmptyOnlyFixture do
          use Hologram.Entity

          allow :update, as: :pin, only: []
        end
      end
    end

    test "names a field-limited line with its fields in a refusal" do
      expected_msg =
        "invalid to option nil for allow :update, as: :retitle, except: [owner] in Hologram.Entity.ValidatorTest.LimitedNilToFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule LimitedNilToFixture do
          use Hologram.Entity

          allow :update, as: :retitle, except: [owner], to: nil
        end
      end
    end

    test "describes a line by its operation alone when its name is what is wrong" do
      expected_msg =
        "invalid to option nil for allow :update in Hologram.Entity.ValidatorTest.InvalidNameNilToFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InvalidNameNilToFixture do
          use Hologram.Entity

          allow :update, as: "pin", to: nil
        end
      end
    end

    test "rejects a field list holding something other than an atom" do
      expected_msg =
        ~s(invalid only option ["topic"] for allow :update in Hologram.Entity.ValidatorTest.StringFieldFixture - the only option must be a non-empty list of field names)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule StringFieldFixture do
          use Hologram.Entity

          allow :update, only: ^["topic"]
        end
      end
    end

    test "rejects an improper field list" do
      expected_msg =
        "invalid only option [:topic | :tail] for allow :update in Hologram.Entity.ValidatorTest.ImproperFieldsFixture - the only option must be a non-empty list of field names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule ImproperFieldsFixture do
          use Hologram.Entity

          allow :update, only: ^[:topic | :tail]
        end
      end
    end

    test "describes a line with an improper field list without its fields" do
      expected_msg =
        "invalid via option nil for allow :update in Hologram.Entity.ValidatorTest.ImproperFieldsNilViaFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule ImproperFieldsNilViaFixture do
          use Hologram.Entity

          allow :update, via: nil, only: ^[:topic | :tail]
        end
      end
    end

    test "rejects a nil field option" do
      expected_msg =
        "invalid only option nil for allow :update in Hologram.Entity.ValidatorTest.NilOnlyFixture - omit the option instead"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilOnlyFixture do
          use Hologram.Entity

          allow :update, only: nil
        end
      end
    end

    test "accepts an operation of job types alone and a name spelling one" do
      defmodule JobOperationFixture do
        use Hologram.Entity

        allow :cancel
        allow :update, as: :cancel
      end

      assert JobOperationFixture.__policies__() == [
               {:cancel, nil, nil, [], nil, nil},
               {:update, nil, nil, [], :cancel, nil}
             ]
    end

    test "rejects a name spelling a framework operation" do
      expected_msg =
        "invalid as option :delete for allow :update in Hologram.Entity.ValidatorTest.FrameworkAsOptionFixture - a name can't be a framework operation, since can? and via ask those by the same atom"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule FrameworkAsOptionFixture do
          use Hologram.Entity

          allow :update, as: :delete
        end
      end
    end

    test "rejects a read_roles operation naming a role" do
      expected_msg =
        "invalid operation {:read_roles, :viewer} used for allow in Hologram.Entity.ValidatorTest.InlineEntityFixture100 - :read_roles takes no role, it reads the whole set and is declared bare"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture100 do
          use Hologram.Entity

          role :viewer

          allow {:read_roles, :viewer}, to: :viewer
        end
      end
    end

    test "rejects a to option that is neither a role reference nor a list of them" do
      expected_msg =
        "invalid to option \"owner\" for allow :update in Hologram.Entity.ValidatorTest.MalformedToOptionFixture - the to option must be a role name, a role module, a {role, entity type}, {role, relationship} or {role, path} tuple, or a non-empty list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule MalformedToOptionFixture do
          use Hologram.Entity

          role :owner

          allow :update, to: ^"owner"
        end
      end
    end

    test "rejects a to option list holding a malformed reference" do
      expected_msg =
        "invalid to option [{:a, :b, :c}] for allow :read in Hologram.Entity.ValidatorTest.MalformedToListFixture - the to option must be a role name, a role module, a {role, entity type}, {role, relationship} or {role, path} tuple, or a non-empty list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule MalformedToListFixture do
          use Hologram.Entity

          allow :read, to: ^[{:a, :b, :c}]
        end
      end
    end

    test "rejects a to option whose path holds something other than a name" do
      expected_msg =
        "invalid to option {:editor, [:trip, \"user\"]} for allow :update in Hologram.Entity.ValidatorTest.InlineEntityFixture108 - the to option must be a role name, a role module, a {role, entity type}, {role, relationship} or {role, path} tuple, or a non-empty list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture108 do
          use Hologram.Entity

          allow :update, to: ^{:editor, [:trip, "user"]}
        end
      end
    end

    test "rejects an empty to option list" do
      expected_msg =
        "invalid to option [] for allow :read in Hologram.Entity.ValidatorTest.EmptyToListFixture - the to option must be a role name, a role module, a {role, entity type}, {role, relationship} or {role, path} tuple, or a non-empty list of them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule EmptyToListFixture do
          use Hologram.Entity

          allow :read, to: []
        end
      end
    end

    test "rejects a pinned when option that is not a list of predicates" do
      expected_msg =
        "invalid when option \"x\" for allow :read in Hologram.Entity.ValidatorTest.MalformedWhenOptionFixture - a pinned condition must be a list of predicates, each pairing a name or a path with a value"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule MalformedWhenOptionFixture do
          use Hologram.Entity

          allow :read, when: ^"x"
        end
      end
    end

    test "rejects a pinned when option keyed by a one-element list" do
      expected_msg =
        "invalid when option [{[:public], true}] for allow :read in Hologram.Entity.ValidatorTest.InlineEntityFixture106 - a pinned condition must be a list of predicates, each pairing a name or a path with a value"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture106 do
          use Hologram.Entity

          allow :read, when: ^[{[:public], true}]
        end
      end
    end

    test "rejects spec that is not a keyword list" do
      expected_msg =
        "invalid options [1, 2] for allow :read in Hologram.Entity.ValidatorTest.InlineEntityFixture74 - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture74 do
          use Hologram.Entity

          allow :read, [1, 2]
        end
      end
    end
  end

  describe "validate_attribute!/4" do
    test "rejects values option on non-enum attribute" do
      expected_msg =
        "values option not allowed for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture8 - the values option applies only to enum attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture8 do
          use Hologram.Entity

          attribute :title, :string, values: [:a, :b]
        end
      end
    end

    test "rejects the old_clients_get option on an attribute" do
      expected_msg =
        "unknown option :old_clients_get for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture208 - valid attribute options are: :default, :format, :in, :length, :max, :max_length, :min, :min_length, :optional, :server_only, :unique, :values"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture208 do
          use Hologram.Entity

          attribute :title, :string, old_clients_get: nil
        end
      end
    end

    test "rejects unknown attribute option" do
      expected_msg =
        "unknown option :require for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture10 - valid attribute options are: :default, :format, :in, :length, :max, :max_length, :min, :min_length, :optional, :server_only, :unique, :values"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture10 do
          use Hologram.Entity

          attribute :title, :string, require: true
        end
      end
    end

    test "rejects unknown attribute type" do
      expected_msg =
        "invalid type :text for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture1 - valid attribute types are: :boolean, :date, :datetime, :enum, :float, :id, :integer, :string, :time, :uuid"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture1 do
          use Hologram.Entity

          attribute :title, :text
        end
      end
    end

    test "rejects module used as attribute type" do
      expected_msg =
        "invalid type DateTime for attribute :happened_at in Hologram.Entity.ValidatorTest.InlineEntityFixture2 - valid attribute types are: :boolean, :date, :datetime, :enum, :float, :id, :integer, :string, :time, :uuid"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture2 do
          use Hologram.Entity

          attribute :happened_at, DateTime
        end
      end
    end

    test "rejects default not matching attribute type" do
      expected_msg =
        "invalid default value 5 for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture13 - the default value must match the attribute type :string"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture13 do
          use Hologram.Entity

          attribute :title, :string, default: 5
        end
      end
    end

    test "accepts nil default for optional attribute" do
      defmodule InlineEntityFixture18 do
        use Hologram.Entity

        attribute :status, :enum, values: [:a, :b], default: nil, optional: true
        attribute :title, :string, default: nil, optional: true
      end

      assert InlineEntityFixture18.__attributes__() == [
               {:status, :enum, [values: [:a, :b], default: nil, optional: true]},
               {:title, :string, [default: nil, optional: true]}
             ]
    end

    test "rejects nil default for non-optional attribute" do
      expected_msg =
        "invalid default value nil for enum attribute :status in Hologram.Entity.ValidatorTest.InlineEntityFixture19 - the default value must be one of the declared values or nil when the attribute is optional"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture19 do
          use Hologram.Entity

          attribute :status, :enum, values: [:a, :b], default: nil
        end
      end
    end

    test "rejects default violating type value constraints" do
      expected_msg =
        "invalid default value 9223372036854775808 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture17 - the default value must match the attribute type :integer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture17 do
          use Hologram.Entity

          attribute :count, :integer, default: 9_223_372_036_854_775_808
        end
      end
    end

    test "accepts min and max options on bounded attribute types" do
      defmodule InlineEntityFixture28 do
        use Hologram.Entity

        attribute :count, :integer, min: 1, max: 10
        attribute :held_at, :datetime, min: ~U[2026-01-01 00:00:00Z]
        attribute :opens_at, :time, min: ~T[08:00:00], max: ~T[20:00:00]
        attribute :rating, :float, min: 0, max: 5.0
        attribute :released_on, :date, max: ~D[2030-12-31]
      end

      assert InlineEntityFixture28.__attributes__() == [
               {:count, :integer, [min: 1, max: 10]},
               {:held_at, :datetime, [min: ~U[2026-01-01 00:00:00Z]]},
               {:opens_at, :time, [min: ~T[08:00:00], max: ~T[20:00:00]]},
               {:rating, :float, [min: 0, max: 5.0]},
               {:released_on, :date, [max: ~D[2030-12-31]]}
             ]
    end

    test "accepts equal min and max options" do
      defmodule InlineEntityFixture29 do
        use Hologram.Entity

        attribute :count, :integer, min: 5, max: 5
      end

      assert InlineEntityFixture29.__attributes__() == [{:count, :integer, [min: 5, max: 5]}]
    end

    test "rejects min option on unbounded attribute type" do
      expected_msg =
        "min option not allowed for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture30 - min and max options apply only to integer, float, date, datetime and time attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture30 do
          use Hologram.Entity

          attribute :title, :string, min: 1
        end
      end
    end

    test "rejects max option on unbounded attribute type" do
      expected_msg =
        "max option not allowed for attribute :archived in Hologram.Entity.ValidatorTest.InlineEntityFixture31 - min and max options apply only to integer, float, date, datetime and time attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture31 do
          use Hologram.Entity

          attribute :archived, :boolean, max: true
        end
      end
    end

    test "rejects min option not matching attribute type" do
      expected_msg =
        "invalid min option 1.5 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture32 - the min option must match the attribute type :integer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture32 do
          use Hologram.Entity

          attribute :count, :integer, min: 1.5
        end
      end
    end

    test "rejects a default no column can store" do
      expected_msg =
        ~s(invalid default value <<97, 0>> for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture201 - the default value must match the attribute type :string)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture201 do
          use Hologram.Entity

          attribute :title, :string, default: "a\0"
        end
      end
    end

    test "rejects a min option no column can store" do
      expected_msg =
        "invalid min option ~D[-5000-01-01] for attribute :held_on in Hologram.Entity.ValidatorTest.InlineEntityFixture202 - the min option must match the attribute type :date"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture202 do
          use Hologram.Entity

          attribute :held_on, :date, min: ~D[-5000-01-01]
        end
      end
    end

    test "rejects a max option no column can store" do
      expected_msg =
        "invalid max option ~U[-5000-01-01 00:00:00Z] for attribute :starts_at in Hologram.Entity.ValidatorTest.InlineEntityFixture203 - the max option must match the attribute type :datetime"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture203 do
          use Hologram.Entity

          attribute :starts_at, :datetime, max: ~U[-5000-01-01 00:00:00Z]
        end
      end
    end

    test "rejects max option not matching attribute type" do
      expected_msg =
        "invalid max option \"2030-12-31\" for attribute :released_on in Hologram.Entity.ValidatorTest.InlineEntityFixture33 - the max option must match the attribute type :date"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture33 do
          use Hologram.Entity

          attribute :released_on, :date, max: "2030-12-31"
        end
      end
    end

    test "rejects max option holding a date the calendar never reaches" do
      expected_msg =
        "invalid max option ~D[2030-13-01] for attribute :released_on in Hologram.Entity.ValidatorTest.InlineEntityFixture101 - the max option must match the attribute type :date"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture101 do
          use Hologram.Entity

          attribute :released_on, :date, max: %Date{year: 2030, month: 13, day: 1}
        end
      end
    end

    test "rejects non-number min option on float attribute" do
      expected_msg =
        "invalid min option \"0\" for attribute :rating in Hologram.Entity.ValidatorTest.InlineEntityFixture34 - the min option must be a number"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture34 do
          use Hologram.Entity

          attribute :rating, :float, min: "0"
        end
      end
    end

    test "rejects min option beyond integer type bounds" do
      expected_msg =
        "invalid min option 9223372036854775808 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture35 - the min option must match the attribute type :integer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture35 do
          use Hologram.Entity

          attribute :count, :integer, min: 9_223_372_036_854_775_808
        end
      end
    end

    test "rejects min greater than max" do
      expected_msg =
        "conflicting min and max options for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture36 - min 10 must be less than or equal to max 1"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture36 do
          use Hologram.Entity

          attribute :count, :integer, min: 10, max: 1
        end
      end
    end

    test "rejects min greater than max on temporal attribute" do
      expected_msg =
        "conflicting min and max options for attribute :released_on in Hologram.Entity.ValidatorTest.InlineEntityFixture37 - min ~D[2030-01-01] must be less than or equal to max ~D[2020-01-01]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture37 do
          use Hologram.Entity

          attribute :released_on, :date, min: ~D[2030-01-01], max: ~D[2020-01-01]
        end
      end
    end

    test "rejects min greater than max on time attribute" do
      expected_msg =
        "conflicting min and max options for attribute :opens_at in Hologram.Entity.ValidatorTest.InlineEntityFixture95 - min ~T[20:00:00] must be less than or equal to max ~T[08:00:00]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture95 do
          use Hologram.Entity

          attribute :opens_at, :time, min: ~T[20:00:00], max: ~T[08:00:00]
        end
      end
    end

    test "accepts in option with integer range" do
      defmodule InlineEntityFixture38 do
        use Hologram.Entity

        attribute :percent, :integer, in: 0..100//5
        attribute :priority, :integer, in: 1..5
      end

      assert InlineEntityFixture38.__attributes__() == [
               {:percent, :integer, [in: 0..100//5]},
               {:priority, :integer, [in: 1..5]}
             ]
    end

    test "rejects in option on non-integer attribute type" do
      expected_msg =
        "in option not allowed for attribute :rating in Hologram.Entity.ValidatorTest.InlineEntityFixture39 - the in option applies only to integer attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture39 do
          use Hologram.Entity

          attribute :rating, :float, in: 1..5
        end
      end
    end

    test "rejects non-range in option" do
      expected_msg =
        "invalid in option [1, 2, 3] for attribute :priority in Hologram.Entity.ValidatorTest.InlineEntityFixture40 - the in option must be an integer Range"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture40 do
          use Hologram.Entity

          attribute :priority, :integer, in: [1, 2, 3]
        end
      end
    end

    test "rejects in option range with endpoints beyond integer type bounds" do
      expected_msg =
        "invalid in option 1..9223372036854775808 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture41 - the in option range endpoints must be valid integer attribute values"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture41 do
          use Hologram.Entity

          attribute :count, :integer, in: 1..9_223_372_036_854_775_808
        end
      end
    end

    test "rejects empty in option range" do
      expected_msg =
        "invalid in option 1..0//1 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture42 - the in option range must not be empty"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture42 do
          use Hologram.Entity

          attribute :count, :integer, in: 1..0//1
        end
      end
    end

    test "rejects in option combined with min and max options" do
      expected_msg =
        "conflicting options for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture43 - the in option can't be combined with the min and max options"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture43 do
          use Hologram.Entity

          attribute :count, :integer, in: 1..10, min: 1
        end
      end
    end

    test "accepts length options on string attributes" do
      defmodule InlineEntityFixture44 do
        use Hologram.Entity

        attribute :bio, :string, max_length: 500
        attribute :country_code, :string, length: 2
        attribute :username, :string, min_length: 3, max_length: 32
      end

      assert InlineEntityFixture44.__attributes__() == [
               {:bio, :string, [max_length: 500]},
               {:country_code, :string, [length: 2]},
               {:username, :string, [min_length: 3, max_length: 32]}
             ]
    end

    test "rejects length option on non-string attribute type" do
      expected_msg =
        "length option not allowed for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture45 - length options apply only to string attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture45 do
          use Hologram.Entity

          attribute :count, :integer, length: 2
        end
      end
    end

    test "rejects max_length option on non-string attribute type" do
      expected_msg =
        "max_length option not allowed for attribute :held_at in Hologram.Entity.ValidatorTest.InlineEntityFixture46 - length options apply only to string attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture46 do
          use Hologram.Entity

          attribute :held_at, :datetime, max_length: 10
        end
      end
    end

    test "rejects non-integer length option" do
      expected_msg =
        "invalid length option \"2\" for attribute :country_code in Hologram.Entity.ValidatorTest.InlineEntityFixture47 - the length option must be a non-negative integer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture47 do
          use Hologram.Entity

          attribute :country_code, :string, length: "2"
        end
      end
    end

    test "rejects negative min_length option" do
      expected_msg =
        "invalid min_length option -1 for attribute :username in Hologram.Entity.ValidatorTest.InlineEntityFixture48 - the min_length option must be a non-negative integer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture48 do
          use Hologram.Entity

          attribute :username, :string, min_length: -1
        end
      end
    end

    test "rejects length option combined with min_length and max_length options" do
      expected_msg =
        "conflicting options for attribute :username in Hologram.Entity.ValidatorTest.InlineEntityFixture49 - the length option can't be combined with the min_length and max_length options"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture49 do
          use Hologram.Entity

          attribute :username, :string, length: 2, max_length: 5
        end
      end
    end

    test "rejects min_length greater than max_length" do
      expected_msg =
        "conflicting min_length and max_length options for attribute :username in Hologram.Entity.ValidatorTest.InlineEntityFixture50 - min_length 10 must be less than or equal to max_length 1"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture50 do
          use Hologram.Entity

          attribute :username, :string, min_length: 10, max_length: 1
        end
      end
    end

    test "rejects max_length: 0 without a min_length option" do
      expected_msg =
        "invalid max_length option 0 for attribute :code in Hologram.Entity.ValidatorTest.InlineEntityFixture211 - it leaves no value to store, since text needs at least 1 character unless the attribute sets min_length: 0"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture211 do
          use Hologram.Entity

          attribute :code, :string, max_length: 0
        end
      end
    end

    test "accepts max_length: 0 with min_length: 0" do
      defmodule InlineEntityFixture212 do
        use Hologram.Entity

        attribute :code, :string, max_length: 0, min_length: 0
      end

      assert InlineEntityFixture212.__attributes__() ==
               [{:code, :string, [max_length: 0, min_length: 0]}]
    end

    test "rejects an empty default for a string attribute setting no length rule" do
      expected_msg =
        ~s(invalid default value "" for attribute :code in Hologram.Entity.ValidatorTest.InlineEntityFixture213 - the default value doesn't satisfy the min_length option 1 - text needs at least 1 character unless the attribute sets min_length: 0)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture213 do
          use Hologram.Entity

          attribute :code, :string, default: ""
        end
      end
    end

    test "rejects an empty default below a declared min_length without the hint" do
      expected_msg =
        ~s(invalid default value "" for attribute :code in Hologram.Entity.ValidatorTest.InlineEntityFixture214 - the default value doesn't satisfy the min_length option 1)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture214 do
          use Hologram.Entity

          attribute :code, :string, default: "", min_length: 1
        end
      end
    end

    test "accepts an empty default for a string attribute setting min_length: 0" do
      defmodule InlineEntityFixture215 do
        use Hologram.Entity

        attribute :code, :string, default: "", min_length: 0
      end

      assert InlineEntityFixture215.__attributes__() ==
               [{:code, :string, [default: "", min_length: 0]}]
    end

    test "accepts format option on string attribute" do
      defmodule InlineEntityFixture51 do
        use Hologram.Entity

        attribute :email, :string, format: ~r/@/
        attribute :username, :string, format: ~r/^[a-z_]+$/, max_length: 32
      end

      assert [
               {:email, :string, [format: email_format]},
               {:username, :string, [format: username_format, max_length: 32]}
             ] = InlineEntityFixture51.__attributes__()

      assert Regex.source(email_format) == "@"
      assert Regex.source(username_format) == "^[a-z_]+$"
    end

    test "rejects format option on non-string attribute type" do
      expected_msg =
        "format option not allowed for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture52 - the format option applies only to string attributes"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture52 do
          use Hologram.Entity

          attribute :count, :integer, format: ~r/\d+/
        end
      end
    end

    test "rejects non-regex format option" do
      expected_msg =
        "invalid format option \"@\" for attribute :email in Hologram.Entity.ValidatorTest.InlineEntityFixture53 - the format option must be a Regex"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture53 do
          use Hologram.Entity

          attribute :email, :string, format: "@"
        end
      end
    end

    test "rejects default violating declared constraints" do
      expected_msg =
        "invalid default value 0 for attribute :count in Hologram.Entity.ValidatorTest.InlineEntityFixture54 - the default value doesn't satisfy the min option 1"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture54 do
          use Hologram.Entity

          attribute :count, :integer, min: 1, default: 0
        end
      end
    end

    test "rejects duplicate attribute name" do
      expected_msg =
        "duplicate name :title used for attribute in Hologram.Entity.ValidatorTest.InlineEntityFixture3 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture3 do
          use Hologram.Entity

          attribute :title, :string
          attribute :title, :integer
        end
      end
    end

    test "rejects attribute colliding with a to-one reference field" do
      expected_msg =
        "attribute :owner_id in Hologram.Entity.ValidatorTest.InlineEntityFixture26 derives entity field :owner_id, which collides with relationship :owner - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture26 do
          use Hologram.Entity

          relationship :owner, Module1
          attribute :owner_id, :string
        end
      end
    end

    test "rejects attribute name already used by relationship" do
      expected_msg =
        "duplicate name :owner used for attribute in Hologram.Entity.ValidatorTest.InlineEntityFixture4 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture4 do
          use Hologram.Entity

          relationship :owner, Module1

          attribute :owner, :string
        end
      end
    end

    test "accepts uuid attribute" do
      defmodule InlineEntityFixture82 do
        use Hologram.Entity

        attribute :external_id, :uuid, optional: true
      end

      assert InlineEntityFixture82.__attributes__() == [{:external_id, :uuid, [optional: true]}]
    end

    test "accepts attribute named user_id" do
      defmodule InlineEntityFixture75 do
        use Hologram.Entity

        attribute :user_id, :string
      end

      assert InlineEntityFixture75.__attributes__() == [{:user_id, :string, []}]
    end

    test "accepts attributes named after allow options" do
      defmodule InlineEntityFixture102 do
        use Hologram.Entity

        attribute :to, :string
        attribute :via, :string
        attribute :when, :string
      end

      assert InlineEntityFixture102.__attributes__() == [
               {:to, :string, []},
               {:via, :string, []},
               {:when, :string, []}
             ]
    end

    test "rejects enum attribute without values option" do
      expected_msg =
        "missing values option for enum attribute :status in Hologram.Entity.ValidatorTest.InlineEntityFixture7 - enum attributes require a values option with a non-empty list of unique non-nil atoms"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture7 do
          use Hologram.Entity

          attribute :status, :enum
        end
      end
    end

    test "rejects enum default outside declared values" do
      expected_msg =
        "invalid default value :c for enum attribute :status in Hologram.Entity.ValidatorTest.InlineEntityFixture14 - the default value must be one of the declared values or nil when the attribute is optional"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture14 do
          use Hologram.Entity

          attribute :status, :enum, values: [:a, :b], default: :c
        end
      end
    end

    test "rejects invalid enum values option" do
      invalid_values = [[], [:a, :a], [:a, nil], ["x", "y"], :not_a_list]

      for {values, index} <- Enum.with_index(invalid_values) do
        module_name = "Hologram.Entity.ValidatorTest.InvalidEnumValues#{index}"

        expected_msg =
          "invalid values option #{inspect(values)} for enum attribute :status in #{module_name} - the values option must be a non-empty list of unique non-nil atoms"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          attribute :status, :enum, values: #{inspect(values)}
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "accepts enum values that are modules" do
      defmodule ModuleEnumValuesFixture do
        use Hologram.Entity

        attribute :role, :enum, values: [:viewer, Hologram.Test.Fixtures.Role.Module1]
      end

      assert ModuleEnumValuesFixture.__attributes__() == [
               {:role, :enum, [values: [:viewer, Hologram.Test.Fixtures.Role.Module1]]}
             ]
    end

    test "rejects an enum value that is not a module and does not begin with a lowercase letter" do
      expected_msg =
        "invalid enum value :Active in Hologram.Entity.ValidatorTest.UppercaseEnumValueFixture - enum values that are not modules must begin with a lowercase letter or an underscore"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule UppercaseEnumValueFixture do
          use Hologram.Entity

          attribute :status, :enum, values: [:Active]
        end
      end
    end

    test "rejects an enum value too long to store" do
      expected_msg =
        "enum value :this_is_a_very_long_enum_value_used_to_exceed_the_postgres_enum_label_limit in Hologram.Entity.ValidatorTest.LongEnumValueFixture is too long to store (75 bytes, limit 63) - shorten it"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule LongEnumValueFixture do
          use Hologram.Entity

          attribute :status, :enum,
            values: [
              :this_is_a_very_long_enum_value_used_to_exceed_the_postgres_enum_label_limit
            ]
        end
      end
    end

    test "accepts the server_only option combined with optional and default" do
      defmodule InlineEntityFixture83 do
        use Hologram.Entity

        attribute :archived, :boolean, default: false, server_only: true
        attribute :secret_note, :string, optional: true, server_only: true
      end

      assert InlineEntityFixture83.__attributes__() == [
               {:archived, :boolean, [default: false, server_only: true]},
               {:secret_note, :string, [optional: true, server_only: true]}
             ]
    end

    test "accepts a required server-only attribute" do
      defmodule InlineEntityFixture84 do
        use Hologram.Entity

        attribute :token, :string, server_only: true
      end

      assert InlineEntityFixture84.__attributes__() == [{:token, :string, [server_only: true]}]
    end

    test "accepts a disabled server_only option" do
      defmodule InlineEntityFixture85 do
        use Hologram.Entity

        attribute :title, :string, server_only: false
      end

      assert InlineEntityFixture85.__attributes__() == [{:title, :string, [server_only: false]}]
    end

    test "accepts a unique attribute" do
      defmodule InlineEntityFixture88 do
        use Hologram.Entity

        attribute :slug, :string, unique: true
      end

      assert InlineEntityFixture88.__attributes__() == [{:slug, :string, [unique: true]}]
    end

    test "accepts a disabled unique option" do
      defmodule InlineEntityFixture89 do
        use Hologram.Entity

        attribute :title, :string, unique: false
      end

      assert InlineEntityFixture89.__attributes__() == [{:title, :string, [unique: false]}]
    end

    test "rejects non-boolean optional option" do
      expected_msg =
        "invalid optional option :yes for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture9 - the optional option must be true or false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture9 do
          use Hologram.Entity

          attribute :title, :string, optional: :yes
        end
      end
    end

    test "rejects non-boolean server_only option" do
      expected_msg =
        "invalid server_only option \"yes\" for attribute :token in Hologram.Entity.ValidatorTest.InlineEntityFixture86 - the server_only option must be true or false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture86 do
          use Hologram.Entity

          attribute :token, :string, server_only: "yes"
        end
      end
    end

    test "rejects non-boolean unique option" do
      expected_msg =
        "invalid unique option \"yes\" for attribute :slug in Hologram.Entity.ValidatorTest.InlineEntityFixture90 - the unique option must be true or false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture90 do
          use Hologram.Entity

          attribute :slug, :string, unique: "yes"
        end
      end
    end

    test "rejects a default on a unique attribute" do
      expected_msg =
        "invalid default value \"draft\" for unique attribute :slug in Hologram.Entity.ValidatorTest.InlineEntityFixture91 - a default is one value for every row that omits the attribute, so a unique attribute can't have one"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture91 do
          use Hologram.Entity

          attribute :slug, :string, default: "draft", unique: true
        end
      end
    end

    # A nil default is the absence of one, and nulls stay distinct - the pairing the refusal above
    # must not catch, since "unique when present" is what an optional unique attribute declares.
    test "accepts a nil default on an optional unique attribute" do
      defmodule InlineEntityFixture92 do
        use Hologram.Entity

        attribute :slug, :string, default: nil, optional: true, unique: true
      end

      assert InlineEntityFixture92.__attributes__() ==
               [{:slug, :string, [default: nil, optional: true, unique: true]}]
    end

    test "rejects an attribute named nil" do
      expected_msg =
        "invalid name nil used for attribute in Hologram.Entity.ValidatorTest.NilAttributeFixture - nil, true and false already stand for no value and for flags, so they can't name a declaration"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilAttributeFixture do
          use Hologram.Entity

          attribute nil, :string
        end
      end
    end

    test "rejects non-atom attribute name" do
      expected_msg =
        "invalid name \"title\" used for attribute in Hologram.Entity.ValidatorTest.InlineEntityFixture15 - declaration names must be atoms"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture15 do
          use Hologram.Entity

          attribute "title", :string
        end
      end
    end

    test "rejects non-keyword options" do
      expected_msg =
        "invalid options %{optional: true} for attribute :title in Hologram.Entity.ValidatorTest.InlineEntityFixture20 - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture20 do
          use Hologram.Entity

          attribute :title, :string, %{optional: true}
        end
      end
    end

    test "rejects the metadata field name" do
      expected_msg =
        "reserved name :__meta__ used for attribute in Hologram.Entity.ValidatorTest.ReservedAttrMeta - it holds the framework's own metadata on every entity struct and can't be declared"

      code = """
      defmodule Hologram.Entity.ValidatorTest.ReservedAttrMeta do
        use Hologram.Entity

        attribute :__meta__, :string
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    # $ marks every physical name the framework derives from a declared one, so a declaration
    # spelling it could collide with one - `title` beside its `title_$sort` companion, or the
    # revisions column. Refused here rather than at the collision, which the mapper only finds
    # while deriving names at boot.
    test "rejects an attribute name carrying the framework's name seam" do
      expected_msg =
        "invalid name :\"a$b\" used for attribute in Hologram.Entity.ValidatorTest.SeamAttr - $ is reserved for the physical names the framework derives, so a declared name can't contain it"

      code = """
      defmodule Hologram.Entity.ValidatorTest.SeamAttr do
        use Hologram.Entity

        attribute :"a$b", :string
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    # The database names derived from an attribute join it with single underscores, so one at
    # its ends or two in a row would put __ into them - `post__draft_$uidx`, `draft__$sort`.
    test "rejects an attribute name starting or ending with an underscore or holding two in a row" do
      for {name, index} <- Enum.with_index([:_draft, :draft_, :dr__aft]) do
        module_name = "Hologram.Entity.ValidatorTest.UnderscoreAttr#{index}"

        expected_msg =
          "invalid name #{inspect(name)} used for attribute in #{module_name} - a declared name can't start or end with _ or hold __, since the database names derived from it would hold __"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          attribute #{inspect(name)}, :string
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "accepts an attribute name with single underscores between its words" do
      defmodule InlineEntityFixture165 do
        use Hologram.Entity

        attribute :draft_status, :string
      end

      assert [{:draft_status, :string, []}] = InlineEntityFixture165.__attributes__()
    end

    test "rejects reserved system attribute names" do
      for reserved_name <- [
            :created_at,
            :id,
            :server_created_at,
            :server_created_seq,
            :server_updated_at,
            :server_updated_seq,
            :updated_at
          ] do
        module_name =
          "Hologram.Entity.ValidatorTest.ReservedAttr#{Macro.camelize(to_string(reserved_name))}"

        expected_msg =
          "reserved name #{inspect(reserved_name)} used for attribute in #{module_name} - system attributes :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at are managed automatically and can't be declared"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          attribute :#{reserved_name}, :string
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end
  end

  describe "validate_changes/2" do
    test "returns :ok for valid present pairs" do
      assert validate_changes(Module10, %{count: 5, username: "abcd"}) == :ok
    end

    test "does not require absent attributes" do
      assert validate_changes(Module2, %{}) == :ok
      assert validate_changes(Module2, %{b: 2}) == :ok
    end

    test "accepts nil for optional attribute" do
      assert validate_changes(Module2, %{b: nil}) == :ok
    end

    test "reports required violation for nil non-optional value" do
      assert validate_changes(Module2, %{c: nil}) == {:error, [{:c, :required}]}
    end

    test "reports type and constraint violations" do
      assert validate_changes(Module10, %{count: 0, username: 5}) ==
               {:error, [{:count, {:min, 1}}, {:username, {:type, :string}}]}
    end

    test "validates reference field pairs" do
      target_id = "02wSyz8E9khZO82QLJOgGt"

      assert validate_changes(Module3, %{c_id: target_id}) == :ok
      assert validate_changes(Module3, %{b_id: nil}) == :ok
      assert validate_changes(Module3, %{c_id: nil}) == {:error, [{:c_id, :required}]}
      assert validate_changes(Module3, %{c_id: "garbage"}) == {:error, [{:c_id, {:type, :id}}]}
    end

    test "reports unknown names" do
      assert validate_changes(Module2, %{e: 1}) == {:error, [{:e, :unknown}]}
    end

    test "reports empty text in a string attribute setting no length rule" do
      assert validate_changes(Module66, %{note: "", title: ""}) ==
               {:error, [{:note, {:min_length, 1}}, {:title, {:min_length, 1}}]}
    end

    test "accepts empty text in a string attribute setting min_length: 0" do
      assert validate_changes(Module66, %{suffix: ""}) == :ok
    end

    test "accepts whitespace-only text" do
      assert validate_changes(Module66, %{title: " "}) == :ok
    end

    test "reports max_bytes violations for a unique string one byte over" do
      assert validate_changes(Module19, %{slug: String.duplicate("a", 2693)}) ==
               {:error, [{:slug, {:max_bytes, 2692}}]}
    end

    test "reports max_bytes violations for a key's string one byte over its share" do
      assert validate_changes(Module53, %{a: String.duplicate("a", 1335)}) == :ok

      assert validate_changes(Module53, %{a: String.duplicate("a", 1336)}) ==
               {:error, [{:a, {:max_bytes, 1335}}]}
    end
  end

  describe "validate_deletable!/1" do
    test "refuses the user entity type" do
      assert_error Hologram.MisuseError, user_delete_message(Module14), fn ->
        validate_deletable!(Module14)
      end
    end

    test "accepts an entity type that isn't the user entity type" do
      assert validate_deletable!(Module1) == :ok
    end

    test "accepts a module that isn't an entity type" do
      assert validate_deletable!(__MODULE__) == :ok
    end
  end

  describe "validate_derived_name!/2" do
    test "reports a derived field named nil before its function" do
      line = __ENV__.line + 9

      expected_msg =
        "#{location(line)}invalid name nil used for derived field in Hologram.Entity.ValidatorTest.NilDerivedFixture - nil, true and false already stand for no value and for flags, so they can't name a declaration"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilDerivedFixture do
          use Hologram.Entity

          derived nil, :integer, 5
        end
      end
    end

    test "reports a derived field name that is no atom before its function" do
      line = __ENV__.line + 9

      expected_msg =
        ~s(#{location(line)}invalid name "copy" used for derived field in Hologram.Entity.ValidatorTest.StringDerivedFixture - declaration names must be atoms)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule StringDerivedFixture do
          use Hologram.Entity

          derived "copy", :integer, 5
        end
      end
    end

    test "reports a reserved derived field name before its function" do
      line = __ENV__.line + 9

      expected_msg =
        "#{location(line)}reserved name :id used for derived field in Hologram.Entity.ValidatorTest.ReservedDerivedFixture - system attributes :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at are managed automatically and can't be declared"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule ReservedDerivedFixture do
          use Hologram.Entity

          derived :id, :integer, 5
        end
      end
    end

    test "reports a derived field name holding $ before its function" do
      line = __ENV__.line + 9

      expected_msg =
        ~s|#{location(line)}invalid name :"a$b" used for derived field in Hologram.Entity.ValidatorTest.SeamDerivedFixture - $ is reserved for the physical names the framework derives, so a declared name can't contain it|

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule SeamDerivedFixture do
          use Hologram.Entity

          derived :"a$b", :integer, 5
        end
      end
    end

    # A module attribute quotes as a call, so its value is only known once the body runs.
    test "accepts a derived field named by a module attribute" do
      defmodule AttributeNamedDerivedFixture do
        use Hologram.Entity

        @name :copy

        derived @name, :integer, fn id -> id end
      end

      assert [{:copy, :integer, []}] = AttributeNamedDerivedFixture.__derived__()
    end
  end

  describe "validate_derived!/4" do
    # A derived field reaches no database name, so the underscore rule for attributes and
    # relationships doesn't apply to it.
    test "accepts a derived field name starting with an underscore" do
      defmodule InlineEntityFixture166 do
        use Hologram.Entity

        derived :_copy, :integer, fn -> 1 end
      end

      assert [{:_copy, :integer, []}] = InlineEntityFixture166.__derived__()
    end

    test "accepts each kind of type" do
      defmodule InlineEntityFixture142 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module28

        attribute :level, :integer

        derived :copy, :integer, fn level -> level end
        derived :row, Module28, fn -> nil end
        derived :rows, [Module28], fn -> nil end
        derived :tier, :enum, [values: [:low, :high]], fn -> :low end
      end

      assert InlineEntityFixture142.__derived__() == [
               {:copy, :integer, []},
               {:row, Module28, []},
               {:rows, [Module28], []},
               {:tier, :enum, [values: [:low, :high]]}
             ]
    end

    test "rejects a name an attribute declares" do
      expected_msg =
        "duplicate name :title used for derived field in Hologram.Entity.ValidatorTest.InlineEntityFixture144 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture144 do
          use Hologram.Entity

          attribute :title, :string

          derived :title, :string, fn -> "x" end
        end
      end
    end

    test "rejects an attribute declaring a derived field's name" do
      expected_msg =
        "duplicate name :title used for attribute in Hologram.Entity.ValidatorTest.InlineEntityFixture145 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture145 do
          use Hologram.Entity

          derived :title, :string, fn -> "x" end

          attribute :title, :string
        end
      end
    end

    test "rejects a name colliding with a reference field" do
      expected_msg =
        "derived field :owner_id in Hologram.Entity.ValidatorTest.InlineEntityFixture146 derives entity field :owner_id, which collides with relationship :owner - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture146 do
          use Hologram.Entity

          relationship :owner, Hologram.Test.Fixtures.Entity.Module1

          derived :owner_id, :uuid, fn -> nil end
        end
      end
    end

    test "rejects a second derived field of the same name" do
      expected_msg =
        "duplicate name :title used for derived field in Hologram.Entity.ValidatorTest.InlineEntityFixture156 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture156 do
          use Hologram.Entity

          derived :title, :string, fn -> "x" end
          derived :title, :string, fn -> "y" end
        end
      end
    end

    test "rejects a relationship declaring a derived field's name" do
      expected_msg =
        "duplicate name :owner used for relationship in Hologram.Entity.ValidatorTest.InlineEntityFixture157 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture157 do
          use Hologram.Entity

          derived :owner, :string, fn -> "x" end

          relationship :owner, Hologram.Test.Fixtures.Entity.Module1
        end
      end
    end

    test "rejects a relationship deriving a derived field's name as its reference field" do
      expected_msg =
        "relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture158 derives entity field :owner_id, which collides with derived field :owner_id - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture158 do
          use Hologram.Entity

          derived :owner_id, :uuid, fn -> nil end

          relationship :owner, Hologram.Test.Fixtures.Entity.Module1
        end
      end
    end

    test "rejects options that are no keyword list" do
      expected_msg =
        "invalid options [:a, :b] for derived field :title in Hologram.Entity.ValidatorTest.InlineEntityFixture159 - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture159 do
          use Hologram.Entity

          derived :title, :string, [:a, :b], fn -> "x" end
        end
      end
    end

    test "rejects a list of several entity type modules" do
      expected_msg =
        "invalid type [Hologram.Test.Fixtures.Entity.Module1, Hologram.Test.Fixtures.Entity.Module2] for derived field :rows in Hologram.Entity.ValidatorTest.InlineEntityFixture160 - the type of a derived field is an attribute type (:boolean, :date, :datetime, :enum, :float, :id, :integer, :string, :time, :uuid), an entity type module (one row) or a one-element list wrapping an entity type module (a set)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture160 do
          use Hologram.Entity

          derived :rows, [Module1, Module2], fn -> nil end
        end
      end
    end

    test "rejects an unknown type" do
      expected_msg =
        "invalid type :text for derived field :title in Hologram.Entity.ValidatorTest.InlineEntityFixture147 - the type of a derived field is an attribute type (:boolean, :date, :datetime, :enum, :float, :id, :integer, :string, :time, :uuid), an entity type module (one row) or a one-element list wrapping an entity type module (a set)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture147 do
          use Hologram.Entity

          derived :title, :text, fn -> "x" end
        end
      end
    end

    test "rejects a list of something other than an entity type module" do
      expected_msg =
        "invalid type [:integer] for derived field :counts in Hologram.Entity.ValidatorTest.InlineEntityFixture148 - the type of a derived field is an attribute type (:boolean, :date, :datetime, :enum, :float, :id, :integer, :string, :time, :uuid), an entity type module (one row) or a one-element list wrapping an entity type module (a set)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture148 do
          use Hologram.Entity

          derived :counts, [:integer], fn -> nil end
        end
      end
    end

    test "rejects an option other than values" do
      expected_msg =
        "unknown option :optional for derived field :title in Hologram.Entity.ValidatorTest.InlineEntityFixture149 - valid derived field options are: :values"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture149 do
          use Hologram.Entity

          derived :title, :string, [optional: true], fn -> "x" end
        end
      end
    end

    test "rejects an enum without values" do
      expected_msg =
        "missing values option for enum derived field :tier in Hologram.Entity.ValidatorTest.InlineEntityFixture150 - an enum derived field names its values, bracketed before the function: derived :tier, :enum, [values: [...]], fn ... end"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture150 do
          use Hologram.Entity

          derived :tier, :enum, fn -> :low end
        end
      end
    end

    test "rejects invalid enum values" do
      expected_msg =
        "invalid values option [] for enum derived field :tier in Hologram.Entity.ValidatorTest.InlineEntityFixture151 - the values option must be a non-empty list of unique non-nil atoms"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture151 do
          use Hologram.Entity

          derived :tier, :enum, [values: []], fn -> :low end
        end
      end
    end

    test "rejects values on a type other than an enum" do
      expected_msg =
        "values option not allowed for derived field :level in Hologram.Entity.ValidatorTest.InlineEntityFixture152 - the values option applies only to enum derived fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture152 do
          use Hologram.Entity

          derived :level, :integer, [values: [:low]], fn -> 1 end
        end
      end
    end
  end

  describe "validate_derived_heads!/1" do
    test "accepts every kind of field as an argument" do
      defmodule InlineEntityFixture153 do
        use Hologram.Entity

        alias Hologram.Test.Fixtures.Entity.Module1
        alias Hologram.Test.Fixtures.Entity.Module27
        alias Hologram.Test.Fixtures.Entity.Module28

        attribute :title, :string

        relationship :owner, Module1
        relationship :messages, [Module28], inverse: channel
        relationship :topic, Module27, inverse: channel

        derived :all,
                :string,
                fn title, id, created_at, updated_at, owner_id, owner, messages, topic, other ->
                  title
                end

        derived :other, :string, fn title -> title end
      end

      assert InlineEntityFixture153.__derived__() == [
               {:all, :string, []},
               {:other, :string, []}
             ]
    end

    test "rejects an argument naming no field" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}last_seen_at is not a field of Hologram.Entity.ValidatorTest.InlineEntityFixture154 - the arguments of derived field :unread's function name the fields it reads: created_at, id, last_read_at, server_created_at, server_created_seq, server_updated_at, server_updated_seq, updated_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture154 do
          use Hologram.Entity

          attribute :last_read_at, :datetime

          derived :unread, :boolean, fn last_seen_at -> last_seen_at end
        end
      end
    end

    test "rejects a derived field reading itself" do
      line = __ENV__.line + 9

      expected_msg =
        "#{location(line)}derived field :total in Hologram.Entity.ValidatorTest.InlineEntityFixture155 reads itself - a derived field is computed from other fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture155 do
          use Hologram.Entity

          derived :total, :integer, fn total -> total end
        end
      end
    end
  end

  describe "validate_model!/1" do
    test "returns :ok for empty model" do
      assert validate_model!([]) == :ok
    end

    test "returns :ok when every relationship target is an entity type module" do
      assert validate_model!([Module1, Module2, Module3]) == :ok
    end

    test "rejects a relationship targeting a non-entity module" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture22 do
        use Hologram.Entity

        relationship :owner, Hologram.Reflection
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture22 targets Hologram.Reflection, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture22])
      end
    end

    test "rejects a relationship targeting a nonexistent module" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture23 do
        use Hologram.Entity

        relationship :owner, NonExistent.Module
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture23 targets NonExistent.Module, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture23])
      end
    end

    test "collects all violations across the model and raises once" do
      a_line = __ENV__.line + 5

      defmodule InlineEntityFixture24 do
        use Hologram.Entity

        relationship :a, Hologram.Reflection
      end

      b_line = __ENV__.line + 5

      defmodule InlineEntityFixture25 do
        use Hologram.Entity

        relationship :b, [NonExistent.Module]
        relationship :c, Module2
      end

      expected_msg =
        "invalid data model:\n  * #{location(a_line)}relationship :a in Hologram.Entity.ValidatorTest.InlineEntityFixture24 targets Hologram.Reflection, which is not an entity type module\n  * #{location(b_line)}relationship :b in Hologram.Entity.ValidatorTest.InlineEntityFixture25 targets NonExistent.Module, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture24, InlineEntityFixture25])
      end
    end

    test "returns :ok when every inverse reverses a relationship of its related type" do
      assert validate_model!([Module26, Module27, Module28, Module29]) == :ok
    end

    test "returns :ok for a self-referencing inverse" do
      defmodule InlineEntityFixture127 do
        use Hologram.Entity

        relationship :parent, __MODULE__, optional: true
        relationship :children, [__MODULE__], inverse: parent, sort: created_at
      end

      assert validate_model!([InlineEntityFixture127]) == :ok
    end

    test "returns :ok for self-referencing inverses of a to-one and of a to-many" do
      assert validate_model!([Module30]) == :ok
    end

    test "returns :ok for an inverse set of a unique to-one" do
      defmodule InlineEntityFixture139 do
        use Hologram.Entity

        relationship :owner, Hologram.Entity.ValidatorTest.InlineEntityFixture140, unique: true
      end

      defmodule InlineEntityFixture140 do
        use Hologram.Entity

        relationship :owned, [Hologram.Entity.ValidatorTest.InlineEntityFixture139],
          inverse: owner
      end

      assert validate_model!([InlineEntityFixture139, InlineEntityFixture140]) == :ok
    end

    test "lists every violation of one inverse in the order its checks run" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture141 do
        use Hologram.Entity

        relationship :messages, [Module28], inverse: chanel, sort: posted_at
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :messages in Hologram.Entity.ValidatorTest.InlineEntityFixture141 is the inverse of :chanel, which Hologram.Test.Fixtures.Entity.Module28 does not declare - its relationships are: :channel, :labels\n  * #{location(line)}relationship :messages in Hologram.Entity.ValidatorTest.InlineEntityFixture141 has an invalid sort option - unknown attribute :posted_at in Hologram.Test.Fixtures.Entity.Module28 - known attributes: :body, :created_at, :id, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture141])
      end
    end

    test "judges no order of a stored to-many targeting a non-entity module" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture164 do
        use Hologram.Entity

        relationship :owners, [Hologram.Reflection], sort: name
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture164 targets Hologram.Reflection, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture164])
      end
    end

    test "rejects an inverse targeting a non-entity module" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture128 do
        use Hologram.Entity

        relationship :owners, [Hologram.Reflection], inverse: owner
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture128 targets Hologram.Reflection, which is not an entity type module"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture128])
      end
    end

    test "rejects an inverse of a relationship the related type does not declare" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture129 do
        use Hologram.Entity

        relationship :messages, [Module28], inverse: chanel
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :messages in Hologram.Entity.ValidatorTest.InlineEntityFixture129 is the inverse of :chanel, which Hologram.Test.Fixtures.Entity.Module28 does not declare - its relationships are: :channel, :labels"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture129])
      end
    end

    test "rejects an inverse of a relationship on a related type declaring none" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture130 do
        use Hologram.Entity

        relationship :owners, [Module1], inverse: owner
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture130 is the inverse of :owner, which Hologram.Test.Fixtures.Entity.Module1 does not declare - it declares none"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture130])
      end
    end

    test "rejects an inverse of an inverse" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture131 do
        use Hologram.Entity

        relationship :channels, [Module26], inverse: messages
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :channels in Hologram.Entity.ValidatorTest.InlineEntityFixture131 is the inverse of :messages, which is itself an inverse in Hologram.Test.Fixtures.Entity.Module26 - an inverse reverses a stored relationship"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture131])
      end
    end

    test "rejects an inverse of a relationship pointing at another type" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture132 do
        use Hologram.Entity

        relationship :messages, [Module28], inverse: channel
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :messages in Hologram.Entity.ValidatorTest.InlineEntityFixture132 is the inverse of :channel, which points at Hologram.Test.Fixtures.Entity.Module26 in Hologram.Test.Fixtures.Entity.Module28, not at Hologram.Entity.ValidatorTest.InlineEntityFixture132"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture132])
      end
    end

    test "rejects a single inverse of a to-many" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture133 do
        use Hologram.Entity

        relationship :label_owner, Hologram.Entity.ValidatorTest.InlineEntityFixture134,
          inverse: labels
      end

      defmodule InlineEntityFixture134 do
        use Hologram.Entity

        relationship :labels, [Hologram.Entity.ValidatorTest.InlineEntityFixture133]
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :label_owner in Hologram.Entity.ValidatorTest.InlineEntityFixture133 is the inverse of :labels, which is to-many in Hologram.Entity.ValidatorTest.InlineEntityFixture134 - declare it as [Hologram.Entity.ValidatorTest.InlineEntityFixture134]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture133, InlineEntityFixture134])
      end
    end

    test "rejects a single inverse of a to-one that is not unique" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture135 do
        use Hologram.Entity

        relationship :owned, Hologram.Entity.ValidatorTest.InlineEntityFixture136, inverse: owner
      end

      defmodule InlineEntityFixture136 do
        use Hologram.Entity

        relationship :owner, Hologram.Entity.ValidatorTest.InlineEntityFixture135
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owned in Hologram.Entity.ValidatorTest.InlineEntityFixture135 is the inverse of :owner, which is not unique in Hologram.Entity.ValidatorTest.InlineEntityFixture136 - declare it as [Hologram.Entity.ValidatorTest.InlineEntityFixture136], or make Hologram.Entity.ValidatorTest.InlineEntityFixture136's owner unique: true"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture135, InlineEntityFixture136])
      end
    end

    test "rejects an invalid sort option on an inverse" do
      defmodule InlineEntityFixture137 do
        use Hologram.Entity

        relationship :channel, Hologram.Entity.ValidatorTest.InlineEntityFixture138
      end

      line = __ENV__.line + 5

      defmodule InlineEntityFixture138 do
        use Hologram.Entity

        relationship :messages, [Hologram.Entity.ValidatorTest.InlineEntityFixture137],
          inverse: channel,
          sort: posted_at
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :messages in Hologram.Entity.ValidatorTest.InlineEntityFixture138 has an invalid sort option - unknown attribute :posted_at in Hologram.Entity.ValidatorTest.InlineEntityFixture137 - known attributes: :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture137, InlineEntityFixture138])
      end
    end

    test "returns :ok for a stored to-many ordered by what its related type can be sorted by" do
      defmodule InlineEntityFixture162 do
        use Hologram.Entity

        relationship :items, [Module2], sort: [c, created_at: :desc]
      end

      assert validate_model!([InlineEntityFixture162]) == :ok
    end

    test "rejects an invalid sort option on a stored to-many" do
      line = __ENV__.line + 5

      defmodule InlineEntityFixture163 do
        use Hologram.Entity

        relationship :owners, [Module1], sort: posted_at
      end

      expected_msg =
        "invalid data model:\n  * #{location(line)}relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture163 has an invalid sort option - unknown attribute :posted_at in Hologram.Test.Fixtures.Entity.Module1 - known attributes: :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_model!([InlineEntityFixture163])
      end
    end
  end

  describe "validate_relationship!/4" do
    test "accepts an inverse set" do
      defmodule InlineEntityFixture113 do
        use Hologram.Entity

        relationship :owners, [Module1], inverse: owner
      end

      assert InlineEntityFixture113.__inverse_relationships__() == [
               {:owners, [Module1], [inverse: :owner]}
             ]
    end

    test "accepts a single inverse" do
      defmodule InlineEntityFixture114 do
        use Hologram.Entity

        relationship :owner, Module1, inverse: owned
      end

      assert InlineEntityFixture114.__inverse_relationships__() == [
               {:owner, Module1, [inverse: :owned]}
             ]
    end

    test "accepts the sort option of an inverse set as a name and as a list" do
      defmodule InlineEntityFixture115 do
        use Hologram.Entity

        relationship :drafts, [Module1], inverse: owner, sort: title
        relationship :owners, [Module1], inverse: owner, sort: [title, created_at: :desc]
      end

      assert InlineEntityFixture115.__inverse_relationships__() == [
               {:drafts, [Module1], [inverse: :owner, sort: :title]},
               {:owners, [Module1], [inverse: :owner, sort: [:title, created_at: :desc]]}
             ]
    end

    test "accepts the sort option of a stored to-many as a name and as a list" do
      defmodule InlineEntityFixture161 do
        use Hologram.Entity

        relationship :drafts, [Module1], sort: title
        relationship :owners, [Module1], sort: [title, created_at: :desc]
      end

      assert InlineEntityFixture161.__relationships__() == [
               {:drafts, [Module1], [sort: :title]},
               {:owners, [Module1], [sort: [:title, created_at: :desc]]}
             ]
    end

    # An inverse stores no reference, so the field a to-one would derive is free.
    test "accepts an attribute named like the reference field a single inverse does not derive" do
      defmodule InlineEntityFixture116 do
        use Hologram.Entity

        attribute :owner_id, :string

        relationship :owner, Module1, inverse: owned
      end

      assert InlineEntityFixture116.__inverse_relationships__() == [
               {:owner, Module1, [inverse: :owned]}
             ]
    end

    test "accepts a unique to-one relationship" do
      defmodule InlineEntityFixture109 do
        use Hologram.Entity

        relationship :owner, Module1, unique: true
      end

      assert InlineEntityFixture109.__relationships__() == [{:owner, Module1, [unique: true]}]
    end

    test "accepts a disabled unique option on a relationship" do
      defmodule InlineEntityFixture110 do
        use Hologram.Entity

        relationship :owner, Module1, unique: false
      end

      assert InlineEntityFixture110.__relationships__() == [{:owner, Module1, [unique: false]}]
    end

    test "rejects a to-one reference field colliding with an attribute" do
      expected_msg =
        "relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture27 derives entity field :owner_id, which collides with attribute :owner_id - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture27 do
          use Hologram.Entity

          attribute :owner_id, :string
          relationship :owner, Module1
        end
      end
    end

    test "rejects duplicate relationship name" do
      expected_msg =
        "duplicate name :owner used for relationship in Hologram.Entity.ValidatorTest.InlineEntityFixture5 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture5 do
          use Hologram.Entity

          relationship :owner, Module1
          relationship :owner, Module2
        end
      end
    end

    test "rejects relationship name already used by attribute" do
      expected_msg =
        "duplicate name :title used for relationship in Hologram.Entity.ValidatorTest.InlineEntityFixture6 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture6 do
          use Hologram.Entity

          attribute :title, :string

          relationship :title, Module1
        end
      end
    end

    test "rejects non-boolean optional option" do
      expected_msg =
        "invalid optional option 1 for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture11 - the optional option must be true or false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture11 do
          use Hologram.Entity

          relationship :owner, Module1, optional: 1
        end
      end
    end

    test "rejects non-boolean unique option on a relationship" do
      expected_msg =
        "invalid unique option :yes for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture111 - the unique option must be true or false"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture111 do
          use Hologram.Entity

          relationship :owner, Module1, unique: :yes
        end
      end
    end

    test "rejects a unique to-many relationship" do
      expected_msg =
        "invalid unique option for relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture112 - unique applies to a to-one relationship, and a to-many holds no reference to repeat"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture112 do
          use Hologram.Entity

          relationship :owners, [Module1], unique: true
        end
      end
    end

    test "rejects a to-one relationship to the role grant store" do
      expected_msg =
        "relationship :grant in Hologram.Entity.ValidatorTest.InlineEntityFixture198 stores a reference to Hologram.Auth.RoleGrant - a grant can't be referenced, since revoking deletes it and a migration renaming its entity type or role gives it a new id - store the user, entity type, entity and role instead, and find the grant by them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture198 do
          use Hologram.Entity

          relationship :grant, Hologram.Auth.RoleGrant
        end
      end
    end

    test "rejects a to-many relationship to the role grant store" do
      expected_msg =
        "relationship :grants in Hologram.Entity.ValidatorTest.InlineEntityFixture199 stores a reference to Hologram.Auth.RoleGrant - a grant can't be referenced, since revoking deletes it and a migration renaming its entity type or role gives it a new id - store the user, entity type, entity and role instead, and find the grant by them"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture199 do
          use Hologram.Entity

          relationship :grants, [Hologram.Auth.RoleGrant]
        end
      end
    end

    # An inverse stores nothing, so it pins no grant row.
    test "accepts an inverse of a role grant store relationship" do
      defmodule InlineEntityFixture200 do
        use Hologram.Entity

        relationship :grants, [Hologram.Auth.RoleGrant], inverse: user
      end

      assert InlineEntityFixture200.__inverse_relationships__() == [
               {:grants, [Hologram.Auth.RoleGrant], [inverse: :user]}
             ]
    end

    test "rejects an inverse naming a relationship with a value that is not an atom" do
      expected_msg =
        "invalid inverse option \"owner\" for relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture117 - the inverse option names the relationship it reverses on the related type"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture117 do
          use Hologram.Entity

          relationship :owners, [Module1], inverse: ^"owner"
        end
      end
    end

    test "rejects an inverse naming nothing" do
      expected_msg =
        "invalid inverse option nil for relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture125 - the inverse option names the relationship it reverses on the related type"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture125 do
          use Hologram.Entity

          relationship :owners, [Module1], inverse: ^nil
        end
      end
    end

    test "rejects a to-one whose reference field collides with a declared inverse" do
      expected_msg =
        "relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture126 derives entity field :owner_id, which collides with relationship :owner_id - every declaration must derive distinct fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture126 do
          use Hologram.Entity

          relationship :owner_id, Module1, inverse: owned
          relationship :owner, Module1
        end
      end
    end

    test "rejects the optional option on an inverse" do
      expected_msg =
        "invalid optional option for relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture118 - an inverse takes its semantics from the relationship it reverses"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture118 do
          use Hologram.Entity

          relationship :owners, [Module1], inverse: owner, optional: true
        end
      end
    end

    test "rejects the unique option on an inverse" do
      expected_msg =
        "invalid unique option for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture119 - an inverse takes its semantics from the relationship it reverses"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture119 do
          use Hologram.Entity

          relationship :owner, Module1, inverse: owned, unique: true
        end
      end
    end

    test "rejects the sort option on a stored to-one" do
      expected_msg =
        "invalid sort option for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture120 - sort applies to a to-many relationship"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture120 do
          use Hologram.Entity

          relationship :owner, Module1, sort: title
        end
      end
    end

    test "rejects the sort option on a single inverse" do
      expected_msg =
        "invalid sort option for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture121 - sort applies to a to-many relationship"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture121 do
          use Hologram.Entity

          relationship :owner, Module1, inverse: owned, sort: title
        end
      end
    end

    test "rejects a sort option of another shape" do
      expected_msg =
        "invalid sort option [] for relationship :owners in Hologram.Entity.ValidatorTest.InlineEntityFixture122 - the sort option takes an attribute name or a list of names and {name, :asc | :desc} pairs"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture122 do
          use Hologram.Entity

          relationship :owners, [Module1], inverse: owner, sort: ^[]
        end
      end
    end

    test "rejects an inverse named like a declared attribute" do
      expected_msg =
        "duplicate name :owners used for relationship in Hologram.Entity.ValidatorTest.InlineEntityFixture123 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture123 do
          use Hologram.Entity

          attribute :owners, :string

          relationship :owners, [Module1], inverse: owner
        end
      end
    end

    test "rejects an attribute named like a declared inverse" do
      expected_msg =
        "duplicate name :owners used for attribute in Hologram.Entity.ValidatorTest.InlineEntityFixture124 - attribute, relationship and derived field names share one namespace and must be unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture124 do
          use Hologram.Entity

          relationship :owners, [Module1], inverse: owner

          attribute :owners, :string
        end
      end
    end

    test "rejects non-atom relationship name" do
      expected_msg =
        "invalid name \"owner\" used for relationship in Hologram.Entity.ValidatorTest.InlineEntityFixture16 - declaration names must be atoms"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture16 do
          use Hologram.Entity

          relationship "owner", Module1
        end
      end
    end

    test "rejects non-keyword options" do
      expected_msg =
        "invalid options [:optional] for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture21 - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture21 do
          use Hologram.Entity

          relationship :owner, Module1, [:optional]
        end
      end
    end

    test "rejects the metadata field name" do
      expected_msg =
        "reserved name :__meta__ used for relationship in Hologram.Entity.ValidatorTest.ReservedRelationshipMeta - it holds the framework's own metadata on every entity struct and can't be declared"

      code = """
      defmodule Hologram.Entity.ValidatorTest.ReservedRelationshipMeta do
        use Hologram.Entity

        relationship :__meta__, Hologram.Test.Fixtures.Entity.Module1
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "rejects a relationship name carrying the framework's name seam" do
      expected_msg =
        "invalid name :\"r$x\" used for relationship in Hologram.Entity.ValidatorTest.SeamRelationship - $ is reserved for the physical names the framework derives, so a declared name can't contain it"

      code = """
      defmodule Hologram.Entity.ValidatorTest.SeamRelationship do
        use Hologram.Entity

        relationship :"r$x", Hologram.Test.Fixtures.Entity.Module1
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    # An inverse stores nothing, but the rule stays the same for it, so a relationship keeps it
    # when it stops being an inverse.
    test "rejects an inverse relationship name starting with an underscore" do
      expected_msg =
        "invalid name :_posts used for relationship in Hologram.Entity.ValidatorTest.UnderscoreInverse - a declared name can't start or end with _ or hold __, since the database names derived from it would hold __"

      code = """
      defmodule Hologram.Entity.ValidatorTest.UnderscoreInverse do
        use Hologram.Entity

        relationship :_posts, [Hologram.Test.Fixtures.Entity.Module1], inverse: author
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "accepts a relationship name with single underscores between its words" do
      defmodule InlineEntityFixture167 do
        use Hologram.Entity

        relationship :draft_owner, Hologram.Test.Fixtures.Entity.Module1
      end

      assert [{:draft_owner, Hologram.Test.Fixtures.Entity.Module1, []}] =
               InlineEntityFixture167.__relationships__()
    end

    test "rejects a relationship name starting or ending with an underscore or holding two in a row" do
      for {name, index} <- Enum.with_index([:_owner, :owner_, :ow__ner]) do
        module_name = "Hologram.Entity.ValidatorTest.UnderscoreRelationship#{index}"

        expected_msg =
          "invalid name #{inspect(name)} used for relationship in #{module_name} - a declared name can't start or end with _ or hold __, since the database names derived from it would hold __"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          relationship #{inspect(name)}, Hologram.Test.Fixtures.Entity.Module1
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "rejects reserved system attribute names" do
      for reserved_name <- [
            :created_at,
            :id,
            :server_created_at,
            :server_created_seq,
            :server_updated_at,
            :server_updated_seq,
            :updated_at
          ] do
        module_name =
          "Hologram.Entity.ValidatorTest.ReservedRelationship#{Macro.camelize(to_string(reserved_name))}"

        expected_msg =
          "reserved name #{inspect(reserved_name)} used for relationship in #{module_name} - system attributes :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at are managed automatically and can't be declared"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          relationship :#{reserved_name}, Hologram.Test.Fixtures.Entity.Module1
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "rejects invalid relationship type shape" do
      invalid_types = [
        ":string",
        "\"Task\"",
        "5",
        "[]",
        "[Hologram.Test.Fixtures.Entity.Module1, Hologram.Test.Fixtures.Entity.Module2]"
      ]

      for {type_code, index} <- Enum.with_index(invalid_types) do
        module_name = "Hologram.Entity.ValidatorTest.InvalidRelationshipType#{index}"

        {type_value, _binding} = Code.eval_string(type_code)

        expected_msg =
          "invalid type #{inspect(type_value)} for relationship :owner in #{module_name} - the relationship type must be an entity type module (to-one) or a one-element list wrapping an entity type module (to-many)"

        code = """
        defmodule #{module_name} do
          use Hologram.Entity

          relationship :owner, #{type_code}
        end
        """

        assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
      end
    end

    test "rejects the old_clients_get option on a relationship" do
      expected_msg =
        "unknown option :old_clients_get for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture209 - valid relationship options are: :inverse, :optional, :sort, :unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture209 do
          use Hologram.Entity

          relationship :owner, Module1, old_clients_get: nil
        end
      end
    end

    test "rejects unknown relationship option" do
      expected_msg =
        "unknown option :default for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture12 - valid relationship options are: :inverse, :optional, :sort, :unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture12 do
          use Hologram.Entity

          relationship :owner, Module1, default: nil
        end
      end
    end

    test "rejects the server_only option on a relationship" do
      expected_msg =
        "unknown option :server_only for relationship :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture87 - valid relationship options are: :inverse, :optional, :sort, :unique"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture87 do
          use Hologram.Entity

          relationship :owner, Module1, server_only: true
        end
      end
    end
  end

  describe "validate_role!/3" do
    test "accepts a role name already used by an attribute" do
      defmodule InlineEntityFixture55 do
        use Hologram.Entity

        attribute :owner, :string

        role :owner
      end

      assert InlineEntityFixture55.__roles__() == [{:owner, []}]
    end

    test "accepts granted_to option" do
      defmodule InlineEntityFixture68 do
        use Hologram.Entity

        role :owner, granted_to: :creator
      end

      assert InlineEntityFixture68.__roles__() == [{:owner, [granted_to: :creator]}]
    end

    test "accepts granted_to option on several roles of one entity type" do
      defmodule InlineEntityFixture69 do
        use Hologram.Entity

        role :author, granted_to: :creator
        role :owner, granted_to: :creator
      end

      assert InlineEntityFixture69.__roles__() == [
               {:author, [granted_to: :creator]},
               {:owner, [granted_to: :creator]}
             ]
    end

    test "accepts granted_to option set to nil" do
      defmodule InlineEntityFixture93 do
        use Hologram.Entity

        role :owner, granted_to: nil
      end

      assert InlineEntityFixture93.__roles__() == [{:owner, []}]
    end

    test "rejects granted_to option other than :creator or nil" do
      expected_msg =
        "invalid granted_to option false for role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture70 - the granted_to option must be :creator or nil"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture70 do
          use Hologram.Entity

          role :owner, granted_to: false
        end
      end
    end

    test "rejects a role named true" do
      expected_msg =
        "invalid name true used for role in Hologram.Entity.ValidatorTest.TrueRoleFixture - nil, true and false already stand for no value and for flags, so they can't name a declaration"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule TrueRoleFixture do
          use Hologram.Entity

          role true
        end
      end
    end

    test "rejects a role named nil" do
      expected_msg =
        "invalid name nil used for role in Hologram.Entity.ValidatorTest.NilRoleFixture - nil, true and false already stand for no value and for flags, so they can't name a declaration"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilRoleFixture do
          use Hologram.Entity

          role nil
        end
      end
    end

    test "rejects non-atom role name" do
      expected_msg =
        "invalid name \"owner\" used for role in Hologram.Entity.ValidatorTest.InlineEntityFixture57 - declaration names must be atoms"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture57 do
          use Hologram.Entity

          role "owner"
        end
      end
    end

    test "rejects a role name that does not begin with a lowercase letter" do
      expected_msg =
        "invalid role name :Owner in Hologram.Entity.ValidatorTest.UppercaseRoleNameFixture - role names that are not modules must begin with a lowercase letter or an underscore"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule UppercaseRoleNameFixture do
          use Hologram.Entity

          role :Owner
        end
      end
    end

    test "rejects a role name too long to store" do
      expected_msg =
        "role name :this_is_a_very_long_role_name_used_to_exceed_the_postgres_enum_label_limit in Hologram.Entity.ValidatorTest.LongRoleNameFixture is too long to store (74 bytes, limit 63) - shorten it"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule LongRoleNameFixture do
          use Hologram.Entity

          role :this_is_a_very_long_role_name_used_to_exceed_the_postgres_enum_label_limit
        end
      end
    end

    test "rejects the removed scope option" do
      expected_msg =
        "scope option for role :admin in Hologram.Entity.ValidatorTest.InlineEntityFixture67 - the scope option was removed, define global roles as modules with use Hologram.Role"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture67 do
          use Hologram.Entity

          role :admin, scope: :global
        end
      end
    end

    test "rejects the old_clients_get option on a role" do
      expected_msg =
        "unknown option :old_clients_get for role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture210 - valid role options are: :extends, :granted_to"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture210 do
          use Hologram.Entity

          role :owner, old_clients_get: nil
        end
      end
    end

    test "rejects unknown role option" do
      expected_msg =
        "unknown option :owner_only for role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture58 - valid role options are: :extends, :granted_to"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture58 do
          use Hologram.Entity

          role :owner, owner_only: true
        end
      end
    end
  end

  describe "validate_roles!/1" do
    test "accepts a role extending a role declared further down the module body" do
      defmodule InlineEntityFixture59 do
        use Hologram.Entity

        role :owner, extends: :viewer
        role :viewer
      end

      assert InlineEntityFixture59.__roles__() == [{:owner, [extends: :viewer]}, {:viewer, []}]
    end

    test "accepts the same extends target from several declarations" do
      defmodule SharedExtendsTargetPolicy do
        use Hologram.Policy

        role :editor
        role :owner, extends: :editor
      end

      defmodule SharedExtendsTargetEntity do
        use Hologram.Entity

        policy SharedExtendsTargetPolicy

        role :owner, extends: :editor
      end

      assert SharedExtendsTargetEntity.__roles__() == [
               {:editor, []},
               {:owner, [extends: [:editor]]}
             ]
    end

    test "rejects extends option with a non-atom target in the list" do
      expected_msg =
        "invalid extends option [:viewer, \"editor\"] for role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture60 - the extends option must be a role name or a non-empty list of role names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture60 do
          use Hologram.Entity

          role :owner, extends: [:viewer, "editor"]
          role :viewer
        end
      end
    end

    test "rejects empty extends option list" do
      expected_msg =
        "invalid extends option [] for role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture61 - the extends option must be a role name or a non-empty list of role names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture61 do
          use Hologram.Entity

          role :owner, extends: []
        end
      end
    end

    test "rejects nil extends option" do
      expected_msg =
        "invalid extends option nil for role :owner in Hologram.Entity.ValidatorTest.NilExtendsFixture - the extends option must be a role name or a non-empty list of role names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule NilExtendsFixture do
          use Hologram.Entity

          role :owner, extends: nil
        end
      end
    end

    test "rejects extends option naming a role twice" do
      expected_msg =
        "repeated role :editor in the extends option of role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture103 - name each role once"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture103 do
          use Hologram.Entity

          role :editor
          role :viewer
          role :owner, extends: [:editor, :viewer, :editor]
        end
      end
    end

    test "rejects a repeated undeclared extends target as a repeat" do
      expected_msg =
        "repeated role :editor in the extends option of role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture104 - name each role once"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture104 do
          use Hologram.Entity

          role :owner, extends: [:editor, :editor]
        end
      end
    end

    test "rejects role extending an undeclared role" do
      expected_msg =
        "unknown role :editor in the extends option of role :owner in Hologram.Entity.ValidatorTest.InlineEntityFixture62 - declared roles are: :owner, :viewer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture62 do
          use Hologram.Entity

          role :owner, extends: :editor
          role :viewer
        end
      end
    end

    test "rejects role extension cycle" do
      expected_msg =
        normalize_newlines("""
        cyclic role extension in Hologram.Entity.ValidatorTest.InlineEntityFixture63 - a role can't extend itself, directly or transitively:
          * :editor -> :viewer -> :owner -> :editor\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture63 do
          use Hologram.Entity

          role :editor, extends: :viewer
          role :owner, extends: :editor
          role :viewer, extends: :owner
        end
      end
    end

    test "rejects self-extending role" do
      expected_msg =
        normalize_newlines("""
        cyclic role extension in Hologram.Entity.ValidatorTest.InlineEntityFixture64 - a role can't extend itself, directly or transitively:
          * :owner -> :owner\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture64 do
          use Hologram.Entity

          role :owner, extends: :owner
        end
      end
    end

    test "names the policy a role naming an extends target twice was declared in" do
      defmodule RepeatedExtendsPolicy do
        use Hologram.Policy

        role :editor
        role :owner, extends: [:editor, :editor]
      end

      expected_msg =
        "repeated role :editor in the extends option of role :owner in Hologram.Entity.ValidatorTest.RepeatedExtendsEntity, taken from Hologram.Entity.ValidatorTest.RepeatedExtendsPolicy - name each role once"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule RepeatedExtendsEntity do
          use Hologram.Entity

          policy RepeatedExtendsPolicy
        end
      end
    end

    test "names the policy a role extending an undeclared role was declared in" do
      defmodule TakenExtendsPolicy do
        use Hologram.Policy

        role :owner, extends: :editor
      end

      expected_msg =
        "unknown role :editor in the extends option of role :owner in Hologram.Entity.ValidatorTest.TakenExtendsEntity, taken from Hologram.Entity.ValidatorTest.TakenExtendsPolicy - declared roles are: :owner, :viewer"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule TakenExtendsEntity do
          use Hologram.Entity

          policy TakenExtendsPolicy

          role :viewer
        end
      end
    end

    test "annotates every hop of a cycle no single policy declares" do
      defmodule CycleEditorPolicy do
        use Hologram.Policy

        role :editor, extends: :owner
      end

      defmodule CycleOwnerPolicy do
        use Hologram.Policy

        role :owner, extends: :editor
      end

      expected_msg =
        normalize_newlines("""
        cyclic role extension in Hologram.Entity.ValidatorTest.TwoPolicyCycleEntity - a role can't extend itself, directly or transitively:
          * :editor (from Hologram.Entity.ValidatorTest.CycleEditorPolicy) -> :owner (from Hologram.Entity.ValidatorTest.CycleOwnerPolicy) -> :editor\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule TwoPolicyCycleEntity do
          use Hologram.Entity

          policy CycleEditorPolicy
          policy CycleOwnerPolicy
        end
      end
    end

    test "leaves a hop the entity type declared itself unannotated" do
      defmodule MixedCyclePolicy do
        use Hologram.Policy

        role :editor, extends: :owner
      end

      expected_msg =
        normalize_newlines("""
        cyclic role extension in Hologram.Entity.ValidatorTest.MixedCycleEntity - a role can't extend itself, directly or transitively:
          * :editor (from Hologram.Entity.ValidatorTest.MixedCyclePolicy) -> :owner -> :editor\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule MixedCycleEntity do
          use Hologram.Entity

          policy MixedCyclePolicy

          role :owner, extends: :editor
        end
      end
    end
  end

  describe "validate_uniques!/1" do
    test "accepts keys over attributes and to-one relationships, declared above their fields" do
      defmodule InlineEntityFixture175 do
        use Hologram.Entity

        unique [workspace, slug]
        unique [workspace, position]

        attribute :position, :integer
        attribute :slug, :string

        relationship :workspace, Hologram.Test.Fixtures.Entity.Module1, optional: true
      end

      assert InlineEntityFixture175.__uniques__() == [
               {[:workspace, :position], []},
               {[:workspace, :slug], []}
             ]
    end

    test "accepts a key naming a server-only attribute" do
      defmodule InlineEntityFixture188 do
        use Hologram.Entity

        attribute :external_id, :string, server_only: true
        attribute :source, :string

        unique [source, external_id]
      end

      assert InlineEntityFixture188.__uniques__() == [{[:source, :external_id], []}]
    end

    test "rejects a pinned improper list" do
      line = __ENV__.line + 12

      expected_msg =
        "#{location(line)}invalid unique [:slug | :title] in Hologram.Entity.ValidatorTest.InlineEntityFixture189 - a key is a list of attribute and to-one relationship names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture189 do
          use Hologram.Entity

          attribute :slug, :string
          attribute :title, :string

          unique ^[:slug | :title]
        end
      end
    end

    test "rejects a key naming a job's status, which the framework sets" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [kind, status] in Hologram.Entity.ValidatorTest.InlineEntityFixture190 - :status is managed by the framework"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture190 do
          use Hologram.Job

          attribute :kind, :string

          @impl Hologram.Job
          def run(_job), do: :ok

          unique [kind, status]
        end
      end
    end

    test "rejects a key naming a job's actor_id, which the framework sets" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [kind, actor_id] in Hologram.Entity.ValidatorTest.InlineEntityFixture192 - :actor_id is managed by the framework"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture192 do
          use Hologram.Job

          attribute :kind, :string

          @impl Hologram.Job
          def run(_job), do: :ok

          unique [kind, actor_id]
        end
      end
    end

    test "rejects a key naming a job's actor, which the framework sets" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [kind, actor] in Hologram.Entity.ValidatorTest.InlineEntityFixture143 - :actor is managed by the framework"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture143 do
          use Hologram.Job

          attribute :kind, :string

          @impl Hologram.Job
          def run(_job), do: :ok

          unique [kind, actor]
        end
      end
    end

    test "rejects a key naming a job's error, which the framework sets" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [kind, error] in Hologram.Entity.ValidatorTest.InlineEntityFixture193 - :error is managed by the framework"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture193 do
          use Hologram.Job

          attribute :kind, :string

          @impl Hologram.Job
          def run(_job), do: :ok

          unique [kind, error]
        end
      end
    end

    test "rejects a key repeating an earlier one" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [workspace, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture191 - unique [workspace, slug] already covers these fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture191 do
          use Hologram.Entity

          attribute :slug, :string

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1

          unique [workspace, slug]
          unique [workspace, slug]
        end
      end
    end

    test "rejects a pinned key that is not a list" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique :slug in Hologram.Entity.ValidatorTest.InlineEntityFixture176 - a key is a list of attribute and to-one relationship names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture176 do
          use Hologram.Entity

          attribute :slug, :string

          unique ^:slug
        end
      end
    end

    test "rejects a pinned key holding a name that is not an atom" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [slug, \"title\"] in Hologram.Entity.ValidatorTest.InlineEntityFixture177 - a key is a list of attribute and to-one relationship names"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture177 do
          use Hologram.Entity

          attribute :slug, :string

          unique ^[:slug, "title"]
        end
      end
    end

    test "rejects a key naming a field twice" do
      line = __ENV__.line + 12

      expected_msg =
        "#{location(line)}invalid unique [slug, title, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture178 - :slug is named more than once"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture178 do
          use Hologram.Entity

          attribute :slug, :string
          attribute :title, :string

          unique [slug, title, slug]
        end
      end
    end

    test "rejects a key of one field" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture179 - a single field is unique through its own option, unique: true on the attribute or the relationship"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture179 do
          use Hologram.Entity

          attribute :slug, :string

          unique [slug]
        end
      end
    end

    test "rejects an empty key" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [] in Hologram.Entity.ValidatorTest.InlineEntityFixture180 - a key names two or more fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture180 do
          use Hologram.Entity

          attribute :slug, :string

          unique []
        end
      end
    end

    test "accepts a key naming as many fields as an index holds" do
      defmodule InlineEntityFixture197 do
        use Hologram.Entity

        @fields ~w(f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20 f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32)a

        for name <- @fields do
          attribute name, :integer
        end

        unique ^@fields
      end

      assert [{fields, []}] = InlineEntityFixture197.__uniques__()
      assert length(fields) == 32
    end

    test "rejects a key naming more fields than an index holds" do
      fields =
        ~w(f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20 f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32 f33)a

      line = __ENV__.line + 15

      expected_msg =
        "#{location(line)}invalid unique [#{Enum.join(fields, ", ")}] in Hologram.Entity.ValidatorTest.InlineEntityFixture196 - a key names at most 32 fields, the most an index holds"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture196 do
          use Hologram.Entity

          @fields ~w(f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20 f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32 f33)a

          for name <- @fields do
            attribute name, :integer
          end

          unique ^@fields
        end
      end
    end

    test "rejects a key naming no field of the entity type" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [slug, title] in Hologram.Entity.ValidatorTest.InlineEntityFixture181 - :title is not an attribute or a to-one relationship of Hologram.Entity.ValidatorTest.InlineEntityFixture181"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture181 do
          use Hologram.Entity

          attribute :slug, :string

          unique [slug, title]
        end
      end
    end

    test "rejects a key naming a system attribute" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [slug, created_at] in Hologram.Entity.ValidatorTest.InlineEntityFixture182 - :created_at is managed by the framework"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture182 do
          use Hologram.Entity

          attribute :slug, :string

          unique [slug, created_at]
        end
      end
    end

    test "rejects a key naming a derived field" do
      line = __ENV__.line + 13

      expected_msg =
        "#{location(line)}invalid unique [slug, shout] in Hologram.Entity.ValidatorTest.InlineEntityFixture183 - :shout is a derived field, which has no column"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture183 do
          use Hologram.Entity

          attribute :slug, :string

          derived :shout, :string, fn slug -> slug end

          unique [slug, shout]
        end
      end
    end

    test "rejects a key naming a to-many relationship" do
      line = __ENV__.line + 13

      expected_msg =
        "#{location(line)}invalid unique [slug, members] in Hologram.Entity.ValidatorTest.InlineEntityFixture184 - :members is a to-many relationship, which holds no reference a row could repeat"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture184 do
          use Hologram.Entity

          attribute :slug, :string

          relationship :members, [Hologram.Test.Fixtures.Entity.Module1]

          unique [slug, members]
        end
      end
    end

    test "rejects a key naming an inverse relationship" do
      line = __ENV__.line + 13

      expected_msg =
        "#{location(line)}invalid unique [slug, topic] in Hologram.Entity.ValidatorTest.InlineEntityFixture185 - :topic is an inverse relationship, which stores nothing of its own"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture185 do
          use Hologram.Entity

          attribute :slug, :string

          relationship :topic, Hologram.Test.Fixtures.Entity.Module27, inverse: channel

          unique [slug, topic]
        end
      end
    end

    test "rejects a key naming a reference field" do
      line = __ENV__.line + 13

      expected_msg =
        "#{location(line)}invalid unique [workspace_id, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture186 - :workspace_id is the reference field of relationship :workspace - name the relationship, workspace"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture186 do
          use Hologram.Entity

          attribute :slug, :string

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1

          unique [workspace_id, slug]
        end
      end
    end

    test "rejects a key repeating the fields of an earlier one in another order" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [slug, workspace] in Hologram.Entity.ValidatorTest.InlineEntityFixture187 - unique [workspace, slug] already covers these fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture187 do
          use Hologram.Entity

          attribute :slug, :string

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1

          unique [workspace, slug]
          unique [slug, workspace]
        end
      end
    end

    test "rejects a key whose string declares a default over its share of the index entry" do
      line = __ENV__.line + 12

      expected_msg =
        "#{location(line)}invalid unique [big, count] in Hologram.Entity.ValidatorTest.InlineEntityFixture194 - the default value of :big holds 2674 bytes, and the key's index leaves it at most 2673"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture194 do
          use Hologram.Entity

          attribute :big, :string, default: String.duplicate("a", 2674)
          attribute :count, :integer

          unique [big, count]
        end
      end
    end

    test "accepts a key whose string declares a default holding exactly its share" do
      defmodule InlineEntityFixture195 do
        use Hologram.Entity

        attribute :big, :string, default: String.duplicate("a", 2673)
        attribute :count, :integer

        unique [big, count]
      end

      assert InlineEntityFixture195.__uniques__() == [{[:big, :count], []}]
    end

    test "rejects a pinned key whose condition names a field outside it" do
      line = __ENV__.line + 12

      expected_msg =
        "#{location(line)}invalid unique [workspace, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture216 - its condition names :title, which is not a field of the key - a key's condition takes only != nil checks on the key's own fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture216 do
          use Hologram.Entity

          attribute :slug, :string
          attribute :title, :string

          unique ^[:workspace, :slug], when: title != nil

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1
        end
      end
    end

    test "rejects a condition naming a to-one by its reference field when an element is pinned" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [workspace, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture217 - its condition names :workspace_id, which is not a field of the key - a key's condition takes only != nil checks on the key's own fields - a condition names a to-one as the key does: write workspace != nil"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture217 do
          use Hologram.Entity

          attribute :slug, :string

          unique [^:workspace, slug], when: workspace_id != nil

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1
        end
      end
    end

    test "accepts a pinned key whose condition names its own fields" do
      defmodule InlineEntityFixture218 do
        use Hologram.Entity

        @key [:workspace, :slug]

        attribute :slug, :string, optional: true

        unique ^@key, when: slug != nil

        relationship :workspace, Hologram.Test.Fixtures.Entity.Module1
      end

      assert InlineEntityFixture218.__uniques__() == [
               {[:workspace, :slug], [when: [slug: {:!=, nil}]]}
             ]
    end

    # A condition's name is always one of the key's fields, so the field check refuses it first.
    test "rejects a key with a condition naming no field of the entity type as a field of the key" do
      line = __ENV__.line + 11

      expected_msg =
        "#{location(line)}invalid unique [slug, title] in Hologram.Entity.ValidatorTest.InlineEntityFixture219 - :title is not an attribute or a to-one relationship of Hologram.Entity.ValidatorTest.InlineEntityFixture219"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture219 do
          use Hologram.Entity

          attribute :slug, :string

          unique [slug, title], when: title != nil
        end
      end
    end

    test "rejects a key repeating an earlier one's fields with another condition" do
      line = __ENV__.line + 14

      expected_msg =
        "#{location(line)}invalid unique [workspace, slug] in Hologram.Entity.ValidatorTest.InlineEntityFixture220 - unique [workspace, slug] already covers these fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture220 do
          use Hologram.Entity

          attribute :slug, :string, optional: true

          relationship :workspace, Hologram.Test.Fixtures.Entity.Module1

          unique [workspace, slug]
          unique [workspace, slug], when: slug != nil
        end
      end
    end
  end

  describe "validate_use_opts!/2" do
    test "rejects an entity type module name that isn't an Elixir alias" do
      expected_msg =
        "invalid entity type module name :validator_test_voucher - Hologram finds entity types by their Elixir module names, so give it a name like MyApp.Voucher"

      code = """
      defmodule :validator_test_voucher do
        use Hologram.Entity

        attribute :code, :string, optional: true, server_only: true
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "rejects a job type module name that isn't an Elixir alias" do
      expected_msg =
        "invalid entity type module name :validator_test_job - Hologram finds entity types by their Elixir module names, so give it a name like MyApp.Voucher"

      code = """
      defmodule :validator_test_job do
        use Hologram.Job

        @impl Hologram.Job
        def run(_job), do: :ok
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "rejects an entity type module name whose table name would hold __" do
      expected_msg =
        ~s(invalid entity type module name Hologram.Entity.ValidatorTest.Blog_Post - its segment "blog__post" in the derived table name can't start or end with _ or hold __, so drop the underscores from the module name)

      code = """
      defmodule Hologram.Entity.ValidatorTest.Blog_Post do
        use Hologram.Entity
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "rejects an entity type module name with the offending segment before the last one" do
      expected_msg =
        ~s(invalid entity type module name Hologram.Entity.ValidatorTest.Blog_Ctx.Post - its segment "blog__ctx" in the derived table name can't start or end with _ or hold __, so drop the underscores from the module name)

      code = """
      defmodule Hologram.Entity.ValidatorTest.Blog_Ctx.Post do
        use Hologram.Entity
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "rejects an entity type module name whose table name segment would end with _" do
      expected_msg =
        ~s(invalid entity type module name Hologram.Entity.ValidatorTest.BlogPost_ - its segment "blog_post_" in the derived table name can't start or end with _ or hold __, so drop the underscores from the module name)

      code = """
      defmodule Hologram.Entity.ValidatorTest.BlogPost_ do
        use Hologram.Entity
      end
      """

      assert_error Hologram.CompileError, expected_msg, fn -> Code.eval_string(code) end
    end

    test "accepts the user option" do
      defmodule InlineEntityFixture78 do
        use Hologram.Entity, user: true
      end

      assert InlineEntityFixture78.__is_hologram_user_entity__()
    end

    test "rejects options that are not a keyword list" do
      expected_msg =
        "invalid options [1, 2] for use Hologram.Entity in Hologram.Entity.ValidatorTest.InlineEntityFixture79 - options must be a keyword list"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture79 do
          use Hologram.Entity, [1, 2]
        end
      end
    end

    test "rejects unknown option" do
      expected_msg =
        "unknown option :usr for use Hologram.Entity in Hologram.Entity.ValidatorTest.InlineEntityFixture80 - valid options are: :sync_mode, :user"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture80 do
          use Hologram.Entity, usr: true
        end
      end
    end

    test "accepts the lazy sync mode" do
      defmodule InlineEntityFixture204 do
        use Hologram.Entity, sync_mode: :lazy
      end

      assert InlineEntityFixture204.__is_hologram_lazy_entity__()
    end

    test "accepts the eager sync mode" do
      defmodule InlineEntityFixture205 do
        use Hologram.Entity, sync_mode: :eager
      end

      refute function_exported?(InlineEntityFixture205, :__is_hologram_lazy_entity__, 0)
    end

    test "accepts a lazy user entity type" do
      defmodule InlineEntityFixture206 do
        use Hologram.Entity, sync_mode: :lazy, user: true
      end

      assert InlineEntityFixture206.__is_hologram_lazy_entity__()
      assert InlineEntityFixture206.__is_hologram_user_entity__()
    end

    test "rejects sync mode other than :eager or :lazy" do
      expected_msg =
        "invalid sync_mode option :partial for use Hologram.Entity in Hologram.Entity.ValidatorTest.InlineEntityFixture207 - the sync_mode option must be :eager or :lazy"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture207 do
          use Hologram.Entity, sync_mode: :partial
        end
      end
    end

    test "rejects user option other than true" do
      expected_msg =
        "invalid user option false for use Hologram.Entity in Hologram.Entity.ValidatorTest.InlineEntityFixture81 - the user option must be true"

      assert_error Hologram.CompileError, expected_msg, fn ->
        defmodule InlineEntityFixture81 do
          use Hologram.Entity, user: false
        end
      end
    end
  end

  describe "value_errors/4" do
    test "gives no errors for a value that holds" do
      assert value_errors(:code, "ab", :string, max_length: 2) == []
    end

    test "reports a wrong type alone" do
      assert value_errors(:code, 1, :string, max_length: 2) == [{:code, {:type, :string}}]
    end

    test "reports a broken constraint" do
      assert value_errors(:code, "abc", :string, max_length: 2) == [{:code, {:max_length, 2}}]
    end

    test "reports empty text in a string setting no length rule" do
      assert value_errors(:code, "", :string, []) == [{:code, {:min_length, 1}}]
    end

    test "accepts empty text in a string setting min_length: 0" do
      assert value_errors(:code, "", :string, min_length: 0) == []
    end

    test "reports a value outside an enum" do
      assert value_errors(:state, :nope, :enum, values: [:a]) == [{:state, {:values, [:a]}}]
    end

    test "gives no errors for a value of the enum" do
      assert value_errors(:state, :a, :enum, values: [:a]) == []
    end
  end

  describe "violation_description/3" do
    test "describes an attribute violation naming the expectation and the received value" do
      assert violation_description(Module10, %{count: 0}, {:count, {:min, 1}}) ==
               "  * attribute :count must be at least 1, got: 0"
    end

    test "describes a reference violation with reference wording" do
      assert violation_description(Module3, %{}, {:c_id, :required}) ==
               "  * reference :c_id is required"
    end

    test "describes a violation on a field the data does not hold without a received value" do
      assert violation_description(Module10, %{}, {:count, {:min, 1}}) ==
               "  * attribute :count must be at least 1"
    end
  end
end
