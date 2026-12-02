defmodule Hologram.Sync.Lens.Args do
  @moduledoc false

  # The arguments of a derived field's function, sent by a tab served through a lens (see
  # `Hologram.Sync.Lens`), in the names of the current model, which the function is written in.
  #
  # An entity struct says what each of its names belongs to, so it translates one way. A bare atom
  # doesn't: `:open` can be an enum value renamed on one entity type and kept on another, or a word of
  # the app's own. So there can be several readings of the same arguments, and the caller tells the
  # right one by the query it gives, whose key has to be the tab's (see
  # `Hologram.Sync.Lens.Term.to_old/2`).

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.ServerOnly
  alias Hologram.Sync.Lens

  # Each candidate has the field's function run, and the client picks how many atoms it sends.
  @max_candidates 16

  @new Lens.new_since()

  @doc """
  Returns the lists of arguments the given ones can stand for in the current model, in the order to
  try them, at most #{@max_candidates}, each made only when it's asked for. The lens has to be a
  resolved one (see `Hologram.Sync.Lens.resolve/2`).

  An entity struct becomes one of the current type, the same in every candidate. A field new since
  holds the current struct's default, and so does a derived field or an inverse under a name the tab
  has for something renamed since. A server-only attribute the tab sends nothing for holds the
  placeholder it has in a browser, never its default. A derived field keeps the value the tab computed,
  an enum value's old name included.

  A bare atom that is an old name of something renamed stands for each of its current names, then for
  itself, and for the same one wherever it repeats. The last candidate has every bare atom as it came,
  also when there are more combinations than candidates.
  """
  @spec candidates(Lens.t(), list(any)) :: Enumerable.t(list(any))
  def candidates(lens, args) do
    current_names = Lens.current_names(lens)

    args
    |> bare_atoms(lens)
    |> Enum.uniq()
    |> Enum.filter(&is_map_key(current_names, &1))
    |> readings(current_names)
    |> Stream.map(&current_term(args, lens, &1))
  end

  # The atoms outside entity structs, in the order they come in.
  defp bare_atoms(term, _lens) when is_atom(term), do: [term]

  defp bare_atoms(term, lens) when is_list(term), do: Enum.flat_map(term, &bare_atoms(&1, lens))

  defp bare_atoms(term, lens) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> bare_atoms(lens)
  end

  defp bare_atoms(term, lens) when is_struct(term) do
    if current_type(lens, term) do
      []
    else
      term
      |> Map.from_struct()
      |> Map.values()
      |> bare_atoms(lens)
    end
  end

  defp bare_atoms(term, lens) when is_map(term) do
    Enum.flat_map(term, fn {key, value} -> bare_atoms(key, lens) ++ bare_atoms(value, lens) end)
  end

  defp bare_atoms(_term, _lens), do: []

  defp current_entity(entity, lens, entity_type) do
    kept = Map.take(entity, [:__meta__])

    fields =
      for {name, old_name} <- old_names(lens, entity_type),
          old_name != @new,
          {:ok, value} <- [Map.fetch(entity, old_name)],
          not is_struct(value, NotIncluded),
          into: kept,
          do: {name, current_value(lens, entity_type, name, value)}

    entity_type
    |> struct()
    |> Entity.strip_server_only()
    |> struct(fields)
    |> put_grant_role(lens)
  end

  defp current_term(term, _lens, reading) when is_atom(term), do: Map.get(reading, term, term)

  defp current_term(term, lens, reading) when is_list(term) do
    Enum.map(term, &current_term(&1, lens, reading))
  end

  defp current_term(term, lens, reading) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> current_term(lens, reading)
    |> List.to_tuple()
  end

  # The fields of a struct that is no entity are named by its module, so only what they hold is read.
  defp current_term(term, lens, reading) when is_struct(term) do
    if entity_type = current_type(lens, term) do
      current_entity(term, lens, entity_type)
    else
      term
      |> Map.from_struct()
      |> Map.new(fn {name, value} -> {name, current_term(value, lens, reading)} end)
      |> Map.put(:__struct__, term.__struct__)
    end
  end

  defp current_term(term, lens, reading) when is_map(term) do
    Map.new(term, fn {key, value} ->
      {current_term(key, lens, reading), current_term(value, lens, reading)}
    end)
  end

  defp current_term(term, _lens, _reading), do: term

  # The entity type the tab's struct is of now, or nil for a struct that is no entity of the tab's.
  defp current_type(lens, %module{}), do: Lens.current_type(lens, Codec.encode_enum_value(module))

  # What a field of an entity holds: an attribute's value, or the rows of a relationship, an inverse
  # or a derived field. The placeholder of a server-only attribute names the attribute.
  defp current_value(_lens, _entity_type, name, %ServerOnly{}) do
    %ServerOnly{__meta__: %{field: name}}
  end

  defp current_value(lens, RoleGrant, :entity_type, value) when is_atom(value) and value != nil do
    Lens.current_type(lens, Codec.encode_enum_value(value)) || value
  end

  defp current_value(lens, entity_type, name, value) when is_atom(value) and value != nil do
    Lens.current_enum_value(lens, entity_type, name, value)
  end

  # With no bare atom read as anything but itself.
  defp current_value(lens, _entity_type, _name, value), do: current_term(value, lens, %{})

  # Every field of the given entity type, with the tab's name for it or the new-since marker.
  defp old_names(lens, entity_type) do
    attributes =
      for {name, _type, _opts} <-
            entity_type.__attributes__() ++ entity_type.__system_attributes__(),
          do: {name, Lens.old_attribute(lens, entity_type, name)}

    relationships =
      for {name, _type, _opts} <- entity_type.__relationships__(),
          do: {name, Lens.old_relationship(lens, entity_type, name)}

    references =
      for {name, type, _opts} <- entity_type.__relationships__(), not is_list(type) do
        {String.to_existing_atom("#{name}_id"), Lens.old_reference(lens, entity_type, name)}
      end

    # Declared in code, so no migration renames them.
    code_names =
      for {name, _type, _opts} <-
            entity_type.__derived__() ++ entity_type.__inverse_relationships__(),
          do: {name, if(Lens.old_name?(lens, entity_type, name), do: @new, else: name)}

    Enum.concat([attributes, relationships, references, code_names])
  end

  # A grant's role is named by the entity type it's on, so it's read once that one is current.
  defp put_grant_role(%RoleGrant{} = grant, lens) do
    %{grant | role: Lens.current_role(lens, grant.entity_type, grant.role)}
  end

  defp put_grant_role(entity, _lens), do: entity

  # What each of the given atoms stands for in one candidate, for every candidate. Only the first ones
  # are ever made, since the number of combinations doubles with each atom.
  defp readings(atoms, current_names) do
    as_they_came = Map.new(atoms, &{&1, &1})

    first_readings =
      atoms
      |> Enum.reverse()
      |> Enum.reduce([%{}], fn atom, readings ->
        combinations =
          for name <- Enum.concat(current_names[atom], [atom]),
              reading <- readings,
              do: Map.put(reading, atom, name)

        Enum.take(combinations, @max_candidates)
      end)
      |> Enum.take(@max_candidates - 1)

    first_readings
    |> Enum.concat([as_they_came])
    |> Enum.uniq()
  end
end
