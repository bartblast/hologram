defmodule Hologram.Entity.Expression do
  @moduledoc false

  # Lowers what a relationship line or a unique key was written with to the data form its
  # declaration stores. Two relationship options name entity vocabulary: inverse: the relationship
  # a reversing declaration reverses, sort: the attributes its rows are ordered by. Both name what
  # the related type declares - the type the line points at, the way a stage's bare names are its
  # source's rows - so both take bare names. Every other option is a plain value and is left as
  # written. A unique key names fields of the declaring type, bare as everywhere an entity type
  # names one. Anything from the surrounding code is pinned with ^.
  #
  # It runs at expansion and judges the spelling only. Whether the related type declares what the
  # two options name cannot be judged here, since that type may not be compiled while the
  # declaring module's body is executing, and whether a key's fields are declared is judged once
  # the body is, since a key may name fields declared below it.

  alias Hologram.Query.Expression, as: QueryExpression

  @inverse_names %{
    stage: "inverse",
    names: "the relationship it reverses",
    spelled: "a bare name"
  }

  @unique_names %{stage: "unique", names: "a field", spelled: "a bare name"}

  @written_in_place_keys [:inverse, :sort]

  @doc """
  Lowers the options argument of a `relationship` line to the AST of the keyword list its
  declaration stores.

  `inverse:` lowers a bare name to an atom (`inverse: channel` to `inverse: :channel`). `sort:`
  lowers a bare attribute name to an atom and a list of names and `{name, direction}` pairs to the
  list of atoms and pairs, keyword syntax included (`sort: created_at` to `sort: :created_at`,
  `sort: [title, priority: :desc]` to `sort: [:title, priority: :desc]`). A pinned value of
  either, or a pinned direction, lowers to the expression. Every other entry passes through
  unchanged.

  Options not written as a list in place pass through too, wrapped in a check that runs where the
  module body does: they may not hold `inverse:` or `sort:`, whose names are written on the line.

  Raises Hologram.CompileError, located at the offending node, on an atom or `__MODULE__` where a
  bare name goes (naming the bare spelling for an atom), on a pinned bare name no variable of the
  surrounding code holds (naming the bare spelling), and on anything else in a name position.
  """
  @spec relationship_opts(Macro.t(), Macro.Env.t()) :: Macro.t()
  def relationship_opts(opts, env) when is_list(opts) do
    Enum.map(opts, &option(&1, env))
  end

  def relationship_opts(opts, _env) do
    quote do
      Hologram.Entity.Expression.validate_unlowered_opts!(unquote(opts))
    end
  end

  @doc """
  Lowers the argument of a `unique` line to the AST of the list of field names its declaration
  stores.

  A list of bare field names lowers to their atoms (`[workspace, slug]` to `[:workspace, :slug]`),
  a pinned element to the expression, and a pinned list to the expression. A nil key passes
  through for the declaration to refuse.

  Raises Hologram.CompileError, located at the offending node, on an atom or `__MODULE__` in the
  list (naming the bare spelling of an atom), on a pinned bare name no variable of the surrounding
  code holds, on anything else in the list, and on a key that is neither a list written in place
  nor pinned (naming the pin a variable lacks, or the option a single field is unique through).
  """
  @spec unique_fields(Macro.t(), Macro.Env.t()) :: Macro.t()
  def unique_fields(fields, env) when is_list(fields) do
    if improper_list?(fields), do: QueryExpression.improper_names_error!(fields, "unique", env)

    Enum.map(fields, fn
      {:__MODULE__, _meta, context} = ast when is_atom(context) ->
        QueryExpression.compile_error!(
          "unique names a field with a bare name, or with a pinned expression when the name comes from the surrounding code, got: __MODULE__",
          ast,
          env
        )

      field ->
        QueryExpression.name!(field, @unique_names, env)
    end)
  end

  def unique_fields(nil, _env), do: nil

  def unique_fields({:^, _meta, [expr]} = ast, env) do
    if bare_name?(expr) and not QueryExpression.pin_holds_value?(ast, env) do
      QueryExpression.compile_error!(
        "#{Macro.to_string(ast)} pins #{Macro.to_string(expr)}, which no variable holds here - unique names fields with bare names in a list, like unique [workspace, slug]",
        ast,
        env
      )
    end

    expr
  end

  def unique_fields(fields, env) do
    hint =
      cond do
        bare_name?(fields) and QueryExpression.pin_holds_value?({:^, [], [fields]}, env) ->
          " - write ^#{Macro.to_string(fields)}"

        bare_name?(fields) or name_atom?(fields) ->
          " - a single field is unique through its own option, unique: true on the attribute or the relationship"

        true ->
          ""
      end

    QueryExpression.compile_error!(
      "unique takes a list of fields written in place, or a pinned expression when the list comes from the surrounding code, got: #{Macro.to_string(fields)}#{hint}",
      fields,
      env
    )
  end

  @doc """
  Lowers the options argument of a key's line, given the key's fields as written, to the keyword
  list the key stores. The given op is the line's verb, `:unique` in an entity type or
  `:add_unique` in a migration, for the messages.

  The options are a keyword list written in place with `when:` once, a condition of `name != nil`
  checks joined with `and`, in any grouping. Each check lowers to `{name, {:!=, nil}}`, in the
  order written (`when: team != nil and number != nil` to
  `[when: [team: {:!=, nil}, number: {:!=, nil}]]`). Nothing of it is evaluated.

  Raises Hologram.CompileError, located at the offending node, on options that aren't a list in
  place, on an empty list, on any option but `when:` and on a repeated one, on `nil != name`
  (naming the spelling with the field on the left), on anything else in the condition, and on a
  name outside the key's fields when they are written in place without pins.
  """
  @spec unique_opts(Macro.t(), Macro.t(), :unique | :add_unique, Macro.Env.t()) :: keyword
  def unique_opts(opts, fields, op, env) do
    condition = key_condition!(opts, op, env)
    key_fields = written_key_fields(fields)

    checks =
      condition
      |> key_checks!(fields, key_fields, env)
      |> Enum.map(&{&1, {:!=, nil}})

    [when: checks]
  end

  @doc """
  Returns the given relationship options, evaluated from an expression rather than written as a
  list in place.

  Raises Hologram.CompileError when they hold `inverse:` or `sort:`.
  """
  @spec validate_unlowered_opts!(any) :: any
  def validate_unlowered_opts!(opts) do
    if is_list(opts) and Enum.any?(opts, &written_in_place_entry?/1) do
      raise Hologram.CompileError,
        message:
          "relationship options with inverse: or sort: are written in place on the line, got: #{inspect(opts)}"
    end

    opts
  end

  # The condition of a key's options. Options from the surrounding code are refused rather than
  # evaluated, so a key's condition always reads as written.
  defp key_condition!([_first | _rest] = opts, op, env) do
    if improper_list?(opts) do
      QueryExpression.compile_error!(
        "#{op} takes its options as a keyword list written in place, like #{key_example(op)}, got: #{Macro.to_string(opts)}",
        List.last(opts),
        env
      )
    end

    {conditions, others} = Enum.split_with(opts, &match?({:when, _condition}, &1))

    case {conditions, others} do
      {_conditions, [other | _rest]} ->
        QueryExpression.compile_error!(
          "#{op} takes one option, when:, like #{key_example(op)}, got: #{option_string(other)}",
          other,
          env
        )

      {[{:when, condition}], []} ->
        condition

      {[_first, {:when, repeated} | _rest], []} ->
        QueryExpression.compile_error!(
          "#{op} takes when: once - join its checks with and, like when: team != nil and number != nil",
          repeated,
          env
        )
    end
  end

  defp key_condition!([], op, env) do
    QueryExpression.compile_error!(
      "#{op} takes when: in its options, like #{key_example(op)}, got: []",
      [],
      env
    )
  end

  defp key_condition!(opts, op, env) do
    QueryExpression.compile_error!(
      "#{op} takes its options as a keyword list written in place, like #{key_example(op)}, got: #{Macro.to_string(opts)}",
      opts,
      env
    )
  end

  # The names of a key's condition's checks. An and on either side gives the checks of both,
  # whatever the grouping. A name is judged before the side it's written on, so the spelling the
  # message suggests holds.
  defp key_checks!({:and, _meta, [left, right]}, fields, key_fields, env) do
    key_checks!(left, fields, key_fields, env) ++ key_checks!(right, fields, key_fields, env)
  end

  defp key_checks!(
         {:!=, _meta, [{name, _name_meta, _context} = left, nil]} = ast,
         fields,
         key_fields,
         env
       )
       when is_atom(name) do
    if bare_name?(left) do
      validate_key_check_name!(name, ast, fields, key_fields, env)
      [name]
    else
      key_check_error!(ast, env)
    end
  end

  defp key_checks!(
         {:!=, _meta, [nil, {name, _name_meta, _context} = right]} = ast,
         fields,
         key_fields,
         env
       )
       when is_atom(name) do
    if bare_name?(right) do
      validate_key_check_name!(name, ast, fields, key_fields, env)

      QueryExpression.compile_error!(
        "a key's condition names the field on the left side, got: #{Macro.to_string(ast)} - write #{name} != nil",
        ast,
        env
      )
    end

    key_check_error!(ast, env)
  end

  defp key_checks!(ast, _fields, _key_fields, env), do: key_check_error!(ast, env)

  @spec key_check_error!(Macro.t(), Macro.Env.t()) :: no_return
  defp key_check_error!(ast, env) do
    QueryExpression.compile_error!(
      "a key's condition takes only != nil checks on the key's own fields, joined with and, like when: employee_number != nil, got: #{Macro.to_string(ast)}",
      ast,
      env
    )
  end

  defp option_string({key, value}) when is_atom(key), do: "#{key}: #{Macro.to_string(value)}"

  defp option_string(option), do: Macro.to_string(option)

  defp key_example(:unique), do: "unique [workspace, number], when: number != nil"

  defp key_example(:add_unique), do: "add_unique [:workspace, :number], when: number != nil"

  # The names of a key's fields written in place, bare in an entity type or as atoms in a
  # migration, or nil when any of them comes from the surrounding code.
  defp written_key_fields(fields) when is_list(fields) do
    names =
      Enum.map(fields, fn field ->
        cond do
          bare_name?(field) -> elem(field, 0)
          name_atom?(field) -> field
          true -> nil
        end
      end)

    if nil in names, do: nil, else: names
  end

  defp written_key_fields(_fields), do: nil

  defp validate_key_check_name!(_name, _ast, _fields, nil, _env), do: :ok

  defp validate_key_check_name!(name, ast, fields, key_fields, env) do
    if name not in key_fields do
      QueryExpression.compile_error!(
        "a key's condition names #{name}, which is not a field of the key #{Macro.to_string(fields)} - it takes only != nil checks on the key's own fields#{to_one_hint(name, key_fields)}",
        ast,
        env
      )
    end

    :ok
  end

  # A condition names a to-one as the key's fields do, by the relationship's name.
  defp to_one_hint(name, key_fields) do
    reference = Atom.to_string(name)

    case Enum.find(key_fields, &("#{&1}_id" == reference)) do
      nil -> ""
      field -> " - a condition names a to-one as the key does: write #{field} != nil"
    end
  end

  # A list written with a tail, `[title | rest]`, whose last element is the `|` node.
  defp improper_list?(list), do: match?({:|, _meta, [_last, _tail]}, List.last(list))

  defp bare_name?({:__MODULE__, _meta, _context}), do: false

  defp bare_name?({name, _meta, context}) when is_atom(name) and is_atom(context), do: true

  defp bare_name?(_ast), do: false

  defp name_atom?(atom), do: is_atom(atom) and atom not in [nil, true, false]

  defp option({:inverse, {:__MODULE__, _meta, context} = value}, env) when is_atom(context) do
    QueryExpression.compile_error!(
      "inverse names the relationship it reverses with a bare name, or with a pinned expression when the name comes from the surrounding code, got: __MODULE__",
      value,
      env
    )
  end

  defp option({:inverse, value}, env) do
    {:inverse, QueryExpression.name!(value, @inverse_names, env)}
  end

  defp option({:sort, value}, env), do: {:sort, QueryExpression.ordering(value, env)}

  defp option(entry, _env), do: entry

  defp written_in_place_entry?({key, _value}), do: key in @written_in_place_keys

  defp written_in_place_entry?(_entry), do: false
end
