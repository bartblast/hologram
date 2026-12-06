defmodule Hologram.Migration.Value.CheckTest.ShiftedDayCalendar do
  @moduledoc false

  # Calendar.ISO with its day starting at another hour: dates and datetimes don't convert to ISO,
  # but times compare with ISO's by their day fraction.
  @spec day_rollover_relative_to_midnight_utc :: {pos_integer, pos_integer}
  def day_rollover_relative_to_midnight_utc, do: {1, 2}

  defdelegate naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond),
    to: Calendar.ISO

  defdelegate time_to_day_fraction(hour, minute, second, microsecond), to: Calendar.ISO
  defdelegate valid_date?(year, month, day), to: Calendar.ISO
  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.OtherCalendar do
  @moduledoc false

  # Calendar.ISO under another name: a bound in a calendar that isn't ISO but compares dates and
  # datetimes with it. It has no time_to_day_fraction/4, so it can't compare times.
  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  defdelegate naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond),
    to: Calendar.ISO

  defdelegate valid_date?(year, month, day), to: Calendar.ISO
  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.RaisingCalendar do
  @moduledoc false

  # A calendar a pinned value can name whose valid_date?/3 raises.
  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  defdelegate naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond),
    to: Calendar.ISO

  @spec valid_date?(integer, integer, integer) :: no_return
  def valid_date?(_year, _month, _day), do: raise("calendar blew up")

  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.ThrowingCalendar do
  @moduledoc false

  # A calendar a pinned value can name whose valid_date?/3 throws.
  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  defdelegate naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond),
    to: Calendar.ISO

  @spec valid_date?(integer, integer, integer) :: no_return
  def valid_date?(_year, _month, _day), do: throw(:calendar_threw)

  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.IsoDaysRaisingCalendar do
  @moduledoc false

  # A calendar a bound can name whose naive_datetime_to_iso_days/7, which a comparison runs, raises.
  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  @spec naive_datetime_to_iso_days(integer, integer, integer, integer, integer, integer, tuple) ::
          no_return
  def naive_datetime_to_iso_days(_year, _month, _day, _hour, _minute, _second, _microsecond),
    do: raise("calendar blew up")

  defdelegate valid_date?(year, month, day), to: Calendar.ISO
  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.IsoDaysThrowingCalendar do
  @moduledoc false

  # A calendar a bound can name whose naive_datetime_to_iso_days/7, which a comparison runs, throws.
  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  @spec naive_datetime_to_iso_days(integer, integer, integer, integer, integer, integer, tuple) ::
          no_return
  def naive_datetime_to_iso_days(_year, _month, _day, _hour, _minute, _second, _microsecond),
    do: throw(:calendar_threw)

  defdelegate valid_date?(year, month, day), to: Calendar.ISO
  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest.UnprintableThrowingCalendar do
  @moduledoc false

  # A calendar a bound can name whose valid_date?/3 throws, and which throws while its date is printed.
  @spec date_to_string(integer, integer, integer) :: no_return
  def date_to_string(_year, _month, _day), do: throw(:calendar_threw)

  defdelegate day_rollover_relative_to_midnight_utc, to: Calendar.ISO

  defdelegate naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond),
    to: Calendar.ISO

  @spec valid_date?(integer, integer, integer) :: no_return
  def valid_date?(_year, _month, _day), do: throw(:calendar_threw)

  defdelegate valid_time?(hour, minute, second, microsecond), to: Calendar.ISO
end

