defmodule Hologram.Sync.Inverses do
  @moduledoc false

  # What each inverse a client is sent sets of reverses, as this node's code declares it. An inverse
  # is declared in code only, so a deploy can make it reverse another relationship with the data model
  # left as it was. A tab opened before that deploy knows the name with its old meaning, so whatever
  # states an inverse set says what it reverses, and the tab doesn't take a set that reverses
  # something else than its own.
  #
  # Only an inverse of a to-many is ever sent as a set. An inverse of a to-one is read from its rows'
  # reference fields.

  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Sync.Lens

  # The label of the type an inverse reads its rows from, and the name of the relationship of that
  # type it reverses.
  @type meaning :: [String.t()]

  # By the label of the type declaring the inverse, and the inverse's name.
  @type meanings :: %{String.t() => %{atom => meaning}}

  @doc """
  Returns what the inverses of a to-many of the project's compiled data model reverse, in the names
  of the tab served through the given lens, or in the current ones without a lens. A type with no
  such inverse is left out, and so is an inverse the lens never sends the tab (see
  `Hologram.Sync.Lens.old_inverse/3`).

  Worked out on the first call for a lens and cached, since every frame carrying rows asks. A compile
  drops the cache with the model facts, as it can change an inverse and leave the data model digest,
  so the lens too, as it was. Raises while the data model is under a hold (see
  `Hologram.Entity.Model.ensure_released!/0`).
  """
  @spec meanings(Lens.t() | nil) :: meanings
  def meanings(lens \\ nil) do
    Model.ensure_released!()

    cache_key = cache_key(lens)

    case :persistent_term.get(cache_key, nil) do
      nil ->
        meanings = build(lens)

        :persistent_term.put(cache_key, meanings)

        meanings

      meanings ->
        meanings
    end
  end

  @doc false
  @spec reset_cache() :: :ok
  def reset_cache do
    for {{__MODULE__, _lens} = key, _meanings} <- :persistent_term.get() do
      :persistent_term.erase(key)
    end

    :ok
  end

  defp build(lens) do
    for entity_type <- Model.entity_types(),
        type_meanings = type_meanings(lens, entity_type),
        type_meanings != %{},
        into: %{},
        do: {type_label(lens, entity_type), type_meanings}
  end

  # The lens a session gets names only the deleted types its client named (see
  # `Hologram.Sync.Handshake`). They change no meaning, and with them in the key a client could add an
  # entry for every set of them it names.
  defp cache_key(nil), do: {__MODULE__, nil}

  defp cache_key(lens), do: {__MODULE__, %{lens | deleted_types: []}}

  defp meaning(nil, _entity_type, _name, inverse), do: {inverse.target, inverse.forward}

  defp meaning(lens, entity_type, name, _inverse), do: Lens.old_inverse(lens, entity_type, name)

  defp type_label(nil, entity_type), do: Codec.encode_enum_value(entity_type)

  defp type_label(lens, entity_type) do
    lens
    |> Lens.old_type(entity_type)
    |> Codec.encode_enum_value()
  end

  defp type_meanings(lens, entity_type) do
    for {name, _type, _opts} <- entity_type.__inverse_relationships__(),
        inverse = Entity.inverse_relationship(entity_type, name),
        not inverse.reference?,
        {source_type, forward} <- [meaning(lens, entity_type, name, inverse)],
        into: %{},
        do: {name, [Codec.encode_enum_value(source_type), Atom.to_string(forward)]}
  end
end
