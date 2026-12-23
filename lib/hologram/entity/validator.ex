defmodule Hologram.Entity.Validator do
  @moduledoc false

  alias Hologram.Commons.Types, as: T
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Query.Expression, as: QueryExpression
  alias Hologram.Query.Stage
  alias Hologram.Reflection

  @bounded_attribute_types [:date, :datetime, :float, :integer, :time]

  # Postgres enum label limit
  @max_enum_label_bytes 63

  # Postgres int8 column bounds
  @max_integer 9_223_372_036_854_775_807
  @min_integer -9_223_372_036_854_775_808

  # The allow options whose nil value reaches the declaration, to be refused there - a when: nil is
  # refused where it is written, as no condition.
  @policy_option_names [:as, :except, :only, :to, :via]

  # The longest time limit a job type can set, about 49 days. A chosen bound, well inside what an
  # Erlang timer can hold, since a limit past that would crash the worker when the first run starts.
  @max_job_timeout_ms 4_294_967_295

  @reserved_names [
    :created_at,
    :id,
    :server_created_at,
    :server_created_seq,
    :server_updated_at,
    :server_updated_seq,
    :updated_at
  ]

  # The two operations that may name the role they cover
  @role_operations [:grant_role, :revoke_role]

  # The most bytes a unique string may hold. Its unique index is a btree over the raw column, and
  # PostgreSQL caps a btree entry at 2704 bytes on its default 8 KB page - minus the 8-byte item
  # header and the 4-byte varlena header leaves 2692 for the value. Measured rather than derived:
  # 2692 incompressible bytes always fit, 2693 never do. The engine compresses entries, so a longer
  # repetitive value would fit - but a rule a developer can hold has to be about length alone.
  @unique_string_max_bytes 2692

  # What a column that is not a string takes of a compound key's index entry, in bytes: its
  # width rounded up to 8, which covers the padding between it and a fixed-width column ahead
  # of it. A to-one's reference is an id.
  @unique_key_column_bytes %{
    boolean: 8,
    date: 8,
    datetime: 8,
    enum: 8,
    float: 8,
    id: 16,
    integer: 8,
    reference: 16,
    time: 8,
    uuid: 16
  }

  # The most fields a key may name: PostgreSQL builds no index over more columns.
  @unique_key_max_fields 32

  # What each string of a compound key gives up beside its bytes: the 4 of its length header,
  # up to 3 of padding ahead of the header, which aligns to 4, and up to 7 before the next
  # column when that one aligns to 8, as an integer does. Counted from one 8-byte boundary to
  # the next, the three never come to more than 11. 8 would be the round figure and is not
  # enough - four strings, each ahead of an integer, overflow the entry with it. A string
  # alone in its index needs none of it: @unique_string_max_bytes is measured.
  @unique_key_string_overhead_bytes 11

  @valid_attribute_opts [
    :default,
    :format,
    :in,
    :length,
    :max,
    :max_length,
    :min,
    :min_length,
    :optional,
    :server_only,
    :unique,
    :values
  ]

  @valid_attribute_types [
    :boolean,
    :date,
    :datetime,
    :enum,
    :float,
    :id,
    :integer,
    :string,
    :time,
    :uuid
  ]

  @default_min_length_hint "text needs at least 1 character unless the attribute sets min_length: 0"

  # 2^128 - 1 in base62, the largest id.
  @max_id "7n42DGM5Tflk9n8mt7Fhc7"

  @valid_relationship_opts [:inverse, :optional, :sort, :unique]

  @valid_role_opts [:extends, :granted_to]

  @valid_use_opts [:sync_mode, :user]

  @valid_use_role_opts [:extends]

  @doc """
  Returns true if the given value is a valid value for the given attribute type and declaration options, or false otherwise.
  A nil value is valid only when the optional option is true.
  """
  @spec attribute_value_valid?(any, atom, T.opts()) :: boolean
  def attribute_value_valid?(value, type, opts \\ [])

  def attribute_value_valid?(nil, _type, opts), do: Keyword.get(opts, :optional) == true

  def attribute_value_valid?(value, :boolean, _opts), do: is_boolean(value)

  # Date.new/3 will not build an impossible date, but a struct literal will, and so will a map
  # update - both are ordinary Elixir. So the fields are asked of the struct's own calendar, which
  # is the question Date.new/3 itself asks.
  #
  # The guard is Calendar.ISO's own: valid_date?/3 is defined only for integers, so a literal
  # carrying a float or a string (%Date{month: 6.5}) would raise FunctionClauseError out of a
  # function that owes a boolean. Falling through to the clause below answers false instead, which
  # is what Date.new/3 refusing to answer at all means here.
  #
  # A day the calendar has can still be one no date column holds, and a write of it would fail in
  # the database, where a browser's batch has no way past it.
  def attribute_value_valid?(
        %Date{calendar: calendar, year: year, month: month, day: day} = value,
        :date,
        _opts
      )
      when is_integer(year) and is_integer(month) and is_integer(day) do
    calendar.valid_date?(year, month, day) and Codec.storable_date?(value)
  end

  def attribute_value_valid?(_value, :date, _opts), do: false

  # Both halves, asked of the struct's own calendar and guarded the same way, for the reasons the
  # :date clause above gives.
  # The zone name is deliberately not read: the codec normalizes every instant to UTC through a unix
  # round trip, using the offsets, and the storable check judges the instant they give.
  def attribute_value_valid?(
        %DateTime{
          calendar: calendar,
          year: year,
          month: month,
          day: day,
          hour: hour,
          minute: minute,
          second: second,
          microsecond: {microsecond_amount, microsecond_precision} = microsecond
        } = value,
        :datetime,
        _opts
      )
      when is_integer(year) and is_integer(month) and is_integer(day) and is_integer(hour) and
             is_integer(minute) and is_integer(second) and is_integer(microsecond_amount) and
             is_integer(microsecond_precision) do
    on_calendar?(calendar, {year, month, day}, {hour, minute, second, microsecond}) and
      Codec.storable_datetime?(value)
  end

  def attribute_value_valid?(_value, :datetime, _opts), do: false

  def attribute_value_valid?(value, :enum, opts),
    do: is_atom(value) and value in Keyword.fetch!(opts, :values)

  def attribute_value_valid?(value, :float, _opts), do: is_float(value)

  def attribute_value_valid?(value, :integer, _opts) do
    is_integer(value) and value >= @min_integer and value <= @max_integer
  end

  # A NUL is valid UTF-8, and a PostgreSQL text column can't hold it.
  def attribute_value_valid?(value, :string, _opts) do
    is_binary(value) and String.valid?(value) and :binary.match(value, <<0>>) == :nomatch
  end

  # Asked of the struct's own calendar, and guarded, for the reasons the :date clause gives.
  # valid_time?/4
  # judges the microsecond PRECISION beside the amount, so {0, 7} is refused as firmly as
  # {1_000_000, 6}. Only ISO, since the driver encodes no other calendar's Time.
  def attribute_value_valid?(
        %Time{
          calendar: calendar,
          hour: hour,
          minute: minute,
          second: second,
          microsecond: {microsecond_amount, microsecond_precision} = microsecond
        },
        :time,
        _opts
      )
      when is_integer(hour) and is_integer(minute) and is_integer(second) and
             is_integer(microsecond_amount) and is_integer(microsecond_precision) do
    calendar == Calendar.ISO and calendar.valid_time?(hour, minute, second, microsecond)
  end

  def attribute_value_valid?(_value, :time, _opts), do: false

  # An id is the 128-bit number written in 22 base62 digits, 0-9, A-Z and a-z in ASCII order, zero
  # padded - so ids compare as strings the way their numbers do. The largest 22-digit text that
  # fits in 128 bits is 2^128 - 1, and at a fixed width the string comparison is the range check.
  # The pattern ends in \z, not $, which also matches before a final newline.
  def attribute_value_valid?(value, :id, _opts) when is_binary(value) do
    String.match?(value, ~r/\A[0-9A-Za-z]{22}\z/) and value <= @max_id
  end

  def attribute_value_valid?(_value, :id, _opts), do: false

  # Only the canonical lowercase 8-4-4-4-12 form is valid - a uuid is read back from its column in
  # that spelling, and the client tier compares uuids as strings, so any alternative spelling would
  # match on one tier only. The pattern ends in \z, not $, which also matches before a final newline.
  def attribute_value_valid?(value, :uuid, _opts) when is_binary(value) do
    String.match?(value, ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
  end

  def attribute_value_valid?(_value, :uuid, _opts), do: false

  @doc """
  Returns the hint to add to a refusal with the given reason of a value for an attribute with the
  given options: " - text needs at least 1 character unless the attribute sets min_length: 0" when
  the refused bound is the default one (see `effective_opts/2`) rather than one the attribute sets,
  or an empty string otherwise.
  """
  @spec default_min_length_hint(atom | {atom, any}, keyword) :: String.t()
  def default_min_length_hint({:min_length, 1}, opts) do
    if Keyword.has_key?(opts, :min_length), do: "", else: " - " <> @default_min_length_hint
  end

  def default_min_length_hint(_reason, _opts), do: ""

  @doc """
  Returns the given attribute options with the length rule that applies by default added: a string
  attribute setting neither length: nor min_length: needs at least 1 character, so it gets
  min_length: 1. Other options come back unchanged.

  Declarations and the model term keep the options as written, so every check of length rules
  asks this instead of reading them.
  """
  @spec effective_opts(atom, keyword) :: keyword
  def effective_opts(:string, opts) do
    if Keyword.has_key?(opts, :length) or Keyword.has_key?(opts, :min_length) do
      opts
    else
      [{:min_length, 1} | opts]
    end
  end

  def effective_opts(_type, opts), do: opts

  @doc """
  Builds one error message describing every violation reported by validate/2, naming the entity type and, per violation, the attribute, the expectation, and the received value.
  """
  @spec error_message(module, %{atom => any}, list({atom, atom | {atom, any}})) :: String.t()
  def error_message(entity_type, data, errors) do
    descriptions =
      Enum.map_join(errors, "\n", &violation_description(entity_type, data, &1))

    "invalid data for #{inspect(entity_type)}:\n#{descriptions}"
  end

  @doc """
  Returns the most bytes each string may hold in a unique index over columns of the given types,
  or nil when none of them is a string. A type is an attribute type, or :reference for a to-one.

  A string alone in its index has the whole of a btree entry. The strings of a compound key share
  one: what the key's other columns take is set aside, and the strings split the rest evenly, so
  the bound is about one string's length whatever the other columns hold. The split is
  conservative - an entry may fit past it - because a rule a developer can hold has to be about
  one value's length alone.

  WARNING: every replay of a migration history judges its constant backfills through this, and an
  applied file can't be edited. Lowering a bound refuses files that already passed, so the
  boundaries are pinned in Hologram.Migration.Value.CheckTest.
  """
  @spec key_string_max_bytes(nonempty_list(atom)) :: pos_integer | nil
  def key_string_max_bytes([:string]), do: @unique_string_max_bytes

  def key_string_max_bytes(types) do
    {strings, others} = Enum.split_with(types, &(&1 == :string))

    if strings != [] do
      string_count = length(strings)

      other_bytes =
        others
        |> Enum.map(&Map.fetch!(@unique_key_column_bytes, &1))
        |> Enum.sum()

      overhead_bytes = string_count * @unique_key_string_overhead_bytes

      div(@unique_string_max_bytes - other_bytes - overhead_bytes, string_count)
    end
  end

  @doc """
  Returns what the given violation reason requires of a value, as an error message says it.
  """
  @spec requirement_description({atom, any}) :: String.t()
  def requirement_description({:type, type}), do: "must be of type #{inspect(type)}"

  def requirement_description({:values, values}), do: "must be one of #{inspect(values)}"

  def requirement_description({:min, min}), do: "must be at least #{inspect(min)}"

  def requirement_description({:max, max}), do: "must be at most #{inspect(max)}"

  def requirement_description({:in, range}), do: "must be in #{inspect(range)}"

  def requirement_description({:length, length}),
    do: "must be exactly #{characters(length)}"

  def requirement_description({:min_length, min_length}),
    do: "must be at least #{characters(min_length)}"

  def requirement_description({:max_length, max_length}),
    do: "must be at most #{characters(max_length)}"

  def requirement_description({:format, format}), do: "must match #{inspect(format)}"

  def requirement_description({:max_bytes, max_bytes}),
    do: "must hold at most #{max_bytes} bytes (the most its unique index can carry)"

  # A value a write built against an older model carried for an attribute retyped since.
  def requirement_description({:cast, type}), do: "can't be cast to #{inspect(type)}"

  def requirement_description({:not_incrementable, _type}),
    do: "can't be incremented or decremented"

  @doc """
  Returns the violations of the given attribute's type and constraints by the given value, each a
  {name, reason} pair, for a value that isn't nil. The options are the attribute's, with a `format:`
  as a compiled regex.

  WARNING: every replay of a migration history judges its constant backfills through this, and an
  applied file can't be edited. Refusing a value it accepts today refuses files that already
  passed, so the boundaries are pinned in Hologram.Migration.Value.CheckTest.
  """
  @spec value_errors(atom, any, atom, keyword) :: list({atom, {atom, any}})
  def value_errors(name, value, :enum, opts) do
    values = Keyword.fetch!(opts, :values)

    if is_atom(value) and value in values do
      []
    else
      [{name, {:values, values}}]
    end
  end

  def value_errors(name, value, type, opts) do
    if attribute_value_valid?(value, type) do
      constraint_errors(name, value, type, opts)
    else
      [{name, {:type, type}}]
    end
  end

  @doc """
  Returns the most bytes each string attribute of the given entity type may hold so that every
  unique index over it can carry the value, by attribute name. A string no unique index holds
  is absent.

  A `unique: true` string has the whole of a btree entry, and the strings of a key declared with
  unique share one (see `key_string_max_bytes/1`), whatever the key's condition. A string under
  several unique indexes takes the smallest of its bounds.
  """
  @spec unique_string_max_bytes(module) :: %{atom => pos_integer}
  def unique_string_max_bytes(entity_type) do
    unique_string_max_bytes(entity_type.__attributes__(), entity_type.__uniques__())
  end

  @doc """
  Returns the most bytes each string of the given attributes may hold so that every unique index
  over it can carry the value, given the keys declared with unique (see
  `unique_string_max_bytes/1`). Takes them as data for a model at a point in a migration's
  history, which has no compiled module to ask.

  WARNING: every replay of a migration history judges its constant backfills through this (see
  `key_string_max_bytes/1`), so a bound must never get lower.
  """
  @spec unique_string_max_bytes(list({atom, atom, keyword}), list({list(atom), keyword})) ::
          %{atom => pos_integer}
  def unique_string_max_bytes(attributes, uniques) do
    types = attribute_types(attributes)

    own_bounds =
      for {name, :string, opts} <- attributes, Keyword.get(opts, :unique) == true, into: %{} do
        {name, key_string_max_bytes([:string])}
      end

    Enum.reduce(uniques, own_bounds, fn {fields, _opts}, bounds ->
      fields
      |> key_string_bounds(types)
      |> Map.merge(bounds, fn _name, key_bound, bound -> min(key_bound, bound) end)
    end)
  end

  @doc """
  Validates the given data map against the given entity type's declared attributes.
  Returns :ok, or {:error, errors} where errors is a name-sorted list of {name, reason} pairs.
  Reasons: :required (a non-optional attribute is absent or nil), :unknown (an undeclared name), {:type, type} (a value not matching the attribute type), {:values, values} (an enum value outside the declared values), {:min, min} (a value below the declared minimum), {:max, max} (a value above the declared maximum), {:in, range} (an integer value outside the declared range), {:length, length} (a string not matching the declared exact length), {:min_length, min_length} (a string shorter than the declared minimum, or an empty string in a string attribute setting neither min_length nor length, since text needs at least 1 character by default), {:max_length, max_length} (a string longer than the declared maximum), {:format, format} (a string not matching the declared pattern), {:max_bytes, max_bytes} (a string holding more bytes than its unique index can carry, or than its share of a key's index entry).
  String lengths count Unicode code points.
  Constraint options are checked only on type-valid values - a type violation suppresses the attribute's constraint checks.
  A non-optional attribute must be present regardless of its declared default - defaults are not applied here.
  An absent or nil optional attribute is valid.
  To-one reference fields (`<name>_id`) validate alongside attributes: a non-optional reference must be present and non-nil (:required), and a present value must be an entity id ({:type, :id}).
  """
  @spec validate(module, %{atom => any}) :: :ok | {:error, list({atom, atom | {atom, any}})}
  def validate(entity_type, data) do
    attributes = entity_type.__attributes__()
    attribute_names = Enum.map(attributes, fn {name, _type, _opts} -> name end)
    references = reference_definitions(entity_type)
    reference_names = Enum.map(references, fn {field, _optional?} -> field end)
    known_names = attribute_names ++ reference_names

    unknown_errors =
      data
      |> Map.keys()
      |> Enum.reject(&(&1 in known_names))
      |> Enum.map(&{&1, :unknown})

    attribute_errors = Enum.flat_map(attributes, &attribute_data_errors(data, &1))
    reference_errors = Enum.flat_map(references, &reference_data_errors(data, &1))
    bytes_errors = unique_bytes_errors(entity_type, data)

    case Enum.sort(unknown_errors ++ attribute_errors ++ reference_errors ++ bytes_errors) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  @doc """
  Validates the given policy declaration at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (operation, spec shape, the pinned when value's shape).
  The condition and the to and via options are validated separately, at the whole-model point - they reference attributes, roles and relationships of entity types that may not be compiled yet.
  """
  @spec validate_allow!(module, Entity.operation(), T.opts()) :: :ok
  def validate_allow!(module, operation, spec) do
    validate_operation_shape!(module, operation)
    validate_opts_shape!(module, "allow", operation, spec)

    Enum.each(@policy_option_names, &validate_policy_option_value!(module, operation, spec, &1))
    validate_as_opt!(module, operation, spec)
    validate_fields_opts!(module, operation, spec)
    validate_to_opt_shape!(module, operation, spec)
    validate_when_opt_shape!(module, operation, spec)

    :ok
  end

  @doc """
  Validates the given attribute declaration at compile time.
  Returns :ok, or raises Hologram.CompileError on the first violated rule (name, type, options, enum values, bounds, default).
  """
  @spec validate_attribute!(module, atom, any, T.opts()) :: :ok
  def validate_attribute!(module, name, type, opts) do
    validate_attribute_name!(module, name)
    validate_attribute_type!(module, name, type)
    validate_attribute_opts!(module, name, opts)
    validate_attribute_values!(module, name, type, opts)
    validate_attribute_bounds!(module, name, type, opts)
    validate_attribute_in!(module, name, type, opts)
    validate_attribute_lengths!(module, name, type, opts)
    validate_attribute_format!(module, name, type, opts)
    validate_attribute_default!(module, name, type, opts)
    validate_field_collision!(module, "attribute", name, [Atom.to_string(name)])
    :ok
  end

  @doc """
  Validates the given partial changes map against the given entity type's declared attributes.
  Returns :ok, or {:error, errors} in the validate/2 shape and reason vocabulary.
  Only present pairs are validated - absence is legal in a partial map. A nil value for a non-optional attribute reports :required - a nil value for an optional attribute is valid (clearing).
  To-one reference field pairs (`<name>_id`) follow the same rules: nil is valid only for an optional relationship, and a present value must be an entity id ({:type, :id}).
  """
  @spec validate_changes(module, %{atom => any}) ::
          :ok | {:error, list({atom, atom | {atom, any}})}
  def validate_changes(entity_type, changes) do
    attributes_by_name =
      Map.new(entity_type.__attributes__(), fn {name, type, opts} -> {name, {type, opts}} end)

    references_by_field =
      entity_type
      |> reference_definitions()
      |> Map.new()

    errors =
      changes
      |> Enum.flat_map(fn {name, value} ->
        cond do
          Map.has_key?(attributes_by_name, name) ->
            {type, opts} = attributes_by_name[name]
            change_errors(name, value, type, opts)

          Map.has_key?(references_by_field, name) ->
            reference_change_errors(name, value, references_by_field[name])

          true ->
            [{name, :unknown}]
        end
      end)
      |> Kernel.++(unique_bytes_errors(entity_type, changes))
      |> Enum.sort()

    if errors == [], do: :ok, else: {:error, errors}
  end

  @doc """
  Validates the given derived field declaration at compile time, once its type and options are
  evaluated.

  Returns :ok, or raises Hologram.CompileError on the first violated rule: the name, the type (an
  attribute type, an entity type module for one row, or a one-element list wrapping one for a set),
  the options (`values:` alone, required for an enum and refused otherwise), and a field the
  declaration derives colliding with another declaration's. The type is checked for shape only - an
  entity type module may not be compiled yet while the declaring module's body is executing.
  """
  @spec validate_derived!(module, atom, any, T.opts()) :: :ok
  def validate_derived!(module, name, type, opts) do
    validate_declaration_name!(module, "derived field", name)

    if not derived_type_valid?(type) do
      valid_types = Enum.map_join(@valid_attribute_types, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "invalid type #{inspect(type)} for derived field #{inspect(name)} in #{inspect(module)} - the type of a derived field is an attribute type (#{valid_types}), an entity type module (one row) or a one-element list wrapping an entity type module (a set)"
    end

    validate_opts_shape!(module, "derived field", name, opts)
    validate_known_opts!(module, "derived field", name, opts, [:values])
    validate_derived_values!(module, name, type, opts)
    validate_field_collision!(module, "derived field", name, [Atom.to_string(name)])

    :ok
  end

  @doc """
  Validates a derived field's name written as an atom, a string or an unsigned number, where the
  declaration is expanded - before its function is read, so a bad name is reported first. Only what
  the name alone says is checked here: its type and spelling. A name written any other way, like a
  module attribute, a variable, an alias, a list, a tuple or a signed number (which quotes as a
  call), is left to `validate_derived!/4`, which checks every name once it is a value, uniqueness
  included.

  Returns :ok, or raises Hologram.CompileError located at the declaration.
  """
  @spec validate_derived_name!(Macro.t(), Macro.Env.t()) :: :ok
  def validate_derived_name!(name, env)
      when is_atom(name) or is_binary(name) or is_number(name) do
    validate_name_spelling!(env.module, "derived field", name)
  rescue
    error in Hologram.CompileError ->
      reraise Hologram.CompileError,
              [file: env.file, line: env.line, message: error.message],
              __STACKTRACE__
  end

  def validate_derived_name!(_name, _env), do: :ok

  @doc """
  Validates that the given derived field definition is no capture of a zero-arity function, which
  reads no field of the row - a derived field of an entity type is computed from its row, so such a
  function can only return a query of every row of a type or a value fixed at build time. A capture
  of a function with arguments is refused where captures are read (see `Hologram.Derived`).

  Returns :ok, or raises Hologram.CompileError located at the declaration.
  """
  @spec validate_derived_capture!(Macro.t(), Macro.t(), Macro.Env.t()) :: :ok
  def validate_derived_capture!(name, definition, env) do
    case Hologram.Derived.captured(definition) do
      {spelled, 0} ->
        raise Hologram.CompileError,
          file: env.file,
          line: env.line,
          message:
            "derived field #{Macro.to_string(name)} in #{inspect(env.module)} is a capture of #{spelled}/0, which reads no field of the row - an entity's derived field is computed from its row, so name the fields it reads: fn ... -> #{spelled}(...) end"

      _other ->
        :ok
    end
  end

  @doc """
  Validates that the arguments of every derived field's function in the given module name its
  fields - attributes, system attributes, reference fields, relationships, inverses and other derived
  fields - and that none names its own field. Run once the module body is evaluated, since a field a
  function reads may be declared below it.

  Returns :ok, or raises Hologram.CompileError located at the derived field's declaration.
  """
  @spec validate_derived_heads!(module) :: :ok
  def validate_derived_heads!(module) do
    field_names = field_names(module)

    locations =
      module
      |> Module.get_attribute(:__derived_locations__)
      |> Map.new()

    module
    |> Module.get_attribute(:__derived_bodies__)
    |> Enum.reverse()
    |> Enum.each(fn {name, args, _body} ->
      location = Map.fetch!(locations, name)

      Hologram.Derived.validate_head!(module, name, args, field_names, location)
    end)
  end

  @doc """
  Validates the given data model as a whole, taking the list of all compiled entity type modules.

  Returns :ok, or raises Hologram.CompileError listing every relationship whose target is not an entity type module, and every inverse that does not reverse a stored relationship of its related type pointing back - one naming a relationship the related type does not declare, one naming an inverse the related type declares, one naming a relationship pointing at another type, a single inverse of a to-many, a single inverse of a to-one that is not unique - and every to-many, stored or inverse, whose order names what the related type cannot be sorted by. Each line starts with the file and line the relationship is declared on, for every entity type declared with the entity macro.
  This check is possible only after all entity type modules are compiled - relationship declarations verify the type shape alone, and refuse the role grant store as a stored target by name, because the target module may not be compiled yet while the declaring module's body is executing.
  """
  @spec validate_model!(list(module)) :: :ok
  def validate_model!(entity_types) do
    # Sorted by type and relationship only, so the lines about one relationship keep the order its
    # checks run in.
    violations =
      entity_types
      |> Enum.flat_map(&relationship_violations/1)
      |> Enum.sort_by(fn {entity_type, name, _description} -> {entity_type, name} end)

    if violations != [] do
      descriptions =
        Enum.map_join(violations, "\n", fn {entity_type, name, description} ->
          "  * #{declaration_location(entity_type, name)}#{description}"
        end)

      raise Hologram.CompileError, message: "invalid data model:\n#{descriptions}"
    end

    :ok
  end

  @doc """
  Validates the given relationship declaration at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (name, type shape, options, target).
  The type is checked for shape only (an entity type module or a one-element list wrapping one) - whether it names an actual entity type module is not verified here, because the target module may not be compiled yet while the declaring module's body is executing.
  For the same reason an inverse's inverse option and a to-many's sort option are checked for shape only.
  One target is refused by name: a stored relationship, to-one or to-many, can't target the role grant store. An inverse of one of its relationships can.
  """
  @spec validate_relationship!(module, atom, any, T.opts()) :: :ok
  def validate_relationship!(module, name, type, opts) do
    validate_relationship_name!(module, name)
    validate_relationship_type!(module, name, type)
    validate_relationship_opts!(module, name, opts)
    validate_relationship_target!(module, name, type, opts)
    validate_inverse_opts!(module, name, opts)
    validate_sort_opt!(module, name, type, opts)
    validate_unique_relationship!(module, name, type, opts)

    validate_field_collision!(
      module,
      "relationship",
      name,
      relationship_field_names(name, type, opts)
    )

    :ok
  end

  @doc """
  Validates the given role declaration at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (name, option keys, creator and scope options).
  The extends option is checked separately, because its targets may be declared further down the module body.
  """
  @spec validate_role!(module, atom, T.opts()) :: :ok
  def validate_role!(module, name, opts) do
    validate_role_name!(module, name)
    validate_role_opts!(module, name, opts)
    :ok
  end

  @doc """
  Validates the role declarations of the given module as a whole, after its body has executed.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (extends option shape, repeated extends targets, extends targets, extension cycles).
  Role extension is checked here rather than per declaration, so that a role can extend one declared further down the module body.
  """
  @spec validate_roles!(module) :: :ok
  def validate_roles!(module) do
    roles =
      module
      |> Module.get_attribute(:__roles__)
      |> Enum.sort()

    # The MERGED roles are the graph - a cycle is a property of the composed picture. The RAW
    # declarations are what the messages read, because only they know which module wrote which
    # extends target; a merged entry has lost that.
    declarations =
      module
      |> Module.get_attribute(:__role_declarations__)
      |> Enum.reverse()

    declared_names = Enum.map(roles, fn {name, _opts} -> name end)

    Enum.each(declarations, fn {name, opts, source} ->
      validate_extends_opt!(module, name, opts, declared_names, source)
    end)

    validate_role_extension_cycles!(module, roles, declarations)

    :ok
  end

  @doc """
  Returns why a row of the user entity type can't be deleted, and what to do instead.
  """
  @spec user_delete_explanation() :: String.t()
  def user_delete_explanation do
    "deleting users is not supported yet. To close an account, overwrite its personal fields with DB.update, revoke the roles the user holds with Auth.revoke_role and log out each of their sessions with delete_user_id"
  end

  @doc """
  Returns the message that refuses deleting a row of the given user entity type. It names no row, so
  it says nothing about whether one exists.
  """
  # WARNING: must match the message of the client's DB.delete (elixir/hologram/db.mjs).
  @spec user_delete_message(module) :: String.t()
  def user_delete_message(user_entity_type) do
    "cannot delete #{inspect(user_entity_type)} - #{user_delete_explanation()}"
  end

  @doc """
  Validates that entities of the given type can be deleted.

  Returns :ok, or raises Hologram.MisuseError for the user entity type.
  """
  @spec validate_deletable!(module) :: :ok
  def validate_deletable!(entity_type) do
    if Reflection.user_entity?(entity_type) do
      raise MisuseError, user_delete_message(entity_type)
    end

    :ok
  end

  @doc """
  Validates that entities of the given type are written through the general write surface.

  Returns :ok, or raises Hologram.MisuseError for entity types the framework writes itself.
  """
  @spec validate_writable!(module) :: :ok
  def validate_writable!(Hologram.Auth.RoleGrant) do
    raise MisuseError, "role grants are written only through grant_role/revoke_role"
  end

  def validate_writable!(_entity_type), do: :ok

  @doc """
  Validates the options given to the use Hologram.Job directive at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (options shape, option keys,
  a :max_attempts that is not a positive integer literal, a :max_concurrency that is not :per_node
  alone with a positive integer literal, a :timeout that is not a positive integer literal within the
  longest limit).
  """
  @spec validate_use_job_opts!(module, T.opts()) :: :ok
  def validate_use_job_opts!(module, opts) do
    if not Keyword.keyword?(opts) do
      raise Hologram.CompileError,
        message:
          "invalid options #{inspect(opts)} for use Hologram.Job in #{inspect(module)} - options must be a keyword list"
    end

    # The options are the use line's code, unevaluated: an integer literal is an integer here, and a
    # negative one is a call to -, so the guard refuses it with every other non-integer.
    Enum.each(opts, fn
      {:max_attempts, value} when is_integer(value) and value > 0 ->
        :ok

      {:max_attempts, value} ->
        raise Hologram.CompileError,
          message:
            "invalid max_attempts #{Macro.to_string(value)} for use Hologram.Job in #{inspect(module)} - it must be a positive integer, written as a literal"

      {:max_concurrency, [per_node: value]} when is_integer(value) and value > 0 ->
        :ok

      {:max_concurrency, value} ->
        raise Hologram.CompileError,
          message:
            "invalid max_concurrency #{Macro.to_string(value)} for use Hologram.Job in #{inspect(module)} - it must be written as [per_node: 2], with a positive integer literal"

      {:timeout, value} when is_integer(value) and value > 0 and value <= @max_job_timeout_ms ->
        :ok

      {:timeout, value} ->
        raise Hologram.CompileError,
          message:
            "invalid timeout #{Macro.to_string(value)} for use Hologram.Job in #{inspect(module)} - it must be a positive integer of milliseconds, at most #{@max_job_timeout_ms}, written as a literal"

      {key, _value} ->
        raise Hologram.CompileError,
          message:
            "unknown option #{inspect(key)} for use Hologram.Job in #{inspect(module)} - use Hologram.Job takes only :max_attempts, :max_concurrency and :timeout"
    end)

    :ok
  end

  @doc """
  Validates the keys the given module declares with unique. Run once the module body is evaluated,
  since a key may name fields declared below it.

  Returns :ok, or raises Hologram.CompileError located at the first declaration that is not a list
  of 2 to 32 distinct attribute and to-one relationship names, whose condition names a field
  outside the key, that repeats the fields of an earlier one in any order whatever their
  conditions, or that names a string whose default holds more bytes than the key's index entry
  leaves it.
  """
  @spec validate_uniques!(module) :: :ok
  def validate_uniques!(module) do
    declarations =
      module
      |> Module.get_attribute(:__uniques__)
      |> Enum.reverse()

    declarations
    |> Enum.with_index()
    |> Enum.each(fn {{fields, opts, location}, index} ->
      earlier =
        declarations
        |> Enum.take(index)
        |> Enum.map(fn {earlier_fields, _opts, _location} -> earlier_fields end)

      validate_unique_shape!(module, fields, location)
      Enum.each(fields, &validate_unique_field!(module, fields, &1, location))
      validate_unique_condition!(module, fields, opts, location)
      validate_unique_repeat!(module, fields, earlier, location)
      validate_unique_defaults!(module, fields, location)
    end)

    :ok
  end

  @doc """
  Validates the options given to the use Hologram.Entity directive at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (module name, options shape, option keys, sync mode option, user option).
  """
  @spec validate_use_opts!(module, T.opts()) :: :ok
  def validate_use_opts!(module, opts) do
    validate_module_name!(module)

    if not Keyword.keyword?(opts) do
      raise Hologram.CompileError,
        message:
          "invalid options #{inspect(opts)} for use Hologram.Entity in #{inspect(module)} - options must be a keyword list"
    end

    validate_use_opt_keys!(module, opts)
    validate_sync_mode_opt!(module, opts)
    validate_user_opt!(module, opts)

    :ok
  end

  @doc """
  Validates the module with the use Hologram.Policy directive at compile time.

  Returns :ok, or raises Hologram.CompileError if the module name is not an Elixir alias.
  """
  @spec validate_use_policy!(module) :: :ok
  def validate_use_policy!(module) do
    validate_module_alias!(module, "policy", "policies", "MyApp.Policies.Editable")
  end

  @doc """
  Validates the options given to the use Hologram.Role directive at compile time.

  Returns :ok, or raises Hologram.CompileError on the first violated rule (module name, options shape, option keys).
  """
  @spec validate_use_role_opts!(module, T.opts()) :: :ok
  def validate_use_role_opts!(module, opts) do
    validate_module_alias!(module, "global role", "global roles", "MyApp.Admin")

    if not Keyword.keyword?(opts) do
      raise Hologram.CompileError,
        message:
          "invalid options #{inspect(opts)} for use Hologram.Role in #{inspect(module)} - options must be a keyword list"
    end

    Enum.each(opts, fn {key, _value} ->
      if key not in @valid_use_role_opts do
        valid_opts = Enum.map_join(@valid_use_role_opts, ", ", &inspect/1)

        raise Hologram.CompileError,
          message:
            "unknown option #{inspect(key)} for use Hologram.Role in #{inspect(module)} - valid options are: #{valid_opts}"
      end
    end)

    :ok
  end

  @doc """
  Builds the description of a single violation reported by validate/2 - one line naming the attribute or reference, the expectation, and the received value, in the bulleted form error_message/3 renders.
  """
  @spec violation_description(module, %{atom => any}, {atom, atom | {atom, any}}) :: String.t()
  def violation_description(entity_type, data, error) do
    violation_line(reference_field_names(entity_type), data, error)
  end

  defp attribute_data_errors(data, {name, type, opts}) do
    optional? = Keyword.get(opts, :optional) == true

    case Map.fetch(data, name) do
      {:ok, nil} ->
        if optional?, do: [], else: [{name, :required}]

      {:ok, value} ->
        value_errors(name, value, type, opts)

      :error ->
        if optional?, do: [], else: [{name, :required}]
    end
  end

  defp attribute_types(attributes) do
    Map.new(attributes, fn {name, type, _opts} -> {name, type} end)
  end

  defp bound_errors(name, value, type, opts) do
    Enum.flat_map([:min, :max], &bound_key_errors(name, value, type, opts, &1))
  end

  defp bound_key_errors(name, value, type, opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, bound} ->
        if bound_satisfied?(value, bound, key, type), do: [], else: [{name, {key, bound}}]

      :error ->
        []
    end
  end

  defp bound_requirement(:float), do: "must be a number"

  defp bound_requirement(type), do: "must match the attribute type #{inspect(type)}"

  defp bound_satisfied?(value, bound, :min, type), do: bounds_ordered?(bound, value, type)

  defp bound_satisfied?(value, bound, :max, type), do: bounds_ordered?(value, bound, type)

  defp bound_value_valid?(value, :float), do: is_number(value)

  defp bound_value_valid?(value, type), do: attribute_value_valid?(value, type, [])

  defp bounds_ordered?(min, max, :date), do: Date.compare(min, max) != :gt

  defp bounds_ordered?(min, max, :datetime), do: DateTime.compare(min, max) != :gt

  defp bounds_ordered?(min, max, :time), do: Time.compare(min, max) != :gt

  defp bounds_ordered?(min, max, _type), do: min <= max

  # Rotates the cycle to start at its alphabetically first role, so that the same cycle
  # is always reported with the same hop order regardless of where the traversal entered it.
  defp canonicalize_role_cycle(cycle) do
    start_index =
      cycle
      |> Enum.with_index()
      |> Enum.min_by(fn {name, _index} -> name end)
      |> elem(1)

    {hops_before_start, hops_from_start} = Enum.split(cycle, start_index)
    hops_from_start ++ hops_before_start
  end

  defp characters(1), do: "1 character"

  defp characters(count), do: "#{count} characters"

  defp change_errors(name, nil, _type, opts) do
    if Keyword.get(opts, :optional) == true, do: [], else: [{name, :required}]
  end

  defp change_errors(name, value, type, opts), do: value_errors(name, value, type, opts)

  defp constraint_errors(name, value, type, declared_opts) do
    opts = effective_opts(type, declared_opts)

    bound_errors(name, value, type, opts) ++
      in_errors(name, value, opts) ++
      length_errors(name, value, opts) ++
      format_errors(name, value, opts)
  end

  defp declared_fields(module) do
    derived_fields =
      module
      |> Module.get_attribute(:__derived__)
      |> Enum.map(fn {name, _type, _opts} ->
        {Atom.to_string(name), "derived field #{inspect(name)}"}
      end)

    attribute_fields =
      module
      |> Module.get_attribute(:__attributes__)
      |> Enum.map(fn {name, _type, _opts} ->
        {Atom.to_string(name), "attribute #{inspect(name)}"}
      end)

    relationship_fields =
      module
      |> declared_relationships()
      |> Enum.flat_map(fn {name, type, opts} ->
        name
        |> relationship_field_names(type, opts)
        |> Enum.map(&{&1, "relationship #{inspect(name)}"})
      end)

    attribute_fields ++ relationship_fields ++ derived_fields
  end

  # Stored and inverse relationships alike - every one is a field and a name of the entity.
  defp declared_relationships(module) do
    Module.get_attribute(module, :__relationships__) ++
      Module.get_attribute(module, :__inverse_relationships__)
  end

  # Where a relationship is declared, as a compile error spells it - nothing for a type the macro
  # did not build, which records no lines.
  defp declaration_location(entity_type, name) do
    locations = entity_type.__relationship_locations__()

    case Map.fetch(locations, name) do
      {:ok, {file, line}} -> "#{Path.relative_to_cwd(file)}:#{line}: "
      :error -> ""
    end
  end

  defp derived_type_valid?(type),
    do: type in @valid_attribute_types or relationship_type_valid?(type)

  defp describe_role_cycle([first_name | _later_hops] = cycle, declarations, module) do
    # Each hop is paired with the hop it extends: the cycle rotated by one, so the last hop's
    # target wraps back to the first.
    targets = Enum.slide(cycle, 0, length(cycle) - 1)

    hops =
      cycle
      |> Enum.zip(targets)
      |> Enum.map_join(" -> ", &describe_role_cycle_hop(&1, declarations, module))

    "  * #{hops} -> #{inspect(first_name)}"
  end

  # A hop is annotated with the policies whose declaration of it carries the extends target the
  # cycle follows next - so a cycle no single module commits still names the files that formed it.
  # A hop the entity type declared itself reads unannotated, as it always did.
  defp describe_role_cycle_hop({name, target}, declarations, module) do
    sources =
      declarations
      |> Enum.filter(fn {declared_name, opts, _source} ->
        declared_name == name and target in List.wrap(opts[:extends])
      end)
      |> Enum.map(fn {_name, _opts, source} -> source end)
      |> Enum.uniq()

    case sources -- [module] do
      [] -> inspect(name)
      policies -> "#{inspect(name)} (from #{Enum.map_join(policies, ", ", &inspect/1)})"
    end
  end

  defp extends_value_valid?(value) when is_atom(value) and not is_nil(value), do: true

  defp extends_value_valid?([_first_target | _later_targets] = value),
    do: Enum.all?(value, &is_atom/1)

  defp extends_value_valid?(_value), do: false

  # Depth-first traversal over role extension edges. The path holds the roles visited on the way
  # to the current one (most recent first) - reaching a role already on the path closes a cycle.
  # Fully explored roles are marked visited and never re-entered, so each cycle is reported once.
  defp find_role_extension_cycles(name, path, edges, {cycles, visited}) do
    if MapSet.member?(visited, name) do
      {cycles, visited}
    else
      {cycles, visited} =
        edges
        |> Map.get(name, [])
        |> Enum.reduce({cycles, visited}, fn target, acc ->
          follow_role_extension_edge(name, target, path, edges, acc)
        end)

      {cycles, MapSet.put(visited, name)}
    end
  end

  # Every field a derived field's function may name - the fields the module's declarations derive,
  # read while its body is still being evaluated, and the system attributes every entity type
  # carries.
  defp field_names(module) do
    declared_names =
      module
      |> declared_fields()
      |> Enum.map(fn {field_name, _declaration} -> field_name end)

    Enum.map(@reserved_names, &Atom.to_string/1) ++ declared_names
  end

  # The first target that appears earlier in the list, nil when every target appears once.
  defp first_repeated_target(targets) do
    scan =
      targets
      |> List.wrap()
      |> Enum.reduce_while(MapSet.new(), fn target, seen ->
        if MapSet.member?(seen, target) do
          {:halt, {:repeated, target}}
        else
          {:cont, MapSet.put(seen, target)}
        end
      end)

    case scan do
      {:repeated, target} -> target
      _seen -> nil
    end
  end

  # Closes a cycle when the target is already on the path, descends into the target otherwise.
  defp follow_role_extension_edge(name, target, path, edges, {cycles, visited}) do
    new_path = [name | path]

    if target in new_path do
      {hops_beyond_target, [target_hop | _earlier_hops]} =
        Enum.split_while(new_path, &(&1 != target))

      cycle = [target_hop | Enum.reverse(hops_beyond_target)]

      {[cycle | cycles], visited}
    else
      find_role_extension_cycles(target, new_path, edges, {cycles, visited})
    end
  end

  defp format_errors(name, value, opts) do
    case Keyword.fetch(opts, :format) do
      {:ok, regex} ->
        if Regex.match?(regex, value), do: [], else: [{name, {:format, regex}}]

      :error ->
        []
    end
  end

  defp in_errors(name, value, opts) do
    case Keyword.fetch(opts, :in) do
      {:ok, range} ->
        if value in range, do: [], else: [{name, {:in, range}}]

      :error ->
        []
    end
  end

  # The relationship an inverse reverses, judged on the related type, compiled by now: there,
  # stored, pointing back, and for a single inverse a unique to-one.
  defp inverse_forward_violation(entity_type, name, type, opts, target) do
    forward = Keyword.fetch!(opts, :inverse)

    description =
      "relationship #{inspect(name)} in #{inspect(entity_type)} is the inverse of #{inspect(forward)}"

    case List.keyfind(target.__relationships__(), forward, 0) do
      nil ->
        unknown_forward_violation(description, forward, target)

      {_forward, forward_type, forward_opts} ->
        forward_target = relationship_target(forward_type)

        cond do
          forward_target != entity_type ->
            "#{description}, which points at #{inspect(forward_target)} in #{inspect(target)}, not at #{inspect(entity_type)}"

          is_list(type) ->
            nil

          is_list(forward_type) ->
            "#{description}, which is to-many in #{inspect(target)} - declare it as [#{inspect(target)}]"

          Keyword.get(forward_opts, :unique) != true ->
            "#{description}, which is not unique in #{inspect(target)} - declare it as [#{inspect(target)}], or make #{inspect(target)}'s #{forward} unique: true"

          true ->
            nil
        end
    end
  end

  defp inverse_violations(entity_type) do
    Enum.flat_map(entity_type.__inverse_relationships__(), fn {name, type, opts} ->
      target = relationship_target(type)

      descriptions =
        if Reflection.entity?(target) do
          [
            inverse_forward_violation(entity_type, name, type, opts, target),
            sort_violation(entity_type, name, opts, target)
          ]
        else
          [target_violation(entity_type, name, target)]
        end

      for description <- descriptions, description != nil, do: {entity_type, name, description}
    end)
  end

  # The share of one btree entry each string of the given key may fill, by name - empty for a
  # key over no string.
  defp key_string_bounds(fields, types) do
    # A field that is no attribute is a to-one
    key_types = Enum.map(fields, &Map.get(types, &1, :reference))
    max_bytes = key_string_max_bytes(key_types)

    for {name, :string} <- Enum.zip(fields, key_types), into: %{}, do: {name, max_bytes}
  end

  defp length_errors(name, value, opts) do
    case Keyword.take(opts, [:length, :min_length, :max_length]) do
      [] ->
        []

      # The default minimum alone, which every otherwise unbounded string gets: only the empty
      # string is shorter, so the value's code points needn't be listed to answer it.
      [min_length: 1] ->
        if value == "", do: [{name, {:min_length, 1}}], else: []

      length_opts ->
        count = length(String.codepoints(value))
        Enum.flat_map(length_opts, &length_key_errors(name, count, &1))
    end
  end

  defp length_key_errors(name, count, {key, bound}) do
    if length_satisfied?(count, key, bound), do: [], else: [{name, {key, bound}}]
  end

  defp length_satisfied?(count, :length, bound), do: count == bound

  defp length_satisfied?(count, :min_length, bound), do: count >= bound

  defp length_satisfied?(count, :max_length, bound), do: count <= bound

  @spec raise_invalid_unique!(module, any, String.t(), {String.t(), pos_integer}) :: no_return
  defp raise_invalid_unique!(module, fields, reason, {file, line}) do
    raise Hologram.CompileError,
      file: file,
      line: line,
      message:
        "invalid unique #{QueryExpression.source_names(fields)} in #{inspect(module)} - #{reason}"
  end

  defp raise_sort_misplaced!(module, name) do
    raise Hologram.CompileError,
      message:
        "invalid sort option for relationship #{inspect(name)} in #{inspect(module)} - sort applies to a to-many relationship"
  end

  defp reference_change_errors(field, nil, optional?) do
    if optional?, do: [], else: [{field, :required}]
  end

  defp reference_change_errors(field, value, _optional?) do
    if attribute_value_valid?(value, :id), do: [], else: [{field, {:type, :id}}]
  end

  defp reference_data_errors(data, {field, optional?}) do
    case Map.fetch(data, field) do
      {:ok, nil} ->
        if optional?, do: [], else: [{field, :required}]

      {:ok, value} ->
        if attribute_value_valid?(value, :id), do: [], else: [{field, {:type, :id}}]

      :error ->
        if optional?, do: [], else: [{field, :required}]
    end
  end

  defp reference_definitions(entity_type) do
    entity_type.__relationships__()
    |> Enum.reject(fn {_name, type, _opts} -> is_list(type) end)
    |> Enum.map(fn {name, _type, opts} ->
      {String.to_existing_atom("#{name}_id"), Keyword.get(opts, :optional) == true}
    end)
  end

  defp reference_field_names(entity_type) do
    entity_type
    |> reference_definitions()
    |> Enum.map(fn {field, _optional?} -> field end)
  end

  # An inverse stores nothing on the row, so it derives the one field its rows are embedded in,
  # whatever its cardinality.
  defp relationship_field_names(name, type, opts) do
    if is_list(type) or Keyword.has_key?(opts, :inverse) do
      [Atom.to_string(name)]
    else
      [Atom.to_string(name), "#{name}_id"]
    end
  end

  defp relationship_target([target]), do: target

  defp relationship_target(target), do: target

  defp relationship_target_violations(entity_type) do
    entity_type.__relationships__()
    |> Enum.map(fn {name, type, _opts} -> {name, relationship_target(type)} end)
    |> Enum.reject(fn {_name, target} -> Reflection.entity?(target) end)
    |> Enum.map(fn {name, target} ->
      {entity_type, name, target_violation(entity_type, name, target)}
    end)
  end

  defp relationship_violations(entity_type) do
    relationship_target_violations(entity_type) ++
      stored_sort_violations(entity_type) ++ inverse_violations(entity_type)
  end

  defp relationship_type_valid?(type) when is_atom(type), do: Reflection.alias?(type)

  defp relationship_type_valid?([type]), do: Reflection.alias?(type)

  defp relationship_type_valid?(_type), do: false

  defp role_extension_edges(roles) do
    Map.new(roles, fn {name, opts} -> {name, List.wrap(Keyword.get(opts, :extends, []))} end)
  end

  # Only a string under a unique index carries the bound - it is the index's, not the type's, and
  # it is checked in bytes, not code points, because that is what the index stores. Asked of the
  # values that are strings at all: a type violation is reported alone.
  defp unique_bytes_errors(entity_type, data) do
    for {name, max_bytes} <- unique_string_max_bytes(entity_type),
        value = Map.get(data, name),
        attribute_value_valid?(value, :string),
        byte_size(value) > max_bytes do
      {name, {:max_bytes, max_bytes}}
    end
  end

  defp unique_count_refusal([]), do: "a key names two or more fields"

  defp unique_count_refusal([_field]) do
    "a single field is unique through its own option, unique: true on the attribute or the relationship"
  end

  defp unique_count_refusal(fields) when length(fields) > @unique_key_max_fields do
    "a key names at most #{@unique_key_max_fields} fields, the most an index holds"
  end

  defp unique_count_refusal(_fields), do: nil

  # What the given name is in the module, as far as a key cares.
  defp unique_field_kind(module, field) do
    names = fn attribute ->
      module
      |> Module.get_attribute(attribute)
      |> Enum.map(&elem(&1, 0))
    end

    stored =
      module
      |> Module.get_attribute(:__relationships__)
      |> Enum.find(&(elem(&1, 0) == field))

    cond do
      unique_framework_field?(module, field) -> :system
      field in names.(:__attributes__) -> :column
      match?({_name, [_target], _opts}, stored) -> :to_many
      stored != nil -> :column
      field in names.(:__inverse_relationships__) -> :inverse
      field in names.(:__derived__) -> :derived
      referenced = unique_referenced_relationship(module, field) -> {:reference, referenced}
      true -> :unknown
    end
  end

  defp unique_field_refusal(_module, _field, :column), do: nil

  defp unique_field_refusal(_module, field, :to_many),
    do: "#{inspect(field)} is a to-many relationship, which holds no reference a row could repeat"

  defp unique_field_refusal(_module, field, :inverse),
    do: "#{inspect(field)} is an inverse relationship, which stores nothing of its own"

  defp unique_field_refusal(_module, field, :system),
    do: "#{inspect(field)} is managed by the framework"

  defp unique_field_refusal(_module, field, :derived),
    do: "#{inspect(field)} is a derived field, which has no column"

  defp unique_field_refusal(_module, field, {:reference, referenced}) do
    "#{inspect(field)} is the reference field of relationship #{inspect(referenced)} - name the relationship, #{referenced}"
  end

  defp unique_field_refusal(module, field, :unknown),
    do: "#{inspect(field)} is not an attribute or a to-one relationship of #{inspect(module)}"

  # The system attributes, and a job's actor and its kind, attempt, failure record, due time
  # and status - declared like any field, and set by the framework alone: construction refuses
  # them by name, so no write of the app's could ever choose the value a key over one would compare.
  defp unique_framework_field?(module, field) do
    field in @reserved_names or
      (Module.defines?(module, {:__is_hologram_job__, 0}) and
         field in Hologram.Job.framework_field_names())
  end

  # The stored to-one whose reference field the given name spells, nil when there is none.
  defp unique_referenced_relationship(module, field) do
    module
    |> Module.get_attribute(:__relationships__)
    |> Enum.find_value(fn {name, type, _opts} ->
      if not is_list(type) and Atom.to_string(field) == "#{name}_id", do: name
    end)
  end

  defp unknown_forward_violation(description, forward, target) do
    inverse_names = Enum.map(target.__inverse_relationships__(), &elem(&1, 0))

    if forward in inverse_names do
      "#{description}, which is itself an inverse in #{inspect(target)} - an inverse reverses a stored relationship"
    else
      relationship_names = Enum.map(target.__relationships__(), &elem(&1, 0))

      declared =
        case relationship_names do
          [] -> "it declares none"
          names -> "its relationships are: #{Enum.map_join(names, ", ", &inspect/1)}"
        end

      "#{description}, which #{inspect(target)} does not declare - #{declared}"
    end
  end

  defp validate_attribute_bounds!(module, name, type, opts) do
    Enum.each([:min, :max], &validate_bound_opt!(module, name, type, opts, &1))
    validate_bounds_order!(module, name, type, opts)
  end

  defp validate_attribute_default!(module, name, type, opts) do
    case Keyword.fetch(opts, :default) do
      {:ok, value} ->
        validate_unique_default!(module, name, opts, value)
        validate_default_value!(module, name, type, opts, value)

      :error ->
        :ok
    end
  end

  defp validate_attribute_format!(module, name, type, opts) do
    case Keyword.fetch(opts, :format) do
      {:ok, _value} when type != :string ->
        raise Hologram.CompileError,
          message:
            "format option not allowed for attribute #{inspect(name)} in #{inspect(module)} - the format option applies only to string attributes"

      {:ok, value} ->
        if not is_struct(value, Regex) do
          raise Hologram.CompileError,
            message:
              "invalid format option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the format option must be a Regex"
        end

      :error ->
        :ok
    end
  end

  defp validate_attribute_in!(module, name, type, opts) do
    case Keyword.fetch(opts, :in) do
      {:ok, _value} when type != :integer ->
        raise Hologram.CompileError,
          message:
            "in option not allowed for attribute #{inspect(name)} in #{inspect(module)} - the in option applies only to integer attributes"

      {:ok, value} ->
        validate_in_conflict!(module, name, opts)
        validate_in_range!(module, name, value)

      :error ->
        :ok
    end
  end

  defp validate_attribute_lengths!(module, name, type, opts) do
    Enum.each(
      [:length, :min_length, :max_length],
      &validate_length_opt!(module, name, type, opts, &1)
    )

    validate_length_conflict!(module, name, opts)
    validate_lengths_order!(module, name, opts)
    validate_max_length_room!(module, name, opts)
  end

  defp validate_attribute_name!(module, name) do
    validate_declaration_name!(module, "attribute", name)
  end

  defp validate_attribute_opts!(module, name, opts) do
    validate_opts_shape!(module, "attribute", name, opts)
    validate_known_opts!(module, "attribute", name, opts, @valid_attribute_opts)
    validate_optional_opt!(module, "attribute", name, opts)
    validate_server_only_opt!(module, name, opts)
    validate_unique_opt!(module, "attribute", name, opts)
  end

  defp validate_attribute_type!(module, name, type) do
    if type not in @valid_attribute_types do
      valid_types = Enum.map_join(@valid_attribute_types, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "invalid type #{inspect(type)} for attribute #{inspect(name)} in #{inspect(module)} - valid attribute types are: #{valid_types}"
    end
  end

  defp validate_attribute_values!(module, name, :enum, opts) do
    case Keyword.fetch(opts, :values) do
      {:ok, values} ->
        validate_enum_values!(module, "attribute", name, values)

      :error ->
        raise Hologram.CompileError,
          message:
            "missing values option for enum attribute #{inspect(name)} in #{inspect(module)} - enum attributes require a values option with a non-empty list of unique non-nil atoms"
    end
  end

  defp validate_attribute_values!(module, name, _type, opts) do
    if Keyword.has_key?(opts, :values) do
      raise Hologram.CompileError,
        message:
          "values option not allowed for attribute #{inspect(name)} in #{inspect(module)} - the values option applies only to enum attributes"
    end
  end

  defp validate_bound_opt!(module, name, type, opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, _value} when type not in @bounded_attribute_types ->
        raise Hologram.CompileError,
          message:
            "#{key} option not allowed for attribute #{inspect(name)} in #{inspect(module)} - min and max options apply only to integer, float, date, datetime and time attributes"

      {:ok, value} ->
        if not bound_value_valid?(value, type) do
          raise Hologram.CompileError,
            message:
              "invalid #{key} option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the #{key} option #{bound_requirement(type)}"
        end

      :error ->
        :ok
    end
  end

  defp validate_bounds_order!(module, name, type, opts) do
    min = Keyword.get(opts, :min)
    max = Keyword.get(opts, :max)

    if min != nil and max != nil and not bounds_ordered?(min, max, type) do
      raise Hologram.CompileError,
        message:
          "conflicting min and max options for attribute #{inspect(name)} in #{inspect(module)} - min #{inspect(min)} must be less than or equal to max #{inspect(max)}"
    end

    :ok
  end

  defp validate_declaration_name!(module, kind, name) do
    validate_name_spelling!(module, kind, name)
    validate_name_uniqueness!(module, kind, name)
  end

  # What can be said of a name from the name alone, without the declarations beside it - so the
  # derived macro can say it before it reads the field's function (see validate_derived_name!/2).
  defp validate_name_spelling!(module, kind, name) do
    validate_name_type!(module, kind, name)

    if name in @reserved_names do
      reserved_names = Enum.map_join(@reserved_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "reserved name #{inspect(name)} used for #{kind} in #{inspect(module)} - system attributes #{reserved_names} are managed automatically and can't be declared"
    end

    # The one field every entity struct carries that no declaration puts there.
    if name == :__meta__ do
      raise Hologram.CompileError,
        message:
          "reserved name #{inspect(name)} used for #{kind} in #{inspect(module)} - it holds the framework's own metadata on every entity struct and can't be declared"
    end

    # The seam every physical name the framework derives carries - the sort-key companion
    # `<attribute>_$sort`, the revisions column `$revisions`, the index and constraint names. It is
    # what lets a declaration take any word at all without colliding with one of ours, and that
    # holds only while nothing declared can spell it. Refused here rather than where the collision
    # would be found: the mapper derives names at boot, so the same mistake caught there takes the
    # supervision tree down naming neither the module nor the declaration.
    carries_seam? =
      name
      |> Atom.to_string()
      |> String.contains?("$")

    if carries_seam? do
      raise Hologram.CompileError,
        message:
          "invalid name #{inspect(name)} used for #{kind} in #{inspect(module)} - $ is reserved for the physical names the framework derives, so a declared name can't contain it"
    end

    validate_name_underscores!(module, kind, name)
  end

  defp validate_default_constraints!(_module, _name, _type, _opts, nil), do: :ok

  defp validate_default_constraints!(module, name, type, opts, value) do
    case constraint_errors(name, value, type, opts) do
      [] ->
        :ok

      [{_name, {kind, constraint} = reason} | _rest] ->
        raise Hologram.CompileError,
          message:
            "invalid default value #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the default value doesn't satisfy the #{kind} option #{inspect(constraint)}#{default_min_length_hint(reason, opts)}"
    end
  end

  defp validate_default_value!(module, name, :enum, opts, value) do
    if not attribute_value_valid?(value, :enum, opts) do
      raise Hologram.CompileError,
        message:
          "invalid default value #{inspect(value)} for enum attribute #{inspect(name)} in #{inspect(module)} - the default value must be one of the declared values or nil when the attribute is optional"
    end
  end

  defp validate_default_value!(module, name, type, opts, value) do
    if not attribute_value_valid?(value, type, opts) do
      raise Hologram.CompileError,
        message:
          "invalid default value #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the default value must match the attribute type #{inspect(type)}"
    end

    validate_default_constraints!(module, name, type, opts, value)
  end

  defp validate_derived_values!(module, name, :enum, opts) do
    case Keyword.fetch(opts, :values) do
      {:ok, values} ->
        validate_enum_values!(module, "derived field", name, values)

      :error ->
        raise Hologram.CompileError,
          message:
            "missing values option for enum derived field #{inspect(name)} in #{inspect(module)} - an enum derived field names its values, bracketed before the function: derived #{inspect(name)}, :enum, [values: [...]], fn ... end"
    end
  end

  defp validate_derived_values!(module, name, _type, opts) do
    if Keyword.has_key?(opts, :values) do
      raise Hologram.CompileError,
        message:
          "values option not allowed for derived field #{inspect(name)} in #{inspect(module)} - the values option applies only to enum derived fields"
    end
  end

  # PostgreSQL refuses an enum label past 63 bytes with an error that doesn't say what the label is
  # for, so it's checked here first.
  defp validate_enum_label_length!(module, kind, value) do
    label = Codec.encode(value, :enum)
    label_size = byte_size(label)

    if label_size > @max_enum_label_bytes do
      raise Hologram.CompileError,
        message:
          "#{kind} #{inspect(value)} in #{inspect(module)} is too long to store (#{label_size} bytes, limit #{@max_enum_label_bytes}) - shorten it"
    end
  end

  # Stored enum labels distinguish modules from plain atoms by their first character, so a
  # plain atom starting uppercase would decode back as a module.
  defp validate_lowercase_atom!(module, kind, value) do
    label = Codec.encode(value, :enum)

    if not Reflection.alias?(value) and not String.match?(label, ~r/^[a-z_]/) do
      raise Hologram.CompileError,
        message:
          "invalid #{kind} #{inspect(value)} in #{inspect(module)} - #{kind}s that are not modules must begin with a lowercase letter or an underscore"
    end
  end

  defp validate_enum_values!(module, kind, name, values) do
    valid =
      is_list(values) and values != [] and
        Enum.all?(values, &(is_atom(&1) and not is_nil(&1))) and
        values == Enum.uniq(values)

    if not valid do
      raise Hologram.CompileError,
        message:
          "invalid values option #{inspect(values)} for enum #{kind} #{inspect(name)} in #{inspect(module)} - the values option must be a non-empty list of unique non-nil atoms"
    end

    Enum.each(values, fn value ->
      validate_lowercase_atom!(module, "enum value", value)
      validate_enum_label_length!(module, "enum value", value)
    end)
  end

  # Twin of Hologram.Policy.Validator's location/2 - keep the two message shapes in step.
  defp location(module, module), do: inspect(module)

  defp location(module, source), do: "#{inspect(module)}, taken from #{inspect(source)}"

  defp validate_extends_opt!(module, name, opts, declared_names, source) do
    case Keyword.fetch(opts, :extends) do
      {:ok, value} ->
        location = location(module, source)

        if not extends_value_valid?(value) do
          raise Hologram.CompileError,
            message:
              "invalid extends option #{inspect(value)} for role #{inspect(name)} in #{location} - the extends option must be a role name or a non-empty list of role names"
        end

        validate_extends_repeats!(name, value, location)

        value
        |> List.wrap()
        |> Enum.each(&validate_extends_target!(name, &1, declared_names, location))

      :error ->
        :ok
    end
  end

  # A repeat inside one written list has no reading the developer meant - a name left over from
  # an edit, or another role intended. The same target reached from several declarations is
  # legal: those merge.
  defp validate_extends_repeats!(name, targets, location) do
    case first_repeated_target(targets) do
      nil ->
        :ok

      target ->
        raise Hologram.CompileError,
          message:
            "repeated role #{inspect(target)} in the extends option of role #{inspect(name)} in #{location} - name each role once"
    end
  end

  defp validate_extends_target!(name, target, declared_names, location) do
    if target not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(target)} in the extends option of role #{inspect(name)} in #{location} - declared roles are: #{declared_roles}"
    end
  end

  defp validate_field_collision!(module, kind, name, field_names) do
    declared = declared_fields(module)

    Enum.each(field_names, fn field_name ->
      case List.keyfind(declared, field_name, 0) do
        {_field_name, declaration} ->
          raise Hologram.CompileError,
            message:
              "#{kind} #{inspect(name)} in #{inspect(module)} derives entity field :#{field_name}, which collides with #{declaration} - every declaration must derive distinct fields"

        nil ->
          :ok
      end
    end)
  end

  defp validate_granted_to_opt!(module, name, opts) do
    case Keyword.fetch(opts, :granted_to) do
      {:ok, value} when value != :creator and value != nil ->
        raise Hologram.CompileError,
          message:
            "invalid granted_to option #{inspect(value)} for role #{inspect(name)} in #{inspect(module)} - the granted_to option must be :creator or nil"

      _fetch_result ->
        :ok
    end
  end

  defp validate_in_conflict!(module, name, opts) do
    if Keyword.has_key?(opts, :min) or Keyword.has_key?(opts, :max) do
      raise Hologram.CompileError,
        message:
          "conflicting options for attribute #{inspect(name)} in #{inspect(module)} - the in option can't be combined with the min and max options"
    end
  end

  defp validate_in_range!(module, name, value) do
    cond do
      not is_struct(value, Range) ->
        raise Hologram.CompileError,
          message:
            "invalid in option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the in option must be an integer Range"

      not (attribute_value_valid?(value.first, :integer) and
               attribute_value_valid?(value.last, :integer)) ->
        raise Hologram.CompileError,
          message:
            "invalid in option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the in option range endpoints must be valid integer attribute values"

      Range.size(value) == 0 ->
        raise Hologram.CompileError,
          message:
            "invalid in option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the in option range must not be empty"

      true ->
        :ok
    end
  end

  defp validate_inverse_exclusive!(module, name, opts, key) do
    if Keyword.has_key?(opts, key) do
      raise Hologram.CompileError,
        message:
          "invalid #{key} option for relationship #{inspect(name)} in #{inspect(module)} - an inverse takes its semantics from the relationship it reverses"
    end

    :ok
  end

  # An inverse names the relationship it reverses, and takes everything else from it - cardinality
  # aside, which its own type states - so options that would restate the reversed relationship's
  # semantics are refused. Its order is the one option of its own.
  defp validate_inverse_opts!(module, name, opts) do
    case Keyword.fetch(opts, :inverse) do
      {:ok, inverse} ->
        validate_inverse_value!(module, name, inverse)

        Enum.each([:optional, :unique], &validate_inverse_exclusive!(module, name, opts, &1))

      :error ->
        :ok
    end
  end

  defp validate_inverse_value!(module, name, inverse) do
    if not is_atom(inverse) or inverse in [nil, true, false] do
      raise Hologram.CompileError,
        message:
          "invalid inverse option #{inspect(inverse)} for relationship #{inspect(name)} in #{inspect(module)} - the inverse option names the relationship it reverses on the related type"
    end

    :ok
  end

  defp validate_known_opts!(module, kind, name, opts, valid_opts) do
    Enum.each(opts, fn {key, _value} ->
      if key not in valid_opts do
        valid_opts_list = Enum.map_join(valid_opts, ", ", &inspect/1)

        raise Hologram.CompileError,
          message:
            "unknown option #{inspect(key)} for #{kind} #{inspect(name)} in #{inspect(module)} - valid #{kind} options are: #{valid_opts_list}"
      end
    end)
  end

  defp validate_length_conflict!(module, name, opts) do
    if Keyword.has_key?(opts, :length) and
         (Keyword.has_key?(opts, :min_length) or Keyword.has_key?(opts, :max_length)) do
      raise Hologram.CompileError,
        message:
          "conflicting options for attribute #{inspect(name)} in #{inspect(module)} - the length option can't be combined with the min_length and max_length options"
    end
  end

  defp validate_length_opt!(module, name, type, opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, _value} when type != :string ->
        raise Hologram.CompileError,
          message:
            "#{key} option not allowed for attribute #{inspect(name)} in #{inspect(module)} - length options apply only to string attributes"

      {:ok, value} ->
        if not (is_integer(value) and value >= 0) do
          raise Hologram.CompileError,
            message:
              "invalid #{key} option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the #{key} option must be a non-negative integer"
        end

      :error ->
        :ok
    end
  end

  defp validate_lengths_order!(module, name, opts) do
    min = Keyword.get(opts, :min_length)
    max = Keyword.get(opts, :max_length)

    if min != nil and max != nil and min > max do
      raise Hologram.CompileError,
        message:
          "conflicting min_length and max_length options for attribute #{inspect(name)} in #{inspect(module)} - min_length #{inspect(min)} must be less than or equal to max_length #{inspect(max)}"
    end

    :ok
  end

  # Takes a string attribute's options or no length options, since validate_length_opt!/5 refuses
  # length options on other types first.
  defp validate_max_length_room!(module, name, opts) do
    if Keyword.get(opts, :max_length) == 0 and not Keyword.has_key?(opts, :min_length) do
      raise Hologram.CompileError,
        message:
          "invalid max_length option 0 for attribute #{inspect(name)} in #{inspect(module)} - it leaves no value to store, since #{@default_min_length_hint}"
    end
  end

  # An empty string counts too: as a module segment, which only a quoted atom can spell, it puts
  # two underscores in a row into the joined table name.
  defp loose_underscores?(string) do
    string == "" or String.starts_with?(string, "_") or String.ends_with?(string, "_") or
      String.contains?(string, "__")
  end

  # Hologram finds entity types, global roles and policies by their Elixir module names, so one with
  # an Erlang-style name, like :voucher, would be left out wherever it looks for them. An entity type
  # would get no table, and its server-only values would stay in the struct sent to the browser.
  # A global role or a policy would be refused wherever it's named, as if it weren't one, or be read
  # as an entity type's own role. The nil of a use outside a module passes through, for Elixir's own
  # error to report.
  defp validate_module_alias!(nil, _kind, _kind_plural, _example_name), do: :ok

  defp validate_module_alias!(module, kind, kind_plural, example_name) do
    if not Reflection.alias?(module) do
      raise Hologram.CompileError,
        message:
          "invalid #{kind} module name #{inspect(module)} - Hologram finds #{kind_plural} by their Elixir module names, so give it a name like #{example_name}"
    end

    :ok
  end

  # Each segment of the module name becomes a segment of the table name, and the segments are
  # joined with single underscores, so one that snake-cases to a leading or trailing underscore,
  # or to two in a row (`Blog_Post` is `blog__post`), would put __ into the table name and every
  # name derived from it.
  defp validate_module_name!(nil), do: :ok

  defp validate_module_name!(module) do
    validate_module_alias!(module, "entity type", "entity types", "MyApp.Voucher")

    segment =
      module
      |> Module.split()
      |> Enum.map(&Macro.underscore/1)
      |> Enum.find(&loose_underscores?/1)

    if segment do
      raise Hologram.CompileError,
        message:
          "invalid entity type module name #{inspect(module)} - its segment #{inspect(segment)} in the derived table name can't start or end with _ or hold __, so drop the underscores from the module name"
    end

    :ok
  end

  # nil, true and false are atoms, but each already stands for something wherever a name is read -
  # no value, a flag. A role named nil encodes to no value at all, which the role name checks
  # crashed on before this refused it.
  defp validate_name_type!(module, kind, name) do
    cond do
      not is_atom(name) ->
        raise Hologram.CompileError,
          message:
            "invalid name #{inspect(name)} used for #{kind} in #{inspect(module)} - declaration names must be atoms"

      name in [nil, true, false] ->
        raise Hologram.CompileError,
          message:
            "invalid name #{inspect(name)} used for #{kind} in #{inspect(module)} - nil, true and false already stand for no value and for flags, so they can't name a declaration"

      true ->
        :ok
    end
  end

  # The database names derived from a declaration join it to its neighbours with single
  # underscores - `<table>_<name>_$uidx`, `<name>_id`, `<name>_$sort` - so a name starting or
  # ending with one, or holding two in a row, would put __ into them. The rule covers every
  # attribute and relationship, an inverse included, so it stays one rule a relationship keeps
  # when it stops being an inverse. A derived field never reaches a database name, so it is free.
  defp validate_name_underscores!(_module, "derived field", _name), do: :ok

  defp validate_name_underscores!(module, kind, name) do
    if loose_underscores?(Atom.to_string(name)) do
      raise Hologram.CompileError,
        message:
          "invalid name #{inspect(name)} used for #{kind} in #{inspect(module)} - a declared name can't start or end with _ or hold __, since the database names derived from it would hold __"
    end

    :ok
  end

  defp validate_name_uniqueness!(module, kind, name) do
    declarations =
      Module.get_attribute(module, :__attributes__) ++
        declared_relationships(module) ++ Module.get_attribute(module, :__derived__)

    declared_names = Enum.map(declarations, fn {declared_name, _type, _opts} -> declared_name end)

    if name in declared_names do
      raise Hologram.CompileError,
        message:
          "duplicate name #{inspect(name)} used for #{kind} in #{inspect(module)} - attribute, relationship and derived field names share one namespace and must be unique"
    end
  end

  defp validate_optional_opt!(module, kind, name, opts) do
    case Keyword.fetch(opts, :optional) do
      {:ok, value} when not is_boolean(value) ->
        raise Hologram.CompileError,
          message:
            "invalid optional option #{inspect(value)} for #{kind} #{inspect(name)} in #{inspect(module)} - the optional option must be true or false"

      _fetch_result ->
        :ok
    end
  end

  # The shape is structural, so it is checked where it is written - whether the named roles are
  # declared is checked at the whole-model point, since roles are compiled after the policy lines.
  # An operation of job types alone passes on any module, since a policy module doesn't know who takes
  # it, and the whole-model point refuses it on any other type.
  # An allow line grants one of the framework's operations; a rule an app asks about by its own
  # word is a named line of the operation it grants. The hint is offered only for a word that
  # could be a name, so it never suggests a line the next build refuses.
  defp validate_operation_shape!(module, operation) when is_atom(operation) do
    framework_operations = Policy.framework_operations()
    job_operations = Policy.job_operations()

    if operation not in framework_operations and operation not in job_operations do
      hint =
        if operation not in [nil, true, false] and plain_name?(operation) do
          ". To keep #{inspect(operation)} as a name can? and via: ask by, put it on a line of the operation the rule grants, like allow :update, as: #{inspect(operation)}, only: [...] or allow :delete, as: #{inspect(operation)}"
        else
          ""
        end

      raise Hologram.CompileError,
        message:
          "unknown operation #{inspect(operation)} used for allow in #{inspect(module)} - an allow line names one of the framework's operations, #{join_operations(framework_operations)}, or on a job type #{Enum.map_join(job_operations, ", ", &inspect/1)}#{hint}"
    end

    :ok
  end

  defp validate_operation_shape!(module, {:read_roles, _roles} = operation) do
    raise Hologram.CompileError,
      message:
        "invalid operation #{inspect(operation)} used for allow in #{inspect(module)} - :read_roles takes no role, it reads the whole set and is declared bare"
  end

  defp validate_operation_shape!(module, operation) do
    if not role_operation_valid?(operation) do
      raise Hologram.CompileError,
        message:
          "invalid operation #{inspect(operation)} used for allow in #{inspect(module)} - an allow line names a framework operation, or {:grant_role, role} / {:revoke_role, role} naming a declared role or a list of them"
    end

    :ok
  end

  # A line as written: a named one by its name, a field-limited one with its fields, so two lines of
  # one operation can be told apart - unless the name or the fields are no name or field list at
  # all, which their own refusal says.
  defp describe_allow(operation, spec) do
    describe_named_allow(operation, spec) <> fields_suffix(spec)
  end

  # The line without its fields, for the refusals of the fields option itself, which name it.
  defp describe_named_allow(operation, spec) do
    case Keyword.get(spec, :as) do
      name when is_atom(name) and name not in [nil, true, false] ->
        "allow #{inspect(operation)}, as: #{inspect(name)}"

      _other ->
        "allow #{inspect(operation)}"
    end
  end

  defp fields_suffix(spec) do
    with [key] <- Enum.filter([:only, :except], &Keyword.has_key?(spec, &1)),
         fields = Keyword.fetch!(spec, key),
         true <- field_list?(fields) do
      ", #{key}: #{QueryExpression.source_names(fields)}"
    else
      _other -> ""
    end
  end

  defp join_operations(operations) do
    {init, [last]} = Enum.split(operations, -1)

    "#{Enum.map_join(init, ", ", &inspect/1)} and #{inspect(last)}"
  end

  defp validate_opts_shape!(module, kind, name, opts) do
    if not Keyword.keyword?(opts) do
      raise Hologram.CompileError,
        message:
          "invalid options #{inspect(opts)} for #{kind} #{inspect(name)} in #{inspect(module)} - options must be a keyword list"
    end
  end

  # An option written as nil is indistinguishable from an absent one once the declaration is
  # stored, and both compile to a rule granting through no reference at all - which is what a
  # bare allow line means, so the mistake would silently widen the rule.
  defp validate_policy_option_value!(module, operation, spec, key) do
    if Keyword.has_key?(spec, key) and is_nil(Keyword.fetch!(spec, key)) do
      raise Hologram.CompileError,
        message:
          "invalid #{key} option nil for #{describe_allow(operation, spec)} in #{inspect(module)} - omit the option instead"
    end

    :ok
  end

  # A name labels a line for can? and via:, which ask the framework's operations by the same atoms,
  # so a name spelling one would be asked for that operation instead and never answer as itself.
  # A name spelling an operation of job types alone passes here, since only a job type can't carry it,
  # and the whole-model point refuses it there.
  defp validate_as_opt!(module, operation, spec) do
    case Keyword.fetch(spec, :as) do
      {:ok, name} when not is_atom(name) or is_boolean(name) ->
        raise Hologram.CompileError,
          message:
            "invalid as option #{inspect(name)} for allow #{inspect(operation)} in #{inspect(module)} - the as option must be an atom naming the rule"

      {:ok, name} ->
        cond do
          name in Policy.framework_operations() ->
            raise Hologram.CompileError,
              message:
                "invalid as option #{inspect(name)} for allow #{inspect(operation)} in #{inspect(module)} - a name can't be a framework operation, since can? and via ask those by the same atom"

          # The browser's policy spells a key as text, a per-role key as two names joined by a
          # colon, so a name spelled otherwise could read as another key there - and a module
          # is no name at all. A leading double underscore is a name JavaScript objects reserve
          # (__proto__), which the baked policy is one of.
          not plain_name?(name) ->
            raise Hologram.CompileError,
              message:
                "invalid as option #{inspect(name)} for allow #{inspect(operation)} in #{inspect(module)} - a name is a plain atom, like :archive"

          true ->
            :ok
        end

      :error ->
        :ok
    end
  end

  # Which fields a line covers is a question for update lines alone: every other operation acts on
  # the row whole. The fields themselves are checked at the whole-model point, against reflection
  # that does not exist yet here.
  defp validate_fields_opts!(module, operation, spec) do
    keys = Enum.filter([:only, :except], &Keyword.has_key?(spec, &1))

    case keys do
      [] ->
        :ok

      [_only, _except] ->
        raise Hologram.CompileError,
          message:
            "invalid options for #{describe_named_allow(operation, spec)} in #{inspect(module)} - a line takes only or except, not both"

      [key] when operation != :update ->
        raise Hologram.CompileError,
          message:
            "invalid #{key} option for #{describe_named_allow(operation, spec)} in #{inspect(module)} - only and except name the fields an update line covers, so they go on allow :update lines alone"

      [key] ->
        validate_fields_opt_value!(
          module,
          describe_named_allow(operation, spec),
          key,
          Keyword.fetch!(spec, key)
        )
    end
  end

  # A non-empty proper list of atoms. Proper is checked first: enumerating an improper list raises
  # at its tail.
  defp field_list?(fields) do
    is_list(fields) and fields != [] and not List.improper?(fields) and
      Enum.all?(fields, &is_atom/1)
  end

  defp validate_fields_opt_value!(module, line, key, fields) do
    if not field_list?(fields) do
      raise Hologram.CompileError,
        message:
          "invalid #{key} option #{QueryExpression.source_names(fields)} for #{line} in #{inspect(module)} - the #{key} option must be a non-empty list of field names"
    end

    :ok
  end

  defp on_calendar?(calendar, {year, month, day}, {hour, minute, second, microsecond}) do
    calendar.valid_date?(year, month, day) and
      calendar.valid_time?(hour, minute, second, microsecond)
  end

  defp plain_name?(name) do
    name
    |> Atom.to_string()
    |> String.match?(~r/\A(?!__)[a-z_][a-zA-Z0-9_]*[?!]?\z/)
  end

  # The shape is structural, so it is checked where it is written - the references themselves
  # are checked at the whole-model point, against reflection that does not exist yet here.
  defp validate_to_opt_shape!(module, operation, spec) do
    case Keyword.fetch(spec, :to) do
      {:ok, to} ->
        if not to_value_valid?(to) do
          raise Hologram.CompileError,
            message:
              "invalid to option #{inspect(to)} for #{describe_allow(operation, spec)} in #{inspect(module)} - the to option must be a role name, a role module, a {role, entity type}, {role, relationship} or {role, path} tuple, or a non-empty list of them"
        end

      :error ->
        :ok
    end
  end

  defp role_operation_valid?({name, role}) when name in @role_operations and is_atom(role),
    do: true

  defp role_operation_valid?({name, [_first_role | _later_roles] = roles})
       when name in @role_operations,
       do: Enum.all?(roles, &is_atom/1)

  defp role_operation_valid?(_operation), do: false

  defp sort_name?(name), do: is_atom(name) and name not in [nil, true, false]

  defp sort_value_valid?([_first_entry | _later_entries] = entries) do
    Enum.all?(entries, fn
      {name, direction} -> sort_name?(name) and is_atom(direction)
      name -> sort_name?(name)
    end)
  end

  defp sort_value_valid?(sort), do: sort_name?(sort)

  defp sort_violation(entity_type, name, opts, target) do
    case Keyword.fetch(opts, :sort) do
      {:ok, sort} ->
        Stage.sort(target, sort)

        nil

      :error ->
        nil
    end
  rescue
    error in [ArgumentError, MisuseError] ->
      "relationship #{inspect(name)} in #{inspect(entity_type)} has an invalid sort option - #{Exception.message(error)}"
  end

  # A stored to-many's order is read on its target, so it is judged only once the target is known
  # to be an entity type - a target that is none has its own line.
  defp stored_sort_violations(entity_type) do
    for {name, [target], opts} <- entity_type.__relationships__(),
        Reflection.entity?(target),
        description <-
          entity_type
          |> sort_violation(name, opts, target)
          |> List.wrap(),
        do: {entity_type, name, description}
  end

  defp target_violation(entity_type, name, target) do
    "relationship #{inspect(name)} in #{inspect(entity_type)} targets #{inspect(target)}, which is not an entity type module"
  end

  defp to_reference_valid?(value) when is_atom(value), do: true

  defp to_reference_valid?({role_name, reference}) when is_atom(role_name) and is_atom(reference),
    do: true

  # A path names the related row at its end: two or more relationship names.
  defp to_reference_valid?({role_name, [_hop, _name | _later_names] = path})
       when is_atom(role_name),
       do: Enum.all?(path, &is_atom/1)

  defp to_reference_valid?(_value), do: false

  defp to_value_valid?([_first_reference | _later_references] = value),
    do: Enum.all?(value, &to_reference_valid?/1)

  defp to_value_valid?(value), do: to_reference_valid?(value)

  defp validate_relationship_name!(module, name) do
    validate_declaration_name!(module, "relationship", name)
  end

  defp validate_relationship_opts!(module, name, opts) do
    validate_opts_shape!(module, "relationship", name, opts)
    validate_known_opts!(module, "relationship", name, opts, @valid_relationship_opts)
    validate_optional_opt!(module, "relationship", name, opts)
    validate_unique_opt!(module, "relationship", name, opts)
  end

  # A stored reference to a grant puts a foreign key on its id, and nothing about a grant's id
  # holds still: revoking deletes the row, which the key would then block, and a migration that
  # renames the grant's entity type or role derives it a new id (see RoleGrant.derive_id/4),
  # which the key would refuse too. The grant's own columns find it instead - its id is a
  # function of them. An inverse stores nothing, so it reads the store without pinning a row.
  defp validate_relationship_target!(module, name, type, opts) do
    if relationship_target(type) == Hologram.Auth.RoleGrant and
         not Keyword.has_key?(opts, :inverse) do
      raise Hologram.CompileError,
        message:
          "relationship #{inspect(name)} in #{inspect(module)} stores a reference to Hologram.Auth.RoleGrant - a grant can't be referenced, since revoking deletes it and a migration renaming its entity type or role gives it a new id - store the user, entity type, entity and role instead, and find the grant by them"
    end

    :ok
  end

  defp validate_relationship_type!(module, name, type) do
    if not relationship_type_valid?(type) do
      raise Hologram.CompileError,
        message:
          "invalid type #{inspect(type)} for relationship #{inspect(name)} in #{inspect(module)} - the relationship type must be an entity type module (to-one) or a one-element list wrapping an entity type module (to-many)"
    end
  end

  defp validate_role_extension_cycles!(module, roles, declarations) do
    edges = role_extension_edges(roles)

    {cycles, _visited} =
      edges
      |> Map.keys()
      |> Enum.reduce({[], MapSet.new()}, fn name, acc ->
        find_role_extension_cycles(name, [], edges, acc)
      end)

    if cycles != [] do
      descriptions =
        cycles
        |> Enum.map(&canonicalize_role_cycle/1)
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.map_join("\n", &describe_role_cycle(&1, declarations, module))

      raise Hologram.CompileError,
        message:
          "cyclic role extension in #{inspect(module)} - a role can't extend itself, directly or transitively:\n#{descriptions}"
    end
  end

  defp validate_role_name!(module, name) do
    validate_name_type!(module, "role", name)
    validate_lowercase_atom!(module, "role name", name)
    validate_enum_label_length!(module, "role name", name)
  end

  defp validate_role_opts!(module, name, opts) do
    validate_opts_shape!(module, "role", name, opts)
    validate_scope_opt_removed!(module, name, opts)
    validate_known_opts!(module, "role", name, opts, @valid_role_opts)
    validate_granted_to_opt!(module, name, opts)
  end

  defp validate_scope_opt_removed!(module, name, opts) do
    if Keyword.has_key?(opts, :scope) do
      raise Hologram.CompileError,
        message:
          "scope option for role #{inspect(name)} in #{inspect(module)} - the scope option was removed, define global roles as modules with use Hologram.Role"
    end

    :ok
  end

  defp validate_server_only_opt!(module, name, opts) do
    case Keyword.fetch(opts, :server_only) do
      {:ok, value} when not is_boolean(value) ->
        raise Hologram.CompileError,
          message:
            "invalid server_only option #{inspect(value)} for attribute #{inspect(name)} in #{inspect(module)} - the server_only option must be true or false"

      _fetch_result ->
        :ok
    end
  end

  # The shape alone - whether the names are attributes of the related type is judged once that type
  # is compiled. Only a set has an order, stored or inverse.
  defp validate_sort_opt!(module, name, type, opts) do
    case Keyword.fetch(opts, :sort) do
      {:ok, _sort} when not is_list(type) ->
        raise_sort_misplaced!(module, name)

      {:ok, sort} ->
        if not sort_value_valid?(sort) do
          raise Hologram.CompileError,
            message:
              "invalid sort option #{inspect(sort)} for relationship #{inspect(name)} in #{inspect(module)} - the sort option takes an attribute name or a list of names and {name, :asc | :desc} pairs"
        end

        :ok

      :error ->
        :ok
    end
  end

  # The lowering refuses a condition's name outside the key when the key's fields are written in
  # place. A pinned list or element is known only here.
  defp validate_unique_condition!(module, fields, opts, location) do
    outside =
      opts
      |> Keyword.get(:when, [])
      |> Enum.find(fn {field, _predicate} -> field not in fields end)

    case outside do
      nil ->
        :ok

      {field, _predicate} ->
        raise_invalid_unique!(
          module,
          fields,
          "its condition names #{inspect(field)}, which is not a field of the key - a key's condition takes only != nil checks on the key's own fields#{unique_condition_hint(field, fields)}",
          location
        )
    end
  end

  # A condition names a to-one as the key does, by the relationship's name.
  defp unique_condition_hint(field, fields) do
    reference = Atom.to_string(field)

    case Enum.find(fields, &("#{&1}_id" == reference)) do
      nil -> ""
      to_one -> " - a condition names a to-one as the key does: write #{to_one} != nil"
    end
  end

  # A default is a value rows are created and filled with, so one the key's index cannot carry
  # is refused where it is written - every create leaving the attribute out would be refused
  # for it otherwise.
  defp validate_unique_defaults!(module, fields, location) do
    attributes = Module.get_attribute(module, :__attributes__)
    bounds = key_string_bounds(fields, attribute_types(attributes))

    for {name, :string, opts} <- attributes,
        max_bytes = bounds[name],
        default = Keyword.get(opts, :default),
        is_binary(default),
        byte_size(default) > max_bytes do
      raise_invalid_unique!(
        module,
        fields,
        "the default value of #{inspect(name)} holds #{byte_size(default)} bytes, and the key's index leaves it at most #{max_bytes}",
        location
      )
    end

    :ok
  end

  # What a key may name is a column of the row: a declared attribute or the reference a stored
  # to-one holds. Everything else a name can be is refused in its own words, a reference field
  # among them - a key names the relationship the way it was declared.
  defp validate_unique_field!(module, fields, field, location) do
    case unique_field_refusal(module, field, unique_field_kind(module, field)) do
      nil -> :ok
      reason -> raise_invalid_unique!(module, fields, reason, location)
    end
  end

  defp validate_unique_opt!(module, kind, name, opts) do
    case Keyword.fetch(opts, :unique) do
      {:ok, value} when not is_boolean(value) ->
        raise Hologram.CompileError,
          message:
            "invalid unique option #{inspect(value)} for #{kind} #{inspect(name)} in #{inspect(module)} - the unique option must be true or false"

      _fetch_result ->
        :ok
    end
  end

  # A default is one value for every row that omits the attribute, so at most one such row could
  # ever be stored - the rest meet the unique index. Refused where it is written rather than at the
  # second insert, where nothing points back at the declaration. A nil default is the absence of
  # one, and nulls stay distinct, so it passes.
  defp validate_unique_default!(_module, _name, _opts, nil), do: :ok

  defp validate_unique_default!(module, name, opts, value) do
    if Keyword.get(opts, :unique) == true do
      raise Hologram.CompileError,
        message:
          "invalid default value #{inspect(value)} for unique attribute #{inspect(name)} in #{inspect(module)} - a default is one value for every row that omits the attribute, so a unique attribute can't have one"
    end

    :ok
  end

  # Uniqueness is over the reference a to-one stores on its row. A to-many stores none there - its
  # edges are pairs in a join table - so there is nothing on the row for the option to constrain.
  defp validate_unique_relationship!(module, name, [_target], opts) do
    if Keyword.get(opts, :unique) == true do
      raise Hologram.CompileError,
        message:
          "invalid unique option for relationship #{inspect(name)} in #{inspect(module)} - unique applies to a to-one relationship, and a to-many holds no reference to repeat"
    end

    :ok
  end

  defp validate_unique_relationship!(_module, _name, _target, _opts), do: :ok

  # Two keys over the same fields are one constraint whatever order names them, so the second
  # would only cost every write a second index.
  defp validate_unique_repeat!(module, fields, earlier, location) do
    repeated = Enum.find(earlier, &(Enum.sort(&1) == Enum.sort(fields)))

    if repeated do
      raise_invalid_unique!(
        module,
        fields,
        "unique #{QueryExpression.source_names(repeated)} already covers these fields",
        location
      )
    end

    :ok
  end

  defp validate_unique_shape!(module, fields, location) do
    reason =
      cond do
        not is_list(fields) or List.improper?(fields) or not Enum.all?(fields, &is_atom/1) ->
          "a key is a list of attribute and to-one relationship names"

        fields != Enum.uniq(fields) ->
          "#{inspect(first_repeated_target(fields))} is named more than once"

        true ->
          unique_count_refusal(fields)
      end

    if reason, do: raise_invalid_unique!(module, fields, reason, location)

    :ok
  end

  defp validate_use_opt_keys!(module, opts) do
    Enum.each(opts, fn {key, _value} ->
      if key not in @valid_use_opts do
        valid_opts = Enum.map_join(@valid_use_opts, ", ", &inspect/1)

        raise Hologram.CompileError,
          message:
            "unknown option #{inspect(key)} for use Hologram.Entity in #{inspect(module)} - valid options are: #{valid_opts}"
      end
    end)
  end

  defp validate_sync_mode_opt!(module, opts) do
    case Keyword.fetch(opts, :sync_mode) do
      {:ok, value} when value not in [:eager, :lazy] ->
        raise Hologram.CompileError,
          message:
            "invalid sync_mode option #{inspect(value)} for use Hologram.Entity in #{inspect(module)} - the sync_mode option must be :eager or :lazy"

      _fetch_result ->
        :ok
    end
  end

  defp validate_user_opt!(module, opts) do
    case Keyword.fetch(opts, :user) do
      {:ok, value} when value != true ->
        raise Hologram.CompileError,
          message:
            "invalid user option #{inspect(value)} for use Hologram.Entity in #{inspect(module)} - the user option must be true"

      _fetch_result ->
        :ok
    end
  end

  # A written-out condition is lowered where it is written to a list of predicates, each keyed by a
  # name or a path, so only a pinned one reaches here in another shape - and the rule builders take
  # it apart as one.
  defp validate_when_opt_shape!(module, operation, spec) do
    case Keyword.fetch(spec, :when) do
      {:ok, condition} ->
        if not when_value_valid?(condition, operation) do
          raise Hologram.CompileError,
            message:
              "invalid when option #{inspect(condition)} for #{describe_allow(operation, spec)} in #{inspect(module)} - a pinned condition must be a list of predicates, each pairing a name or a path with a value"
        end

      :error ->
        :ok
    end
  end

  defp violation_line(reference_names, _data, {name, :required}) do
    kind_word = if name in reference_names, do: "reference", else: "attribute"

    "  * #{kind_word} #{inspect(name)} is required"
  end

  defp violation_line(_reference_names, _data, {name, :unknown}) do
    "  * #{inspect(name)} is not a declared attribute or to-one reference"
  end

  # A field the data does not hold has no received value to show - a moved attribute is judged on
  # the value the statement left, which the caller never held.
  defp violation_line(reference_names, data, {name, reason}) do
    cond do
      name in reference_names ->
        "  * reference #{inspect(name)} must be a valid entity id, got: #{inspect(Map.get(data, name))}"

      Map.has_key?(data, name) ->
        "  * attribute #{inspect(name)} #{requirement_description(reason)}, got: #{inspect(data[name])}"

      true ->
        "  * attribute #{inspect(name)} #{requirement_description(reason)}"
    end
  end

  # A predicate names an attribute with an atom, or a related row's attribute with a path of two or
  # more atoms. On an update line either can be wrapped to read the row after the change.
  # logged_in() stands as an entry of its own on any line.
  defp when_value_valid?(condition, operation) when is_list(condition) do
    Enum.all?(condition, fn
      {:logged_in} ->
        true

      {{:outer, 1, name}, _value} when operation == :update ->
        when_name_valid?(name)

      {{check, _asked}, chain} when check in [:can, :has_role] and operation == :update ->
        when_chain_valid?(chain)

      {name, _value} ->
        when_name_valid?(name)

      _entry ->
        false
    end)
  end

  defp when_value_valid?(_condition, _operation), do: false

  defp when_chain_valid?(chain) do
    is_list(chain) and chain != [] and not List.improper?(chain) and Enum.all?(chain, &is_atom/1)
  end

  defp when_name_valid?(name) when is_atom(name), do: true

  defp when_name_valid?([_hop, _name | _rest] = path), do: Enum.all?(path, &is_atom/1)

  defp when_name_valid?(_name), do: false
end