defmodule Hologram.Migration.Value.CheckTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Value.Check

  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Test.Fixtures.Migration.Module2

  @id "02wLIRxqmq3AUo6vl2OW36"

  @uuid "018f0000-0000-7000-8000-000000000000"

  @model %{
    Model.empty()
    | entity_types: %{
        MyApp.Task => %{
          attributes: [
            {:code, :string, [optional: true]},
            {:rank, :integer, []},
            {:title, :string, []}
          ],
          relationships: [
            {:owner, MyApp.User, [optional: true]},
            {:reviewer, MyApp.User, []},
            {:tags, [MyApp.User], []}
          ],
          roles: [],
          uniques: []
        },
        MyApp.User => %{attributes: [], relationships: [], roles: [], uniques: []}
      },
      roles: [],
      user_entity_type: nil
  }

  defp add_attribute(type, opts) do
    %{op: :add_attribute, entity_type: MyApp.Task, name: :value, type: type, opts: opts, line: 7}
  end

  defp add_relationship(type, opts) do
    %{
      op: :add_relationship,
      entity_type: MyApp.Task,
      name: :link,
      type: type,
      opts: opts,
      line: 7
    }
  end

  defp update(kind, name, changes) do
    %{op: kind, entity_type: MyApp.Task, name: name, changes: changes, line: 7}
  end

  defp check(op), do: validate_ops!([op], @model)

  defp refusal(op) do
    error = assert_raise Hologram.CompileError, fn -> check(op) end

    error.message
  end

  describe "validate_ops!/2, ops with no backfill" do
    test "passes an op carrying none" do
      assert check(add_attribute(:string, optional: true)) == :ok
    end

    test "passes an op that carries no options" do
      op = %{op: :delete_attribute, entity_type: MyApp.Task, name: :code, line: 7}

      assert validate_ops!([op], @model) == :ok
    end
  end

  describe "validate_ops!/2, the default an op leaves" do
    defp with_attribute(attribute) do
      put_in(@model, [:entity_types, MyApp.Task, :attributes], [attribute])
    end

    defp default_refusal(ops, attribute) do
      error =
        assert_raise Hologram.CompileError, fn ->
          validate_ops!(ops, with_attribute(attribute))
        end

      error.message
    end

    test "refuses a type change keeping a default the new type can't hold" do
      attribute = {:status, :enum, [default: :todo, optional: true, values: [:done, :todo]]}
      op = update(:update_attribute, :status, type: :string)

      assert default_refusal([op], attribute) ==
               "the default of :status on MyApp.Task (line 7) holds :todo, which must be of " <>
                 "type :string - state a default: that fits in this op, or default: nil"
    end

    test "refuses a stated default its type can't hold" do
      attribute = {:title, :string, [optional: true]}
      op = update(:update_attribute, :title, default: :todo, optional: false)

      assert default_refusal([op], attribute) =~
               "the default of :title on MyApp.Task (line 7) holds :todo"
    end

    test "refuses a stated default breaking a declared rule" do
      attribute = {:title, :string, [max_length: 2, optional: true]}
      op = update(:update_attribute, :title, default: "long")

      assert default_refusal([op], attribute) =~ "must be at most 2 characters"
    end

    test "refuses a default on an added attribute that its type can't hold" do
      op = add_attribute(:string, default: 1, optional: true)

      assert refusal(op) =~ "the default of :value on MyApp.Task (line 7) holds 1"
    end

    test "refuses a default whose calendar throws while printing it" do
      value = %{~U[2026-01-01 00:00:00Z] | year: 10_000, calendar: Module2}

      assert refusal(add_attribute(:datetime, default: value, optional: true)) =~
               "the default of :value on MyApp.Task (line 7) holds %{"
    end

    test "refuses an enum default that no op of the file adds" do
      attribute = {:status, :enum, [optional: true, values: [:done, :todo]]}
      op = update(:update_attribute, :status, default: :archived)

      assert default_refusal([op], attribute) =~ "must be one of [:done, :todo]"
    end

    test "refuses a default the database can't store" do
      attribute = {:title, :string, [optional: true]}
      op = update(:update_attribute, :title, default: "a\0b", optional: false)

      assert default_refusal([op], attribute) =~ "the database can't store as a :string"
    end

    test "refuses a default naming a calendar that doesn't exist, without crashing" do
      attribute = {:day, :date, [optional: true]}
      default = %{~D[2026-01-01] | calendar: MyApp.MissingCalendar}
      op = update(:update_attribute, :day, default: default)

      assert default_refusal([op], attribute) =~ "the default of :day"
    end

    test "still applies the rules a type can take beside one it can't" do
      attribute = {:code, :string, [max_length: 2, optional: true]}
      op = update(:update_attribute, :code, type: :integer, default: 99, max: 10)

      assert default_refusal([op], attribute) =~ "must be at most 10"
    end

    test "refuses a default too long for the attribute's unique index" do
      attribute = {:code, :string, [optional: true, unique: true]}
      op = update(:update_attribute, :code, default: String.duplicate("a", 3000))

      assert default_refusal([op], attribute) =~ "(the most its unique index can carry)"
    end

    test "passes a datetime default in another calendar, stored as UTC ISO" do
      attribute = {:at, :datetime, [optional: true]}
      default = %{~U[2026-01-01 00:00:00Z] | calendar: Value.CheckTest.OtherCalendar}
      op = update(:update_attribute, :at, default: default)

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end

    test "passes a constant datetime backfill in another calendar, stored as UTC ISO" do
      attribute = {:at, :datetime, [optional: true]}
      value = %{~U[2026-01-01 00:00:00Z] | calendar: Value.CheckTest.OtherCalendar}
      op = update(:update_attribute, :at, optional: false, backfill: value)

      assert validate_ops!([op], with_attribute(attribute)) == :ok

      assert Value.normalize_constant(value, :datetime) ==
               Value.normalize_constant(~U[2026-01-01 00:00:00Z], :datetime)
    end

    test "refuses a constant datetime backfill whose calendar fails, naming the op" do
      attribute = {:at, :datetime, [optional: true]}

      for calendar <- [Value.CheckTest.RaisingCalendar, Value.CheckTest.ThrowingCalendar] do
        value = %{~U[2026-01-01 00:00:00Z] | calendar: calendar}
        op = update(:update_attribute, :at, optional: false, backfill: value)

        error =
          assert_raise Hologram.CompileError, fn ->
            validate_ops!([op], with_attribute(attribute))
          end

        assert error.message =~ "the backfill of :at on MyApp.Task (line 7)"
      end
    end

    test "passes a type change restating the default" do
      attribute = {:status, :enum, [default: :todo, optional: true, values: [:done, :todo]]}
      op = update(:update_attribute, :status, type: :string, default: "todo")

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end

    test "passes a type change clearing the default" do
      attribute = {:status, :enum, [default: :todo, optional: true, values: [:done, :todo]]}
      op = update(:update_attribute, :status, type: :string, default: nil)

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end

    test "passes an integer default kept on an attribute turning float" do
      attribute = {:ratio, :integer, [default: 1, optional: true]}
      op = update(:update_attribute, :ratio, type: :float)

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end

    test "passes an enum default a later op of the file adds" do
      attribute = {:status, :enum, [optional: true, values: [:done, :todo]]}

      ops = [
        update(:update_attribute, :status, default: :archived),
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :archived,
          opts: [after: :todo],
          line: 8
        }
      ]

      assert validate_ops!(ops, with_attribute(attribute)) == :ok
    end

    test "leaves a rule the new type can't take to the declaration" do
      attribute = {:code, :string, [default: "a", max_length: 2, optional: true]}
      op = update(:update_attribute, :code, type: :integer, default: 1)

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end

    test "doesn't judge an op stating neither a type nor a default" do
      attribute = {:title, :string, [default: :todo, optional: true]}
      op = update(:update_attribute, :title, optional: false)

      assert validate_ops!([op], with_attribute(attribute)) == :ok
    end
  end

  describe "validate_ops!/2, where a backfill may be written" do
    test "takes one on a change turning an optional attribute required" do
      assert check(update(:update_attribute, :code, optional: false, backfill: "x")) == :ok
    end

    test "takes one on a change turning an optional relationship required" do
      assert check(update(:update_relationship, :owner, optional: false, backfill: @id)) == :ok
    end

    test "refuses one beside a type change" do
      op = update(:update_attribute, :code, type: :integer, optional: false, backfill: 1)

      assert refusal(op) =~ "sits beside a type change - change the type in an op of its own"
    end

    test "takes one beside a type the member already has" do
      assert check(
               update(:update_attribute, :code, type: :string, optional: false, backfill: "x")
             ) ==
               :ok

      op =
        update(:update_relationship, :owner, type: MyApp.User, optional: false, backfill: @id)

      assert check(op) == :ok
    end

    test "refuses one on a change that doesn't turn the member required" do
      assert refusal(update(:update_attribute, :code, max_length: 3, backfill: "x")) =~
               "add optional: false to the op"
    end

    test "refuses one on a change keeping the member optional" do
      assert refusal(update(:update_attribute, :code, optional: true, backfill: "x")) =~
               "add optional: false to the op"
    end

    test "refuses one when a repeated option leaves the member optional" do
      op = update(:update_attribute, :code, optional: true, optional: false, backfill: "x")

      assert refusal(op) =~ "add optional: false to the op"
    end

    test "refuses one on an attribute already required" do
      assert refusal(update(:update_attribute, :title, optional: false, backfill: "x")) ==
               "the backfill of :title on MyApp.Task (line 7) fills a member that is already " <>
                 "required, so no row holds nil"
    end

    test "refuses one on a relationship already required" do
      assert refusal(update(:update_relationship, :reviewer, optional: false, backfill: @uuid)) =~
               "already required"
    end

    test "refuses nil on a change" do
      assert refusal(update(:update_attribute, :code, optional: false, backfill: nil)) =~
               "is nil - a backfill is the value rows receive"
    end

    test "refuses nil on an added relationship" do
      assert refusal(add_relationship(MyApp.User, optional: true, backfill: nil)) =~ "is nil"
    end

    test "refuses a constant on a to-many" do
      assert refusal(add_relationship([MyApp.User], backfill: @uuid)) =~
               "fills a to-many relationship"
    end

    test "refuses a computed one on a to-many" do
      value = %Value{term: {:name, [:owner_id]}}

      assert refusal(add_relationship([MyApp.User], backfill: value)) =~
               "fills a to-many relationship"
    end
  end

  describe "validate_ops!/2, a computed backfill" do
    test "resolves against the model before the op" do
      value = %Value{term: {:name, [:title]}}

      assert check(add_attribute(:string, backfill: value)) == :ok
    end

    test "refuses a name the model lacks" do
      value = %Value{term: {:name, [:nope]}}

      assert refusal(add_attribute(:string, backfill: value)) =~ "reads :nope"
    end

    test "refuses a name only the op itself adds" do
      value = %Value{term: {:name, [:value]}}

      assert refusal(add_attribute(:string, backfill: value)) =~ "reads :value"
    end

    test "refuses a result of another type" do
      value = %Value{term: {:name, [:rank]}}

      assert refusal(add_attribute(:string, backfill: value)) =~
               "gives a value of type :integer where a value of type :string goes"
    end
  end

  describe "validate_ops!/2, a create backfill" do
    @create_model put_in(@model.entity_types[MyApp.Address], %{
                    attributes: [
                      {:city, :string, [default: "none"]},
                      {:label, :string, [optional: true]},
                      {:listed, :boolean, [default: false]},
                      {:street, :string, []}
                    ],
                    relationships: [
                      {:keeper, MyApp.User, []},
                      {:tasks, [MyApp.Task], []}
                    ],
                    roles: [],
                    uniques: []
                  })

    @prefix "the backfill of :link on MyApp.Task (line 7) "

    @required_pairs [street: {:name, [:title]}, keeper_id: {:name, [:reviewer_id]}]

    defp create(pairs), do: %Value{term: {:create, pairs}}

    defp create_op(pairs, opts \\ []) do
      add_relationship(MyApp.Address, Keyword.put(opts, :backfill, create(pairs)))
    end

    defp create_refusal(op, model \\ @create_model) do
      error = assert_raise Hologram.CompileError, fn -> validate_ops!([op], model) end

      error.message
    end

    test "takes one giving every required member with no default" do
      assert validate_ops!([create_op(@required_pairs)], @create_model) == :ok
    end

    test "takes one on an optional to-one" do
      op = create_op(@required_pairs, optional: true)

      assert validate_ops!([op], @create_model) == :ok
    end

    test "takes optional members and ones with a default" do
      pairs = [{:label, {:name, [:code]}}, {:city, {:value, "Oslo"}} | @required_pairs]

      assert validate_ops!([create_op(pairs)], @create_model) == :ok
    end

    test "takes one on a to-one turning required" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Task].relationships,
          &[{:address, MyApp.Address, [optional: true]} | &1]
        )

      op =
        update(:update_relationship, :address, optional: false, backfill: create(@required_pairs))

      assert validate_ops!([op], model) == :ok
    end

    test "takes a target an op above creates" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 5},
        %{
          op: :add_attribute,
          entity_type: MyApp.Place,
          name: :name,
          type: :string,
          opts: [],
          line: 6
        },
        add_relationship(MyApp.Place, backfill: create(name: {:name, [:title]}))
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "refuses one on an attribute" do
      assert create_refusal(add_attribute(:string, backfill: create(street: {:name, [:title]}))) ==
               "the backfill of :value on MyApp.Task (line 7) creates rows to point at, and an " <>
                 "attribute holds no reference - add a to-one"
    end

    test "refuses one on a to-many" do
      op = add_relationship([MyApp.Address], backfill: create(@required_pairs))

      assert create_refusal(op) =~ @prefix <> "fills a to-many relationship"
    end

    test "refuses one of the op's own type" do
      op = add_relationship(MyApp.Task, backfill: create(title: {:name, [:title]}))

      assert create_refusal(op) =~
               @prefix <> "creates rows of MyApp.Task from its own rows"
    end

    test "refuses a target a later op creates" do
      ops = [
        add_relationship(MyApp.Place, backfill: create(name: {:name, [:title]})),
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 8}
      ]

      error = assert_raise Hologram.CompileError, fn -> validate_ops!(ops, @model) end

      assert error.message =~
               @prefix <> "creates rows of MyApp.Place, which the data model doesn't hold"
    end

    test "refuses an unknown key, naming the target's members" do
      assert create_refusal(create_op([{:nope, {:value, 1}} | @required_pairs])) ==
               @prefix <>
                 "gives nope: in its create, which MyApp.Address can't be given at this op - " <>
                 "it takes: city, keeper, keeper_id, label, listed, street"
    end

    test "leaves the keys naming more than one thing out of the members it names" do
      for {list_key, member, names} <- [
            {:attributes, {:keeper_id, :string, []}, "city, keeper, label, listed, street"},
            {:relationships, {:keeper_id, MyApp.User, []},
             "city, keeper, keeper_id_id, label, listed, street"},
            {:attributes, {:keeper, :string, []}, "city, label, listed, street"}
          ] do
        model = update_in(@create_model.entity_types[MyApp.Address][list_key], &[member | &1])

        op = create_op(nope: {:value, 1})

        assert create_refusal(op, model) ==
                 @prefix <>
                   "gives nope: in its create, which MyApp.Address can't be given at this op - " <>
                   "it takes: #{names}"
      end
    end

    test "quotes the keys that need it" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Address].relationships,
          &[{:"co-keeper", MyApp.User, []}, {:"old-tasks", [MyApp.Task], []} | &1]
        )

      given_twice = [
        {:"co-keeper", {:name, [:reviewer]}},
        {:"co-keeper_id", {:name, [:reviewer_id]}} | @required_pairs
      ]

      assert create_refusal(create_op(given_twice), model) =~
               ~s'gives "co-keeper": and "co-keeper_id": in its create, which are one to-one'

      assert create_refusal(create_op(@required_pairs), model) =~
               ~s'creates rows of MyApp.Address without "co-keeper": -'

      assert create_refusal(create_op("old-tasks": {:value, 1}), model) =~
               ~s'gives "old-tasks": in its create, a to-many'

      assert create_refusal(create_op("no-such": {:value, 1}), model) =~
               ~s'gives "no-such": in its create, which MyApp.Address can\'t be given'

      ambiguous_model =
        update_in(
          model.entity_types[MyApp.Address].attributes,
          &[{:"co-keeper", :string, []} | &1]
        )

      assert create_refusal(create_op("co-keeper": {:value, 1}), ambiguous_model) =~
               ~s'gives "co-keeper": in its create, which is both a relationship and a field'
    end

    test "takes a required to-one by its own name" do
      pairs = [street: {:name, [:title]}, keeper: {:name, [:reviewer]}]

      assert validate_ops!([create_op(pairs)], @create_model) == :ok
    end

    test "refuses a to-one given by both its keys" do
      pairs = [{:keeper, {:name, [:reviewer]}} | @required_pairs]

      for pairs <- [pairs, Enum.reverse(pairs)] do
        assert create_refusal(create_op(pairs)) ==
                 @prefix <>
                   "gives keeper: and keeper_id: in its create, which are one to-one of " <>
                   "MyApp.Address - give one of them"
      end
    end

    test "refuses a system attribute" do
      assert create_refusal(create_op([{:id, {:name, [:id]}} | @required_pairs])) =~
               "gives id: in its create, which MyApp.Address can't be given"
    end

    test "refuses a to-many key" do
      assert create_refusal(create_op([{:tasks, {:name, [:id]}} | @required_pairs])) =~
               @prefix <> "gives tasks: in its create, a to-many of MyApp.Address"
    end

    test "refuses a to-many's name with _id as an unknown key" do
      assert create_refusal(create_op([{:tasks_id, {:name, [:id]}} | @required_pairs])) =~
               @prefix <> "gives tasks_id: in its create, which MyApp.Address can't be given"
    end

    test "refuses a key that is both a field and a relationship" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Address].attributes,
          &[{:keeper, :string, [optional: true]} | &1]
        )

      pairs = [street: {:name, [:title]}, keeper: {:name, [:reviewer]}]

      assert create_refusal(create_op(pairs), model) =~
               "gives keeper: in its create, which is both a relationship and a field"
    end

    test "refuses the reference of a to-one sharing its name with a field" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Address].attributes,
          &[{:keeper, :string, [optional: true]} | &1]
        )

      assert create_refusal(create_op(@required_pairs), model) ==
               @prefix <>
                 "gives keeper_id: in its create, the reference of keeper, which is both a " <>
                 "relationship and a field of MyApp.Address at this op - rename one of them in " <>
                 "an op above the backfill"
    end

    test "refuses a key that is both a to-one's reference and something else" do
      for {list_key, member} <- [
            {:attributes, {:keeper_id, :string, [optional: true]}},
            {:relationships, {:keeper_id, MyApp.User, [optional: true]}},
            {:relationships, {:keeper_id, [MyApp.User], []}}
          ] do
        model = update_in(@create_model.entity_types[MyApp.Address][list_key], &[member | &1])

        assert create_refusal(create_op(@required_pairs), model) =~
                 "gives keeper_id: in its create, which is both a relationship and a field"
      end
    end

    test "refuses to leave out required members with no default" do
      assert create_refusal(create_op(label: {:name, [:code]})) ==
               @prefix <>
                 "creates rows of MyApp.Address without keeper:, street: - give every required " <>
                 "to-one, and every required field that declares no default"
    end

    test "refuses to leave out a required to-one whose op states a default" do
      model =
        put_in(@create_model.entity_types[MyApp.Address].relationships, [
          {:keeper, MyApp.User, [default: @id]}
        ])

      assert create_refusal(create_op(street: {:name, [:title]}), model) =~
               @prefix <> "creates rows of MyApp.Address without keeper: -"
    end

    test "refuses a value of another type than its member's" do
      pairs = Keyword.put(@required_pairs, :street, {:name, [:rank]})

      assert create_refusal(create_op(pairs)) =~
               "(line 7), in street: of its create, gives a value of type :integer"
    end

    test "refuses a rule the type of a given member can't take" do
      model =
        put_in(@create_model.entity_types[MyApp.Address].attributes, [
          {:street, :string, [max: 3]}
        ])

      assert create_refusal(create_op(@required_pairs), model) ==
               @prefix <>
                 "fills the attribute :street of the created rows, declaring max: 3, which a " <>
                 ":string attribute can't take"
    end

    test "refuses a rule the type of a defaulted member can't take" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Address].attributes,
          &[{:floor, :integer, [default: 1, max_length: 3]} | &1]
        )

      assert create_refusal(create_op(@required_pairs), model) =~
               "fills the attribute :floor of the created rows, declaring max_length: 3"
    end

    test "leaves the rules of a member it writes nothing to alone" do
      model =
        update_in(
          @create_model.entity_types[MyApp.Address].attributes,
          &[{:floor, :integer, [max_length: 3, optional: true]} | &1]
        )

      assert validate_ops!([create_op(@required_pairs)], model) == :ok
    end
  end

  describe "validate_enum_uses!/2, the rows of a create backfill" do
    @create_rows %{
      op: :create_rows,
      entity_type: MyApp.Task,
      enum_uses: [{"address_kind", "fresh"}],
      line: 7,
      member: :link,
      nulls_only: false
    }

    test "refuses a value an earlier op adds to its type" do
      add = %{op: :add_enum_value, enum_type: "address_kind", value: "fresh"}

      assert_raise Hologram.CompileError,
                   ~r/backfill of :link on MyApp.Task \(line 7\) uses the enum value "fresh"/,
                   fn -> validate_enum_uses!([add, @create_rows], false) end
    end

    test "passes a value its type had" do
      add = %{op: :add_enum_value, enum_type: "address_kind", value: "other"}

      assert validate_enum_uses!([add, @create_rows], false) == :ok
    end
  end

  describe "validate_ops!/2, a constant on a relationship" do
    test "takes an id" do
      op = add_relationship(MyApp.User, optional: true, backfill: @id)

      assert check(op) == :ok
      assert [%{backfill: {:constant, @id}}] = Value.fills([op], @model)
    end

    test "refuses anything else" do
      assert refusal(add_relationship(MyApp.User, optional: true, backfill: "nope")) ==
               ~s|the backfill of :link on MyApp.Task (line 7) holds "nope", which isn't the | <>
                 "id of a MyApp.User"
    end

    test "refuses a uuid" do
      assert refusal(add_relationship(MyApp.User, optional: true, backfill: @uuid)) ==
               ~s|the backfill of :link on MyApp.Task (line 7) holds "#{@uuid}", which isn't | <>
                 "the id of a MyApp.User"
    end
  end

  # An applied migration can't be edited and every replay judges it again, so a value accepted
  # here must stay accepted. A failure means a change would refuse files that already passed.
  describe "validate_ops!/2, the boundaries applied files rely on" do
    for {label, type, opts, value} <- [
          {"min", :integer, [min: 2], 2},
          {"max", :integer, [max: 2], 2},
          {"float min", :float, [min: 1.5], 1.5},
          {"date max", :date, [max: ~D[2026-01-01]], ~D[2026-01-01]},
          {"in", :integer, [in: 1..2], 2},
          {"length in code points", :string, [length: 2], "e\u0301"},
          {"min_length in code points", :string, [min_length: 2], "e\u0301"},
          {"max_length", :string, [max_length: 2], "éé"},
          {"empty text with min_length: 0", :string, [min_length: 0], ""},
          {"whitespace-only text", :string, [], " "},
          {"format", :string, [format: ~r/^a/i], "Abc"},
          {"enum", :enum, [values: [:a, :b]], :b},
          {"the largest integer", :integer, [], 9_223_372_036_854_775_807},
          {"the smallest integer", :integer, [], -9_223_372_036_854_775_808},
          {"the earliest date", :date, [], ~D[-4713-11-24]},
          {"the earliest datetime", :datetime, [], ~U[-4713-11-24 00:00:00Z]},
          {"the latest datetime", :datetime, [], ~U[9999-12-31 23:59:59.999999Z]},
          {"a unique string", :string, [unique: true], String.duplicate("a", 2692)}
        ] do
      test "keeps accepting #{label}" do
        op =
          add_attribute(unquote(type), [
            {:backfill, unquote(Macro.escape(value))} | unquote(Macro.escape(opts))
          ])

        assert check(op) == :ok
      end
    end

    test "refuses empty text into a string setting no length rule" do
      assert refusal(add_attribute(:string, backfill: "")) ==
               ~s|the backfill of :value on MyApp.Task (line 7) holds "", which as a | <>
                 ":string must be at least 1 character - text needs at least 1 character " <>
                 "unless the attribute sets min_length: 0"
    end

    test "refuses an empty default for a string setting no length rule" do
      assert refusal(add_attribute(:string, default: "")) ==
               ~s|the default of :value on MyApp.Task (line 7) holds "", which as a :string | <>
                 "must be at least 1 character - text needs at least 1 character unless the " <>
                 "attribute sets min_length: 0 - state a default: that fits in this op, or default: nil"
    end

    test "keeps accepting an empty default with min_length: 0" do
      assert check(add_attribute(:string, default: "", min_length: 0)) == :ok
    end

    test "keeps accepting the latest date" do
      assert check(add_attribute(:date, backfill: Date.new!(5_874_897, 12, 31))) == :ok
    end

    test "keeps the share of a key two strings split" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 1335)),
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :other,
          type: :string,
          opts: [optional: true],
          line: 8
        },
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:other, :value], opts: [], line: 9}
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "keeps the share of a key a string splits with an integer" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 2673)),
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:rank, :value], opts: [], line: 8}
      ]

      assert validate_ops!(ops, @model) == :ok
    end
  end

  describe "validate_ops!/2, a constant against the declared rules" do
    for {label, type, opts, good, bad, expected} <- [
          {"min", :integer, [min: 2], 2, 1, "must be at least 2"},
          {"max", :integer, [max: 2], 2, 3, "must be at most 2"},
          {"in", :integer, [in: 1..2], 2, 3, "must be in 1..2"},
          {"length", :string, [length: 2], "ab", "a", "must be exactly 2 characters"},
          {"min_length", :string, [min_length: 2], "ab", "a", "must be at least 2 characters"},
          {"max_length", :string, [max_length: 2], "ab", "abc", "must be at most 2 characters"},
          {"enum values", :enum, [values: [:a]], :a, :b, "must be one of [:a]"},
          {"type", :integer, [], 1, "x", "must be of type :integer"}
        ] do
      test "takes a value within #{label}" do
        op =
          add_attribute(unquote(type), [{:backfill, unquote(good)} | unquote(Macro.escape(opts))])

        assert check(op) == :ok
      end

      test "refuses a value breaking #{label}" do
        op =
          add_attribute(unquote(type), [{:backfill, unquote(bad)} | unquote(Macro.escape(opts))])

        assert refusal(op) =~ unquote(expected)
      end
    end

    test "names the value, the attribute, the type and the rule" do
      assert refusal(add_attribute(:string, max_length: 2, backfill: "long")) ==
               ~s|the backfill of :value on MyApp.Task (line 7) holds "long", which as a | <>
                 ":string must be at most 2 characters"
    end

    for {label, type, opts, value} <- [
          {"a length rule on an integer", :integer, [max_length: 2], 1},
          {"a format on an integer", :integer, [format: ~r/a/], 1},
          {"a bound of the wrong type", :date, [min: 1], ~D[2026-01-01]},
          {"a bound on a string", :string, [min: 1], "a"},
          {"an in that is no range", :integer, [in: 5], 1},
          {"an in on a string", :string, [in: 1..2], "a"},
          {"a format that is no regex", :string, [format: "^a"], "a"},
          {"a stored format that doesn't compile", :string, [format: {:regex, "(", []}], "a"},
          {"a length that is no integer", :string, [max_length: "2"], "abcdef"},
          {"a negative length", :string, [min_length: -1], "a"},
          {"a stored format with a bad flag", :string, [format: {:regex, "a", [:nope]}], "a"},
          {"a stored format with a text flag", :string, [format: {:regex, "a", ["i"]}], "a"},
          {"a range with a step that is no integer", :integer,
           [in: %{__struct__: Range, first: 1, last: 5, step: "x"}], 1},
          {"a range of floats", :integer,
           [in: %{__struct__: Range, first: 1.0, last: 5.0, step: 1}], 1},
          {"a range with a zero step", :integer,
           [in: %{__struct__: Range, first: 1, last: 5, step: 0}], 1},
          {"a date bound in a calendar that doesn't exist", :date,
           [min: %{~D[2020-01-01] | calendar: Nope}], ~D[2026-01-01]},
          {"a date bound in a calendar that raises", :date,
           [
             min: %{~D[2020-01-01] | calendar: Hologram.Migration.Value.CheckTest.RaisingCalendar}
           ], ~D[2026-01-01]},
          {"a date bound in a calendar that throws", :date,
           [
             min: %{
               ~D[2020-01-01]
               | calendar: Hologram.Migration.Value.CheckTest.ThrowingCalendar
             }
           ], ~D[2026-01-01]},
          {"a date bound in a calendar that raises while it's compared", :date,
           [
             min: %{
               ~D[2020-01-01]
               | calendar: Hologram.Migration.Value.CheckTest.IsoDaysRaisingCalendar
             }
           ], ~D[2026-01-01]},
          {"a datetime bound in a calendar that throws while it's compared", :datetime,
           [
             min: %{
               ~U[2020-01-01 00:00:00Z]
               | calendar: Hologram.Migration.Value.CheckTest.IsoDaysThrowingCalendar
             }
           ], ~U[2026-01-01 00:00:00Z]},
          {"a time bound in a calendar that can't compare times", :time,
           [max: %{~T[10:00:00] | calendar: Hologram.Migration.Value.CheckTest.OtherCalendar}],
           ~T[09:00:00]}
        ] do
      test "refuses #{label} instead of crashing" do
        op =
          add_attribute(unquote(type), [
            {:backfill, unquote(Macro.escape(value))} | unquote(Macro.escape(opts))
          ])

        assert refusal(op) =~ "attribute can't take"
      end
    end

    test "reads a format the model stores as its pattern and flags" do
      model =
        put_in(
          @model.entity_types[MyApp.Task].attributes,
          [{:code, :string, [format: {:regex, "^a", [:caseless]}, optional: true]}]
        )

      good = update(:update_attribute, :code, optional: false, backfill: "Abc")
      bad = update(:update_attribute, :code, optional: false, backfill: "bcd")

      assert validate_ops!([good], model) == :ok

      error = assert_raise Hologram.CompileError, fn -> validate_ops!([bad], model) end

      assert error.message =~ "must match"
    end

    test "reads the rules as the op's own changes leave them" do
      op = update(:update_attribute, :code, optional: false, max_length: 1, backfill: "ab")

      assert refusal(op) =~ ~r/must be at most 1 character\b/
    end

    test "refuses a string past a unique index's byte bound" do
      op = add_attribute(:string, unique: true, backfill: String.duplicate("a", 2693))

      assert refusal(op) =~ "must hold at most 2692 bytes"
    end

    test "refuses a string past the bound of a unique index a later op adds" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 2693)),
        update(:update_attribute, :value, unique: true)
      ]

      error = assert_raise Hologram.CompileError, fn -> validate_ops!(ops, @model) end

      assert error.message =~ "must hold at most 2692 bytes"
    end

    test "follows a rename to the unique key a later op adds" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 2000)),
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :value, to: :renamed, line: 8},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:renamed, :title], opts: [], line: 9}
      ]

      error = assert_raise Hologram.CompileError, fn -> validate_ops!(ops, @model) end

      assert error.message =~ "must hold at most"
    end

    test "follows a rename of the entity type" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 2693)),
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 8},
        %{
          op: :update_attribute,
          entity_type: MyApp.Job,
          name: :value,
          changes: [unique: true],
          line: 9
        }
      ]

      assert_raise Hologram.CompileError, ~r/must hold at most 2692 bytes/, fn ->
        validate_ops!(ops, @model)
      end
    end

    test "has no file-end bound once a later op changes the member's type" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("0", 3000)),
        update(:update_attribute, :value, type: :integer),
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :value, to: :canonical, line: 9},
        update(:update_attribute, :canonical, type: :string, unique: true)
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "refuses a constant over an index after type changes that a chunk renders as no cast" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("0", 2693)),
        update(:update_attribute, :value, type: :integer),
        update(:update_attribute, :value, type: :string, unique: true)
      ]

      error = assert_raise Hologram.CompileError, fn -> validate_ops!(ops, @model) end

      assert error.message =~ "must hold at most 2692 bytes"
    end

    test "keeps the bound of a unique index the fill writes into when a later op retypes it" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true, unique: true]}
        ])

      ops = [
        update(:update_attribute, :code, optional: false, backfill: String.duplicate("0", 2693)),
        update(:update_attribute, :code, type: :integer)
      ]

      error = assert_raise Hologram.CompileError, fn -> validate_ops!(ops, model) end

      assert error.message =~ "must hold at most 2692 bytes"
    end

    test "has no bound from a unique index the op adds when a later op changes the type" do
      ops = [
        add_attribute(:string, unique: true, backfill: String.duplicate("0", 3000)),
        update(:update_attribute, :value, type: :integer)
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "has no bound once a later op deletes the member" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 3000)),
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :value, line: 8}
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "ignores a later column that takes the deleted member's name" do
      ops = [
        add_attribute(:string, optional: true, backfill: String.duplicate("a", 3000)),
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :value, line: 8},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :value,
          type: :string,
          opts: [optional: true, unique: true],
          line: 9
        }
      ]

      assert validate_ops!(ops, @model) == :ok
    end

    test "takes a string at the byte bound" do
      assert check(add_attribute(:string, unique: true, backfill: String.duplicate("a", 2692))) ==
               :ok
    end

    test "measures the bound in bytes" do
      op = add_attribute(:string, unique: true, backfill: String.duplicate("é", 1347))

      assert refusal(op) =~ "must hold at most 2692 bytes"
    end

    test "refuses a string holding a NUL byte" do
      assert refusal(add_attribute(:string, backfill: <<"a", 0>>)) =~
               "which the database can't store as a :string"
    end

    test "refuses a date PostgreSQL can't store" do
      assert refusal(add_attribute(:date, backfill: ~D[-4713-11-23])) =~
               "which the database can't store as a :date"
    end

    test "refuses a malformed datetime without crashing" do
      value = %{~U[2026-01-01 00:00:00Z] | utc_offset: nil}

      assert refusal(add_attribute(:datetime, backfill: value)) =~ ":datetime"
    end

    for {label, value, type} <- [
          {"date", %{~D[2026-01-01] | calendar: Nope}, :date},
          {"datetime", %{~U[2026-01-01 00:00:00Z] | calendar: Nope}, :datetime},
          {"time", %{~T[10:00:00] | calendar: Nope}, :time}
        ] do
      test "refuses a #{label} in a calendar that doesn't exist" do
        op = add_attribute(unquote(type), backfill: unquote(Macro.escape(value)))

        assert refusal(op) =~ "must be of type #{inspect(unquote(type))}"
      end
    end

    test "refuses a NUL string on an enum without crashing" do
      assert refusal(add_attribute(:enum, values: [:a], backfill: <<"a", 0>>)) =~
               "must be of type :enum"
    end

    test "takes a date bound in another calendar, as a declaration may" do
      bound = %{~D[2020-01-01] | calendar: Hologram.Migration.Value.CheckTest.OtherCalendar}

      assert check(add_attribute(:date, min: bound, backfill: ~D[2026-01-01])) == :ok
    end

    test "holds a value to a time bound in a calendar whose day starts at another hour" do
      bound = %{~T[10:00:00] | calendar: Value.CheckTest.ShiftedDayCalendar}

      assert check(add_attribute(:time, max: bound, backfill: ~T[09:00:00])) == :ok

      assert refusal(add_attribute(:time, max: bound, backfill: ~T[11:00:00])) =~
               ":time must be at most"

      date_bound = %{~D[2020-01-01] | calendar: Value.CheckTest.ShiftedDayCalendar}

      assert refusal(add_attribute(:date, min: date_bound, backfill: ~D[2026-01-01])) =~
               "which a :date attribute can't take"
    end

    test "takes a default beside a bound whose calendar fails, leaving the bound to the declaration" do
      for {type, bound, default} <- [
            {:date, %{~D[2020-01-01] | calendar: Value.CheckTest.RaisingCalendar},
             ~D[2026-01-01]},
            {:date, %{~D[2020-01-01] | calendar: Value.CheckTest.ThrowingCalendar},
             ~D[2026-01-01]},
            {:date, %{~D[2020-01-01] | calendar: Value.CheckTest.IsoDaysRaisingCalendar},
             ~D[2026-01-01]},
            {:datetime,
             %{~U[2020-01-01 00:00:00Z] | calendar: Value.CheckTest.IsoDaysThrowingCalendar},
             ~U[2026-01-01 00:00:00Z]},
            {:time, %{~T[10:00:00] | calendar: Value.CheckTest.OtherCalendar}, ~T[09:00:00]}
          ] do
        assert check(add_attribute(type, max: bound, default: default)) == :ok
      end
    end

    test "refuses a bound whose calendar throws both while checking and printing it" do
      bound = %{~D[2020-01-01] | calendar: Value.CheckTest.UnprintableThrowingCalendar}

      assert refusal(add_attribute(:date, min: bound, backfill: ~D[2026-01-01])) =~
               "fills an attribute declaring min: %{"
    end

    test "refuses a datetime whose calendar throws while printing it, naming the op" do
      value = %{
        ~U[2026-01-01 00:00:00Z]
        | year: 10_000,
          calendar: Module2
      }

      assert refusal(add_attribute(:datetime, backfill: value)) =~
               "the backfill of :value on MyApp.Task (line 7) holds %{"
    end

    test "refuses a value breaking a bound whose calendar throws while printing it" do
      bound = %{~U[2020-01-01 00:00:00Z] | calendar: Module2}

      for {key, opts} <- [backfill: [], default: [optional: true]] do
        op = add_attribute(:datetime, [{:min, bound}, {key, ~U[2000-01-01 00:00:00Z]} | opts])

        assert refusal(op) =~ ":datetime must be at least %{"
      end
    end

    test "refuses a datetime whose calendar raises while printing it, printing it plainly" do
      value = %{~U[2026-01-01 00:00:00Z] | calendar: Value.CheckTest.IsoDaysRaisingCalendar}
      message = refusal(add_attribute(:datetime, backfill: value))

      assert message =~ "the backfill of :value on MyApp.Task (line 7) holds %{"
      refute message =~ "Inspect.Error"
    end

    test "takes a date bound PostgreSQL can't store, as a declaration may" do
      assert check(add_attribute(:date, min: ~D[-9000-01-01], backfill: ~D[2026-01-01])) == :ok
    end

    test "lowercases a uuid attribute" do
      op = add_attribute(:uuid, optional: true, backfill: String.upcase(@uuid))

      assert check(op) == :ok
      assert [%{backfill: {:constant, @uuid}}] = Value.fills([op], @model)
    end

    test "refuses a partial date struct without crashing" do
      value = %{__struct__: Date}

      assert refusal(add_attribute(:date, backfill: value)) =~ "must be of type :date"
    end

    test "takes an integer where a float goes" do
      assert check(add_attribute(:float, min: 0.0, backfill: 1)) == :ok
    end

    test "judges a widened integer by the rules" do
      assert refusal(add_attribute(:float, min: 2.0, backfill: 1)) =~ "must be at least 2.0"
    end
  end

  describe "validate_ops!/2, old_clients_get" do
    @old_model %{
      Model.empty()
      | entity_types: %{
          MyApp.Note => %{
            attributes: [{:text, :string, []}],
            relationships: [{:author, MyApp.User, []}, {:task, MyApp.Task, []}],
            roles: [],
            uniques: []
          },
          MyApp.Task => %{
            attributes: [
              {:code, :string, [optional: true]},
              {:secret, :string, [optional: true, server_only: true]},
              {:secret_status, :enum, [server_only: true, values: [:todo]]},
              {:stage, :enum, [values: [:done, :in_progress, :todo]]},
              {:status, :enum, [values: [:done, :in_progress, :todo]]},
              {:title, :string, [max_length: 3]}
            ],
            relationships: [
              {:creator, MyApp.User, []},
              {:owner, MyApp.User, [optional: true]},
              {:reviewer, MyApp.User, []},
              {:tags, [MyApp.User], []}
            ],
            roles: [],
            uniques: []
          },
          MyApp.User => %{
            attributes: [
              {:name, :string, []},
              {:token, :string, [server_only: true]}
            ],
            relationships: [],
            roles: [],
            uniques: []
          }
        },
        roles: [],
        user_entity_type: nil
    }

    defp add_value(attribute, value) do
      %{
        op: :add_enum_value,
        entity_type: MyApp.Task,
        attribute: attribute,
        value: :in_review,
        opts: [old_clients_get: value],
        line: 7
      }
    end

    defp delete(kind, name, value) do
      %{op: kind, entity_type: MyApp.Task, name: name, opts: [old_clients_get: value], line: 7}
    end

    defp delete_note(value) do
      %{op: :delete_entity_type, entity_type: MyApp.Note, opts: [old_clients_get: value], line: 7}
    end

    defp old_refusal(ops) do
      error =
        assert_raise Hologram.CompileError, fn ->
          ops
          |> List.wrap()
          |> validate_ops!(@old_model)
        end

      error.message
    end

    defp read(path), do: %Value{term: {:name, path}}

    test "takes a value of the type the deleted attribute had" do
      for value <- ["none", read([:code]), read([:owner, :name])] do
        assert validate_ops!([delete(:delete_attribute, :title, value)], @old_model) == :ok
      end
    end

    test "takes a deleted attribute's value breaking the rules it declared" do
      op = delete(:delete_attribute, :title, "longer than 3")

      assert validate_ops!([op], @old_model) == :ok
    end

    test "takes an integer on a deleted float, and a count on a deleted integer" do
      count = %Value{term: {:count, {:relationship, [:tags]}}}

      for {type, value} <- [float: 5, integer: count] do
        model =
          put_in(@old_model.entity_types[MyApp.Task].attributes, [{:points, type, []}])

        assert validate_ops!([delete(:delete_attribute, :points, value)], model) == :ok
      end
    end

    test "takes an fn on a deleted attribute" do
      value = %Value{args: [:code], term: {:function, MyApp.Migration, :run, [:code]}}

      assert validate_ops!([delete(:delete_attribute, :title, value)], @old_model) == :ok
    end

    test "takes the value of another enum holding no others on a deleted one" do
      op = delete(:delete_attribute, :status, read([:stage]))

      assert validate_ops!([op], @old_model) == :ok
    end

    test "takes an id and a reference on a deleted to-one" do
      for value <- [@id, read([:creator_id])] do
        assert validate_ops!([delete(:delete_relationship, :reviewer, value)], @old_model) == :ok
      end
    end

    test "takes an entity wherever a to-one's value goes" do
      delete_author = delete(:delete_relationship, :author, read([:task, :owner]))

      for op <- [
            delete(:delete_relationship, :reviewer, read([:creator])),
            %{delete_author | entity_type: MyApp.Note},
            update(:update_relationship, :creator,
              optional: true,
              old_clients_get: read([:reviewer])
            ),
            update(:update_relationship, :owner,
              type: [MyApp.User],
              old_clients_get: read([:creator])
            )
          ] do
        assert validate_ops!([op], @old_model) == :ok
      end
    end

    test "takes nil on a deleted optional member" do
      for op <- [
            delete(:delete_attribute, :code, nil),
            delete(:delete_relationship, :owner, nil)
          ] do
        assert validate_ops!([op], @old_model) == :ok
      end
    end

    test "takes [] on a deleted to-many and entity type" do
      for op <- [delete(:delete_relationship, :tags, []), delete_note([])] do
        assert validate_ops!([op], @old_model) == :ok
      end
    end

    test "takes a delete reading an attribute added above it" do
      add = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :label,
        type: :string,
        opts: [backfill: "a"],
        line: 6
      }

      ops = [add, delete(:delete_attribute, :title, read([:label]))]

      assert validate_ops!(ops, @old_model) == :ok
    end

    test "takes a value of the old type on a type change" do
      ops = [
        update(:update_attribute, :status, type: :string),
        update(:update_attribute, :title, type: :integer, old_clients_get: "n/a"),
        update(:update_attribute, :code, type: :integer, old_clients_get: nil),
        update(:update_attribute, :stage, type: :string, old_clients_get: :todo)
      ]

      assert validate_ops!(ops, @old_model) == :ok
    end

    test "takes a type change's value read from the attribute of the new type" do
      value = %Value{args: [:title], term: {:function, MyApp.Migration, :run, [:title]}}
      op = update(:update_attribute, :title, type: :integer, old_clients_get: value)

      assert validate_ops!([op], @old_model) == :ok
    end

    test "takes a value on a required member turned optional, reading the member too" do
      for op <- [
            update(:update_attribute, :title,
              optional: true,
              old_clients_get: %Value{term: {:coalesce, [{:name, [:title]}, {:value, "none"}]}}
            ),
            update(:update_relationship, :creator,
              optional: true,
              old_clients_get: read([:reviewer_id])
            )
          ] do
        assert validate_ops!([op], @old_model) == :ok
      end
    end

    test "takes an id of the target on a to-one turned into a to-many" do
      most_common = %Value{term: {:most_common, {:relationship, [:owner]}, :id}}

      for value <- [@id, nil, read([:creator_id]), most_common] do
        op = update(:update_relationship, :owner, type: [MyApp.User], old_clients_get: value)

        assert validate_ops!([op], @old_model) == :ok
      end
    end

    test "takes an older value on an added enum value, one added above it included" do
      above = %{add_value(:status, :todo) | value: :blocked}
      ops = [above, add_value(:status, :blocked)]

      assert validate_ops!(ops, @old_model) == :ok
    end

    test "refuses nil where the member was required" do
      for {op, name} <- [
            {delete(:delete_attribute, :title, nil), :title},
            {delete(:delete_relationship, :creator, nil), :creator},
            {update(:update_attribute, :title, type: :integer, old_clients_get: nil), :title},
            {update(:update_attribute, :title, optional: true, old_clients_get: nil), :title},
            {update(:update_relationship, :creator, optional: true, old_clients_get: nil),
             :creator},
            {update(:update_relationship, :creator, type: [MyApp.User], old_clients_get: nil),
             :creator}
          ] do
        assert old_refusal(op) ==
                 "the old_clients_get of #{inspect(name)} on MyApp.Task (line 7) is nil, and the " <>
                   "member was required, so old clients need a value there - give one"
      end
    end

    test "refuses [] on an op old clients get one value for" do
      for op <- [
            delete(:delete_attribute, :code, []),
            delete(:delete_relationship, :owner, []),
            update(:update_attribute, :title, type: :integer, old_clients_get: []),
            update(:update_relationship, :owner, type: [MyApp.User], old_clients_get: [])
          ] do
        assert old_refusal(op) =~ " is [], which is for a deleted to-many or entity type - "
      end
    end

    test "refuses anything but [] on a deleted to-many" do
      for value <- [nil, @id, read([:creator_id])] do
        assert old_refusal(delete(:delete_relationship, :tags, value)) ==
                 "the old_clients_get of :tags on MyApp.Task (line 7) isn't [] - old clients get " <>
                   "none of a deleted to-many, so it takes only []"
      end
    end

    test "refuses anything but [] on a deleted entity type" do
      for value <- [nil, "none", read([:text])] do
        assert old_refusal(delete_note(value)) ==
                 "the old_clients_get of MyApp.Note (line 7) isn't [] - old clients get none of " <>
                   "a deleted entity type, so it takes only []"
      end
    end

    test "refuses the deleted member itself" do
      for {kind, name, field} <- [
            {:delete_attribute, :title, :title},
            {:delete_relationship, :creator, :creator_id}
          ] do
        assert old_refusal(delete(kind, name, read([field]))) =~
                 "the old_clients_get of #{inspect(name)} on MyApp.Task (line 7) reads " <>
                   "#{inspect(field)}, which MyApp.Task doesn't have at this op - it has: "
      end
    end

    test "refuses the to-one itself, deleted or turned into a to-many, as an entity" do
      assert old_refusal(delete(:delete_relationship, :creator, read([:creator]))) =~
               "the old_clients_get of :creator on MyApp.Task (line 7) reads :creator, which " <>
                 "MyApp.Task doesn't have at this op - it has: "

      op =
        update(:update_relationship, :owner, type: [MyApp.User], old_clients_get: read([:owner]))

      assert old_refusal(op) =~
               "the old_clients_get of :owner on MyApp.Task (line 7) reads :owner of " <>
                 "MyApp.Task, a to-many, as a value"
    end

    test "refuses an entity of another type, and one for an attribute" do
      op = %{delete(:delete_relationship, :task, read([:author])) | entity_type: MyApp.Note}

      assert old_refusal(op) ==
               "the old_clients_get of :task on MyApp.Note (line 7) reads :author of " <>
                 "MyApp.Note, a MyApp.User, where a MyApp.Task goes"

      assert old_refusal(delete(:delete_attribute, :title, read([:creator]))) ==
               "the old_clients_get of :title on MyApp.Task (line 7) reads :creator of " <>
                 "MyApp.Task, a to-one, as a value - its reference is creator_id"
    end

    test "refuses an attribute added below the delete" do
      add = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :label,
        type: :string,
        opts: [backfill: "a"],
        line: 8
      }

      assert old_refusal([delete(:delete_attribute, :title, read([:label])), add]) =~
               "reads :label, which MyApp.Task doesn't have at this op"
    end

    test "refuses a constant of another type than the member had" do
      assert old_refusal(delete(:delete_attribute, :title, 5)) ==
               "the old_clients_get of :title on MyApp.Task (line 7) holds 5, which isn't a " <>
                 "value of type :string"

      assert old_refusal(delete(:delete_attribute, :status, :gone)) =~
               "holds :gone, which isn't the enum :status of MyApp.Task"

      assert old_refusal(delete(:delete_relationship, :creator, "bob")) =~
               ~s(holds "bob", which isn't a reference to MyApp.User)

      assert old_refusal(update(:update_attribute, :title, type: :integer, old_clients_get: 5)) =~
               "holds 5, which isn't a value of type :string"
    end

    test "refuses an expression of another type than the member had" do
      assert old_refusal(delete(:delete_attribute, :title, read([:status]))) =~
               "gives the enum :status of MyApp.Task where a value of type :string goes"

      op = update(:update_attribute, :title, type: :integer, old_clients_get: read([:title]))

      assert old_refusal(op) =~
               "gives a value of type :integer where a value of type :string goes"
    end

    test "refuses a value on a server_only attribute" do
      for op <- [
            delete(:delete_attribute, :secret, nil),
            update(:update_attribute, :secret, type: :integer, old_clients_get: "a"),
            update(:update_attribute, :secret,
              server_only: false,
              type: :integer,
              old_clients_get: "a"
            ),
            add_value(:secret_status, :todo)
          ] do
        assert old_refusal(op) =~
                 "is for a server_only attribute, which no client is sent - remove old_clients_get:"
      end
    end

    test "refuses a value on a change turning server_only on" do
      for changes <- [[type: :integer], [optional: true], []] do
        changes = changes ++ [server_only: true, old_clients_get: "a"]

        assert old_refusal(update(:update_attribute, :title, changes)) =~
                 "sits on a change turning the attribute server_only, and no client is sent one"
      end
    end

    test "refuses a value reading a server_only attribute" do
      for value <- [
            read([:secret]),
            %Value{args: [:secret], term: {:function, MyApp.Migration, :run, [:secret]}}
          ] do
        assert old_refusal(delete(:delete_attribute, :title, value)) ==
                 "the old_clients_get of :title on MyApp.Task (line 7) reads :secret of " <>
                   "MyApp.Task, which is server_only - old clients get the value, so it can't " <>
                   "read what no client is sent"
      end

      for value <- [
            read([:creator, :token]),
            %Value{term: {:most_common, {:relationship, [:tags]}, :token}}
          ] do
        assert old_refusal(delete(:delete_attribute, :title, value)) =~
                 "reads :token of MyApp.User, which is server_only"
      end
    end

    test "refuses a value on a change old clients need none for" do
      for op <- [
            update(:update_attribute, :title, max_length: 9, old_clients_get: "a"),
            update(:update_attribute, :title, type: :string, old_clients_get: "a"),
            update(:update_attribute, :code, optional: true, old_clients_get: "a"),
            update(:update_attribute, :code,
              optional: false,
              backfill: "a",
              old_clients_get: "a"
            ),
            update(:update_relationship, :creator, type: MyApp.Note, old_clients_get: @id),
            update(:update_relationship, :creator, type: [MyApp.Note], old_clients_get: @id),
            update(:update_relationship, :tags, optional: true, old_clients_get: [])
          ] do
        assert old_refusal(op) =~ "sits on a change old clients need no value for - it goes on "
      end
    end

    test "refuses anything but a value the enum has before the added one" do
      for value <- [nil, [], :gone, :in_review, "todo", read([:todo])] do
        assert old_refusal(add_value(:status, value)) ==
                 "the old_clients_get of :status on MyApp.Task (line 7) isn't a value the enum " <>
                   "has before :in_review is added - old clients get one of: :done, " <>
                   ":in_progress, :todo"
      end
    end

    test "refuses an enum value added below" do
      below = %{add_value(:status, :todo) | value: :blocked}

      assert old_refusal([add_value(:status, :blocked), below]) =~
               "isn't a value the enum has before :in_review is added"
    end
  end

  describe "put_byte_bounds/2" do
    # A type born in the file with a unique name, the given ops, then a fill of the name, which a
    # later op casts, so only an index standing while it fills bounds it. The other given ops go
    # between the fill and the cast.
    defp born_ops(ops_between, ops_below_fill \\ []) do
      List.flatten([
        %{op: :create_entity_type, entity_type: MyApp.Place, line: 1},
        %{
          op: :add_attribute,
          entity_type: MyApp.Place,
          name: :name,
          type: :string,
          opts: [optional: true, unique: true],
          line: 2
        },
        %{
          op: :add_attribute,
          entity_type: MyApp.Place,
          name: :code,
          type: :string,
          opts: [optional: true],
          line: 3
        },
        ops_between,
        update_place(:name, optional: false, backfill: %Value{term: {:name, [:code]}}),
        ops_below_fill,
        update_place(:name, type: :integer)
      ])
    end

    defp update_place(name, changes) do
      %{op: :update_attribute, entity_type: MyApp.Place, name: name, changes: changes, line: 8}
    end

    defp create_place do
      add_relationship(MyApp.Place, optional: true, backfill: create(name: {:name, [:title]}))
    end

    defp created_bounds(ops) do
      ops
      |> put_byte_bounds(@model)
      |> Enum.find(&(&1.op == :add_relationship))
      |> Map.fetch!(:created_max_bytes)
    end

    defp fill_bound(ops) do
      ops
      |> put_byte_bounds(@model)
      |> Enum.find(&Map.has_key?(&1, :max_bytes))
      |> Map.fetch!(:max_bytes)
    end

    test "bounds a computed fill by a unique index a later op adds" do
      ops = [
        add_attribute(:string, optional: true, backfill: %Value{term: {:name, [:code]}}),
        update(:update_attribute, :value, unique: true)
      ]

      assert [%{max_bytes: 2692}, _unique] = put_byte_bounds(ops, @model)
    end

    test "bounds a create backfill by a key a born target has above it" do
      assert created_bounds(born_ops([create_place()])) == %{name: 2692}
    end

    test "bounds a fill below a create backfill by a key the born target has above it" do
      assert fill_bound(born_ops([create_place()])) == 2692
    end

    # An applied file whose fill ran over no rows must stay accepted.
    test "doesn't bound a fill on a table born in the file with no create backfill into it" do
      assert fill_bound(born_ops([])) == nil
    end

    test "doesn't bound a fill on a table born in the file above a create backfill into it" do
      assert fill_bound(born_ops([], [create_place()])) == nil
    end

    test "doesn't bound by a key a born target gets and drops below a create backfill" do
      ops = [
        update_place(:name, unique: false),
        create_place(),
        update_place(:name, unique: true),
        update_place(:name, unique: false)
      ]

      assert created_bounds(born_ops(ops)) == %{}
      assert fill_bound(born_ops(ops)) == nil
    end

    test "doesn't bound by a key a born target gets below a create backfill and drops in a later chunk" do
      ops = [
        update_place(:name, unique: false),
        create_place(),
        update_place(:name, unique: true),
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :heading, line: 8},
        update_place(:name, unique: false)
      ]

      assert created_bounds(born_ops(ops)) == %{}
      assert fill_bound(born_ops(ops)) == nil
    end

    test "doesn't count a key a born target gets between two create backfills into it as standing" do
      ops = [
        update_place(:name, unique: false),
        create_place(),
        update_place(:name, unique: true),
        %{create_place() | name: :other}
      ]

      assert %{created_max_bytes: other_bounds} =
               ops
               |> born_ops()
               |> put_byte_bounds(@model)
               |> Enum.find(&(&1.op == :add_relationship and &1.name == :other))

      assert other_bounds == %{}
      assert fill_bound(born_ops(ops)) == nil
    end

    test "bounds by a key a born target gets below a create backfill and keeps" do
      ops = [
        update_place(:name, unique: false),
        create_place(),
        update_place(:name, unique: true)
      ]

      # Without the cast, which would convert what the file writes.
      kept =
        ops
        |> born_ops()
        |> Enum.drop(-1)

      assert created_bounds(kept) == %{name: 2692}
      assert fill_bound(kept) == 2692
    end

    test "bounds by a composite key a born target has above a create backfill" do
      ops = [
        update_place(:name, unique: false),
        %{
          op: :add_attribute,
          entity_type: MyApp.Place,
          name: :zip,
          type: :string,
          opts: [optional: true],
          line: 3
        },
        %{op: :add_unique, entity_type: MyApp.Place, fields: [:zip, :name], opts: [], line: 4},
        create_place()
      ]

      assert created_bounds(born_ops(ops)) == %{name: 1335, zip: 1335}
    end

    test "counts a key a born target has above a create backfill on a to-one turning required" do
      ops = [
        add_relationship(MyApp.Place, optional: true),
        update(:update_relationship, :link,
          optional: false,
          backfill: create(name: {:name, [:title]})
        )
      ]

      assert fill_bound(born_ops(ops)) == 2692
    end

    test "doesn't count a key a target standing before the file gets above a create backfill" do
      model =
        put_in(@model.entity_types[MyApp.Place], %{
          attributes: [{:name, :string, [optional: true]}],
          relationships: [],
          roles: [],
          uniques: []
        })

      ops = [
        update_place(:name, unique: true),
        create_place(),
        update_place(:name, type: :integer)
      ]

      assert [_unique, %{created_max_bytes: bounds}, _cast] = put_byte_bounds(ops, model)
      assert bounds == %{}
    end

    test "forgets the rows of a born target deleted and created again" do
      ops = [
        create_place(),
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :link, line: 4},
        %{op: :delete_entity_type, entity_type: MyApp.Place, line: 5}
      ]

      [create_entity_type, name | _fill] = born_ops([])

      assert fill_bound([create_entity_type, name | ops] ++ born_ops([])) == nil
    end

    test "follows the keys of a born target as it is renamed below a create backfill" do
      [create_entity_type, name | below] = born_ops([])

      above = [
        %{create_entity_type | entity_type: MyApp.Spot},
        %{name | entity_type: MyApp.Spot},
        add_relationship(MyApp.Spot, optional: true, backfill: create(name: {:name, [:title]})),
        %{op: :rename_entity_type, from: MyApp.Spot, to: MyApp.Place, line: 6}
      ]

      assert fill_bound(above ++ below) == 2692
    end

    test "bounds the target's unique attributes for a create backfill" do
      model =
        put_in(@model.entity_types[MyApp.Address], %{
          attributes: [{:label, :string, [optional: true]}, {:street, :string, [unique: true]}],
          relationships: [],
          roles: [],
          uniques: []
        })

      op = add_relationship(MyApp.Address, backfill: create(street: {:name, [:title]}))

      assert [%{created_max_bytes: %{street: 2692}} = bounded] = put_byte_bounds([op], model)
      assert Map.keys(bounded.created_max_bytes) == [:street]
      refute Map.has_key?(bounded, :max_bytes)
    end

    test "bounds a create backfill by an index a later op adds on the target" do
      model =
        put_in(@model.entity_types[MyApp.Address], %{
          attributes: [{:street, :string, []}],
          relationships: [],
          roles: [],
          uniques: []
        })

      ops = [
        add_relationship(MyApp.Address, backfill: create(street: {:name, [:title]})),
        %{
          op: :update_attribute,
          entity_type: MyApp.Address,
          name: :street,
          changes: [unique: true],
          line: 8
        }
      ]

      assert [%{created_max_bytes: %{street: 2692}}, _unique] = put_byte_bounds(ops, model)
    end

    test "doesn't bound a computed fill by an index the file adds before a later op converts it" do
      ops = [
        add_attribute(:string, optional: true),
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:value, :title], opts: [], line: 8},
        update(:update_attribute, :value,
          optional: false,
          backfill: %Value{term: {:name, [:code]}}
        ),
        update(:update_attribute, :value, type: :integer)
      ]

      assert [_add, _unique, %{max_bytes: nil}, _cast] = put_byte_bounds(ops, @model)
    end

    test "bounds a computed fill by a key standing before the file when a later op converts it" do
      model =
        put_in(@model.entity_types[MyApp.Task].uniques, [{[:code, :title], []}])

      ops = [
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [%{max_bytes: max_bytes}, _cast] = put_byte_bounds(ops, model)
      assert is_integer(max_bytes) and max_bytes < 2692
    end

    test "follows a key the file adds and deletes again before the fill" do
      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :title], opts: [], line: 7},
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:code, :title], line: 8},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        )
      ]

      assert [_add, _delete, %{max_bytes: nil}] = put_byte_bounds(ops, @model)
    end

    test "bounds a computed fill by an index over type changes that a chunk renders as no cast" do
      ops = [
        add_attribute(:string, optional: true, backfill: %Value{term: {:name, [:code]}}),
        update(:update_attribute, :value, type: :integer),
        update(:update_attribute, :value, type: :string, unique: true)
      ]

      assert [%{max_bytes: 2692}, _cast, _cast_back] = put_byte_bounds(ops, @model)
    end

    test "doesn't bound a computed fill by an index over what a later chunk casts it to" do
      ops = [
        add_attribute(:string, optional: true, backfill: %Value{term: {:name, [:code]}}),
        update(:update_attribute, :value, type: :integer),
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :value, to: :canonical, line: 9},
        update(:update_attribute, :canonical, type: :string, unique: true)
      ]

      assert [%{max_bytes: nil}, _cast, _rename, _cast_back] = put_byte_bounds(ops, @model)
    end

    test "bounds a computed fill by a unique attribute standing before the file that it turns off and on" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true, unique: true]},
          {:title, :string, []}
        ])

      ops = [
        update(:update_attribute, :code, unique: false),
        update(:update_attribute, :code, unique: true),
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_off, _on, %{max_bytes: 2692}, _cast] = put_byte_bounds(ops, model)
    end

    test "bounds a computed fill by a key standing before the file that it deletes and adds back" do
      model = put_in(@model.entity_types[MyApp.Task].uniques, [{[:code, :title], []}])

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:code, :title], line: 7},
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :title], opts: [], line: 8},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_delete, _add, %{max_bytes: max_bytes}, _cast] = put_byte_bounds(ops, model)
      assert is_integer(max_bytes) and max_bytes < 2692
    end

    test "bounds a computed fill by a key standing before the file with its fields out of order" do
      model = put_in(@model.entity_types[MyApp.Task].uniques, [{[:title, :code], []}])

      ops = [
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [%{max_bytes: max_bytes}, _cast] = put_byte_bounds(ops, model)
      assert is_integer(max_bytes) and max_bytes < 2692
    end

    test "follows a key standing before the file through a rename that puts its fields out of order" do
      model = put_in(@model.entity_types[MyApp.Task].uniques, [{[:code, :title], []}])

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :alpha, line: 7},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:alpha]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_rename, %{max_bytes: max_bytes}, _cast] = put_byte_bounds(ops, model)
      assert is_integer(max_bytes) and max_bytes < 2692
    end

    test "follows a key standing before the file through a rename of its relationship" do
      model = put_in(@model.entity_types[MyApp.Task].uniques, [{[:code, :owner], []}])

      ops = [
        %{op: :rename_relationship, entity_type: MyApp.Task, from: :owner, to: :lead, line: 7},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_rename, %{max_bytes: max_bytes}, _cast] = put_byte_bounds(ops, model)
      assert is_integer(max_bytes) and max_bytes < 2692
    end

    test "doesn't bound a computed fill by a key over a relationship the file deleted and added back" do
      model = put_in(@model.entity_types[MyApp.Task].uniques, [{[:code, :owner], []}])

      ops = [
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:code, :owner], line: 7},
        %{op: :delete_relationship, entity_type: MyApp.Task, name: :owner, line: 8},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.User,
          opts: [optional: true],
          line: 9
        },
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :owner], opts: [], line: 10},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_delete_key, _delete, _add, _add_key, %{max_bytes: nil}, _cast] =
               put_byte_bounds(ops, model)
    end

    test "follows a key standing before the file through a rename of its entity type" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true, unique: true]},
          {:title, :string, []}
        ])

      ops = [
        %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Job, line: 7},
        %{
          op: :update_attribute,
          entity_type: MyApp.Job,
          name: :code,
          changes: [optional: false, backfill: %Value{term: {:name, [:title]}}],
          line: 8
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Job,
          name: :code,
          changes: [type: :integer],
          line: 9
        }
      ]

      assert [_rename, %{max_bytes: 2692}, _cast] = put_byte_bounds(ops, model)
    end

    test "follows a key standing before the file through a rename of its attribute" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true, unique: true]},
          {:title, :string, []}
        ])

      ops = [
        %{op: :rename_attribute, entity_type: MyApp.Task, from: :code, to: :canonical, line: 7},
        update(:update_attribute, :canonical,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :canonical, type: :integer)
      ]

      assert [_rename, %{max_bytes: 2692}, _cast] = put_byte_bounds(ops, model)
    end

    test "doesn't bound a computed fill by a key of an attribute the file deleted and added back" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true, unique: true]},
          {:title, :string, []}
        ])

      ops = [
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :code, line: 7},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :code,
          type: :string,
          opts: [optional: true, unique: true, backfill: %Value{term: {:name, [:title]}}],
          line: 8
        },
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_delete, %{max_bytes: nil}, _cast] = put_byte_bounds(ops, model)
    end

    test "doesn't bound a computed fill by a unique flag the file sets on a column before it" do
      model =
        put_in(@model.entity_types[MyApp.Task].attributes, [
          {:code, :string, [optional: true]},
          {:title, :string, []}
        ])

      ops = [
        update(:update_attribute, :code, unique: true),
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        update(:update_attribute, :code, type: :integer)
      ]

      assert [_unique, %{max_bytes: nil}, _cast] = put_byte_bounds(ops, model)
    end

    test "follows a key the file adds before the fill and deletes after it" do
      ops = [
        %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :title], opts: [], line: 7},
        update(:update_attribute, :code,
          optional: false,
          backfill: %Value{term: {:name, [:title]}}
        ),
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:code, :title], line: 9}
      ]

      assert [_add, %{max_bytes: nil}, _delete] = put_byte_bounds(ops, @model)
    end
  end

  describe "validate_ops!/2, the rules of a computed fill" do
    test "refuses a rule its type can't take" do
      pre_model = %{
        Model.empty()
        | entity_types: %{
            MyApp.Task => %{
              attributes: [{:seats, :integer, []}],
              relationships: [],
              roles: [],
              uniques: []
            }
          },
          roles: [],
          user_entity_type: nil
      }

      op = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :copy,
        type: :integer,
        opts: [optional: true, format: ~r/x/, backfill: %Value{term: {:name, [:seats]}}],
        line: 7
      }

      assert_raise Hologram.CompileError,
                   ~r/fills an attribute declaring format: .*which a :integer attribute/,
                   fn -> validate_ops!([op], pre_model) end
    end
  end
end
