defmodule Hologram.Migration.History.Names do
  @moduledoc false

  # Where a model's names lead over the ops of the migrations after it: a type, a member or an enum
  # value is followed through its renames, so a name can be told from the same name given to
  # something else.

  # A type, one of its members, an enum value of one of its attributes, or a global role.
  @type name ::
          {:entity, module}
          | {:attribute | :relationship | :role, module, atom}
          | {:enum_value, module, atom, atom}
          | {:global_role, module}

  @doc """
  Returns whether every name of the given model that what it names still has after the given ops is
  the one it had. What is gone by then has no name to compare.
  """
  @spec kept?(%{atom => any}, list(%{atom => any})) :: boolean
  def kept?(model, ops) do
    model
    |> names()
    |> Enum.all?(&(follow(&1, ops) in [&1, nil]))
  end

  @doc """
  Returns what the given ops leave the given name as, nil when one of them deletes what it stands for.
  """
  @spec follow(name, list(%{atom => any})) :: name | nil
  def follow(name, ops) do
    walk(name, ops, &next/2)
  end

  @doc """
  Returns what the given type, attribute or relationship was called before the given ops, nil when one
  of them added it.
  """
  @spec trace_back(name, list(%{atom => any})) :: name | nil
  def trace_back(name, ops) do
    walk(name, Enum.reverse(ops), &previous/2)
  end

  defp names(model) do
    global_roles = for {role, _entry} <- model.roles, do: {:global_role, role}

    Enum.flat_map(model.entity_types, &entity_names/1) ++ global_roles
  end

  defp entity_names({entity_type, entry}) do
    attributes =
      for {name, _type, _opts} <- entry.attributes, do: {:attribute, entity_type, name}

    enum_values =
      for {name, :enum, opts} <- entry.attributes,
          value <- Keyword.get(opts, :values, []),
          do: {:enum_value, entity_type, name, value}

    relationships =
      for {name, _type, _opts} <- entry.relationships, do: {:relationship, entity_type, name}

    roles = for {name, _opts} <- entry.roles, do: {:role, entity_type, name}

    Enum.concat([[{:entity, entity_type}], attributes, enum_values, relationships, roles])
  end

  defp walk(name, ops, fun) do
    Enum.reduce_while(ops, name, fn op, acc ->
      case fun.(op, acc) do
        nil -> {:halt, nil}
        name -> {:cont, name}
      end
    end)
  end

  # What the op leaves the name as, nil when it deletes what the name stands for.
  defp next(%{op: :rename_entity_type, from: from, to: to}, name)
       when elem(name, 0) != :global_role and elem(name, 1) == from,
       do: put_elem(name, 1, to)

  defp next(%{op: :delete_entity_type, entity_type: entity_type}, name)
       when elem(name, 0) != :global_role and elem(name, 1) == entity_type,
       do: nil

  defp next(%{op: :rename_attribute, entity_type: entity_type, from: from, to: to}, name)
       when elem(name, 0) in [:attribute, :enum_value] and elem(name, 1) == entity_type and
              elem(name, 2) == from,
       do: put_elem(name, 2, to)

  defp next(%{op: :delete_attribute, entity_type: entity_type, name: attribute}, name)
       when elem(name, 0) in [:attribute, :enum_value] and elem(name, 1) == entity_type and
              elem(name, 2) == attribute,
       do: nil

  defp next(
         %{
           op: :rename_enum_value,
           entity_type: entity_type,
           attribute: attribute,
           from: from,
           to: to
         },
         {:enum_value, entity_type, attribute, from}
       ),
       do: {:enum_value, entity_type, attribute, to}

  defp next(
         %{op: :delete_enum_value, entity_type: entity_type, attribute: attribute, value: value},
         {:enum_value, entity_type, attribute, value}
       ),
       do: nil

  defp next(
         %{op: :rename_relationship, entity_type: entity_type, from: from, to: to},
         {:relationship, entity_type, from}
       ),
       do: {:relationship, entity_type, to}

  defp next(
         %{op: :delete_relationship, entity_type: entity_type, name: relationship},
         {:relationship, entity_type, relationship}
       ),
       do: nil

  defp next(
         %{op: :rename_role, entity_type: entity_type, from: from, to: to},
         {:role, entity_type, from}
       ),
       do: {:role, entity_type, to}

  defp next(%{op: :rename_role, from: from, to: to}, {:global_role, from}),
    do: {:global_role, to}

  defp next(
         %{op: :delete_role, entity_type: entity_type, name: role},
         {:role, entity_type, role}
       ),
       do: nil

  defp next(%{op: :delete_role, role: role}, {:global_role, role}), do: nil

  defp next(_op, name), do: name

  # What the op found the name as, nil when it adds what the name stands for.
  defp previous(%{op: :rename_entity_type, from: from, to: to}, name) when elem(name, 1) == to,
    do: put_elem(name, 1, from)

  defp previous(%{op: :create_entity_type, entity_type: entity_type}, name)
       when elem(name, 1) == entity_type,
       do: nil

  defp previous(
         %{op: :rename_attribute, entity_type: entity_type, from: from, to: to},
         {:attribute, entity_type, to}
       ),
       do: {:attribute, entity_type, from}

  defp previous(
         %{op: :add_attribute, entity_type: entity_type, name: attribute},
         {:attribute, entity_type, attribute}
       ),
       do: nil

  defp previous(
         %{op: :rename_relationship, entity_type: entity_type, from: from, to: to},
         {:relationship, entity_type, to}
       ),
       do: {:relationship, entity_type, from}

  defp previous(
         %{op: :add_relationship, entity_type: entity_type, name: relationship},
         {:relationship, entity_type, relationship}
       ),
       do: nil

  defp previous(_op, name), do: name
end
